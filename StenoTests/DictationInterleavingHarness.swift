import AppKit
import Foundation
import Testing
@testable import Steno
@testable import StenoKit

// Stand-ins for everything around a dictation. Each one can be held at the moment it is asked for
// something, so a test decides what happens before it answers, and whether it answers at all.
// Everything between them is the real app: the controller, the coordinator, the insertion chain,
// the media service, History and the overlay.

/// The moments at which something from outside can come in between.
enum PausePoint: CaseIterable {
    case startIsAsked, pressIsConfirmed, microphoneStarts, startingIsShown, speechEngineOpens, mediaPauses
    /// The player has been told to pause, and Steno doesn’t know yet whether it will.
    case playerAnswers
    case recording, livePreview, microphoneStops, undoIsOffered, tryAgainIsOffered
    case speech, cleanup, insertion, clipboardRead, clipboardWrite, historySave, usageSave
    case mediaResumes, clipboardRestore

    /// Which moment holds a dictation up just before the app reports this step. A new step has to
    /// be given one here.
    init(before step: DictationStep) {
        self = switch step {
        case .captureClosed: .microphoneStops
        case .transcriptionStarted, .helperRequested, .helperReplied, .artifactsStripped, .transcribed: .speech
        case .cleanedUp: .cleanup
        case .inserted: .insertion
        case .historySaved: .historySave
        case .usageRecorded: .usageSave
        }
    }

    /// The stand-in to hold. Nil when the person or the app is what's being waited for.
    var gate: PausePoint? {
        switch self {
        case .startingIsShown: .microphoneStarts
        case .startIsAsked, .pressIsConfirmed, .recording, .undoIsOffered, .tryAgainIsOffered: nil
        default: self
        }
    }
}

/// Nothing of a dictation waits for these. They can take as long as they like.
extension Set<PausePoint> {
    static let pausing: Self = [.mediaPauses, .playerAnswers]
    static let holdingNothingUp = pausing.union([.livePreview, .mediaResumes, .clipboardRestore])
}

struct StepFailed: LocalizedError {
    var errorDescription: String? { "The step failed." }
}

/// Holds the first call that reaches the chosen moment, and counts the calls still running.
final class StepGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed: PausePoint?
    private var held: (point: PausePoint, turn: CheckedContinuation<(any Error)?, Never>)?
    private var running = 0

    func arm(_ point: PausePoint?) { lock.withLock { armed = point } }
    func holds(_ point: PausePoint) -> Bool { lock.withLock { held?.point == point } }
    var isQuiet: Bool { lock.withLock { running == 0 } }

    /// The held call goes on, or fails.
    func open(failingWith error: (any Error)? = nil) {
        let turn = lock.withLock {
            defer { held = nil }
            armed = nil
            return held?.turn
        }
        turn?.resume(returning: error)
    }

    /// `endsWhenCanceled`: the real step gives up when its task is canceled.
    func during<Value: Sendable>(
        _ point: PausePoint, endsWhenCanceled: Bool = false, isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> Value
    ) async throws -> Value {
        lock.withLock { running += 1 }
        defer { lock.withLock { running -= 1 } }
        let error = await withTaskCancellationHandler {
            await withCheckedContinuation { (turn: CheckedContinuation<(any Error)?, Never>) in
                let goesOn = lock.withLock {
                    guard armed == point, !(endsWhenCanceled && Task.isCancelled) else { return true }
                    armed = nil
                    held = (point, turn)
                    return false
                }
                if goesOn { turn.resume(returning: nil) }
            }
        } onCancel: {
            if endsWhenCanceled, holds(point) { open() }
        }
        if endsWhenCanceled { try Task.checkCancellation() }
        if let error { throw error }
        return try await work()
    }
}

/// Records a different word each time. The length of the recording says which.
actor GatedMicrophone: AudioCaptureService {
    /// Made up, so that they are found nowhere else, not even in a log.
    static let words = ["zapoli", "benuvo", "cirrapo", "dolexi", "evumba", "fistora", "gopelli", "hamuxo"]
    let gate: StepGate
    let directory: URL
    private var open: [SessionID: URL] = [:]
    private(set) var recorded: [SessionID] = []
    private(set) var violations: [String] = []

    init(gate: StepGate, directory: URL) {
        self.gate = gate
        self.directory = directory
    }

    static func word(at url: URL) throws -> String {
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        return words[((size - 44) / 2 - 16_000) / 160 % words.count]
    }

    func isOpen(_ url: URL) -> Bool { open.values.contains(url) }
    var openCount: Int { open.count }

    /// Like the real one it doesn't notice a cancel, so its answer can come long after one.
    func beginCapture(sessionID: SessionID) async throws {
        try await gate.during(.microphoneStarts) {
            if !open.isEmpty { violations.append("the microphone was opened twice") }
            let samples = 16_000 + recorded.count * 160
            var wav = Data("RIFF".utf8)
            func append(_ values: [UInt32], bytes: Int) {
                for value in values { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0.prefix(bytes)) } }
            }
            append([UInt32(36 + samples * 2)], bytes: 4)
            wav.append(Data("WAVEfmt ".utf8))
            append([16], bytes: 4)
            append([1, 1], bytes: 2)
            append([16_000, 32_000], bytes: 4)
            append([2, 16], bytes: 2)
            wav.append(Data("data".utf8))
            append([UInt32(samples * 2)], bytes: 4)
            wav.append(Data(repeating: 1, count: samples * 2))
            let url = directory.appendingPathComponent("\(sessionID).wav")
            try wav.write(to: url)
            open[sessionID] = url
            recorded.append(sessionID)
        }
    }

    func canonicalCaptureURL(sessionID: SessionID) async -> URL? { open[sessionID] }

    func endCapture(sessionID: SessionID) async throws -> URL {
        do {
            return try await gate.during(.microphoneStops) {
                guard let url = open.removeValue(forKey: sessionID) else { throw StepFailed() }
                return url
            }
        } catch {
            await cancelCapture(sessionID: sessionID)
            throw error
        }
    }

    func cancelCapture(sessionID: SessionID) async {
        guard let url = open.removeValue(forKey: sessionID) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Hears the word in a recording. As strict as the real helper: one thing at a time, and nothing
/// after it was shut down.
actor GatedSpeech: LiveTranscriptionEngine {
    let gate: StepGate
    let microphone: GatedMicrophone
    private var failsFirst: Bool
    private var decoding = 0
    private var isShutDown = false
    private(set) var liveSession: SessionID?
    private(set) var liveStarts = 0
    /// Recordings that got no live words because the ones before were still open.
    private(set) var refusedLiveWords = 0
    private var isTakingAudio = false
    private var samplesTaken: UInt64 = 0
    private(set) var violations: [String] = []

    init(gate: StepGate, microphone: GatedMicrophone, failsFirst: Bool) {
        self.gate = gate
        self.microphone = microphone
        self.failsFirst = failsFirst
    }

    /// Whatever failed before, the next recording is heard.
    func worksAgain() { failsFirst = false }

    private func use(_ what: String) {
        if isShutDown { violations.append("\(what) after the speech engine was shut down") }
    }

    func transcribe(audioURL: URL, request: TranscriptionRequest) async throws -> RawTranscript {
        if let liveSession { violations.append("a transcription began while live words for \(liveSession) were still open") }
        return try await hear(audioURL)
    }

    private func hear(_ url: URL) async throws -> RawTranscript {
        use("a transcription")
        if await microphone.isOpen(url) { violations.append("a recording was transcribed before the microphone closed") }
        if failsFirst { failsFirst = false; throw StepFailed() }
        decoding += 1
        defer { decoding -= 1 }
        if decoding > 1 { violations.append("two transcriptions ran at once") }
        return try await gate.during(.speech, endsWhenCanceled: true) {
            RawTranscript(text: try GatedMicrophone.word(at: url), durationMS: 1_000)
        }
    }

    func startLiveTranscription(
        sessionID: SessionID, controllerGeneration: UUID, request: TranscriptionRequest
    ) async throws -> LiveTranscriptionSession {
        try await gate.during(.speechEngineOpens, endsWhenCanceled: true) {
            use("live words")
            guard liveSession == nil else {
                refusedLiveWords += 1
                throw StepFailed()
            }
            liveSession = sessionID
            liveStarts += 1
            samplesTaken = 0
            return LiveTranscriptionSession(
                sessionID: sessionID, controllerGeneration: controllerGeneration, runtimeGeneration: 1,
                runtimeIdentity: LiveTranscriptionRuntimeIdentity(
                    protocolVersion: 2, runtimeIdentifier: "runtime", modelIdentifier: "model", vadIdentifier: nil,
                    currentASRContextCount: 1, peakASRContextCount: 1))
        }
    }

    func appendLiveAudio(_ frame: LivePCMFrame, session: LiveTranscriptionSession) async throws {
        use("live audio")
        if frame.sampleOffset != samplesTaken { violations.append("a piece of live audio was skipped") }
        samplesTaken = frame.sampleOffset + UInt64(frame.sampleCount)
        isTakingAudio = true
        for _ in 0..<5 { await Task.yield() }
        isTakingAudio = false
    }

    func requestLiveHypothesis(
        session: LiveTranscriptionSession, revision: UInt64, decodedAudioWatermark: UInt64
    ) async throws -> LiveTranscriptionEvent {
        if isTakingAudio { violations.append("live words were asked for while audio was being sent") }
        return try await gate.during(.livePreview, endsWhenCanceled: true) {
            LiveTranscriptionEvent(
                session: session, revision: revision, decodedAudioWatermark: decodedAudioWatermark,
                emittedAtMonotonicNanos: revision, fullHypothesisText: "live words", speechEvidence: .speechDetected)
        }
    }

    func finishLiveTranscription(
        session: LiveTranscriptionSession, canonicalAudioURL: URL, streamSummary: LivePCMStreamSummary,
        request: TranscriptionRequest
    ) async throws -> RawTranscript {
        if liveSession != session.sessionID { violations.append("live words were finished that were not open") }
        liveSession = nil
        return try await hear(canonicalAudioURL)
    }

    func cancelLiveTranscription(session: LiveTranscriptionSession) async {
        if liveSession == session.sessionID { liveSession = nil }
    }

    func unloadRetainedResources() async {
        if decoding > 0 { violations.append("the speech model was unloaded during a transcription") }
        if liveSession != nil { violations.append("the speech model was unloaded during live words") }
        liveSession = nil
    }

    func shutdown() async { isShutDown = true }
}

struct GatedCleanup: CleanupEngine {
    let gate: StepGate
    func cleanup(raw: RawTranscript, profile: StyleProfile, lexicon: PersonalLexicon) async throws -> CleanTranscript {
        try await gate.during(.cleanup, endsWhenCanceled: true) {
            try await RuleBasedCleanupEngine().cleanup(raw: raw, profile: profile, lexicon: lexicon)
        }
    }
}

/// The real insertion chain, held before it begins. Failing means that no way in worked.
struct GatedInsertion: InsertionServiceProtocol {
    let gate: StepGate
    let real: InsertionService
    let willInsert: @Sendable () -> Void

    private func held(_ text: String, _ work: () async -> InsertResult) async -> InsertResult {
        willInsert()
        return (try? await gate.during(.insertion) { await work() })
            ?? InsertResult(status: .failed, method: .none, insertedText: text, errorMessage: "No way in worked.")
    }

    func insert(text: String, target: AppContext) async -> InsertResult {
        await held(text) { await real.insert(text: text, target: target) }
    }

    func insert(
        text: String, target: AppContext, editorTarget: EditorTargetHandle?, insertionGuard: InsertionTargetGuard?,
        clipboardRecoveryText: String, commitAuthorization: InsertionCommitAuthorization
    ) async -> InsertResult {
        await held(text) {
            await real.insert(
                text: text, target: target, editorTarget: editorTarget, insertionGuard: insertionGuard,
                clipboardRecoveryText: clipboardRecoveryText, commitAuthorization: commitAuthorization)
        }
    }

    func insert(
        text: String, target: AppContext, editorTarget: EditorTargetHandle?, insertionGuard: InsertionTargetGuard?,
        clipboardRecoveryText: String, commitAuthorization: InsertionCommitAuthorization, concealsCopy: Bool
    ) async -> InsertResult {
        await held(text) {
            await real.insert(
                text: text, target: target, editorTarget: editorTarget, insertionGuard: insertionGuard,
                clipboardRecoveryText: clipboardRecoveryText, commitAuthorization: commitAuthorization,
                concealsCopy: concealsCopy)
        }
    }

    func copyWithoutInserting(
        text: String, reason: InsertionCopyReason, concealed: Bool, commitAuthorization: InsertionCommitAuthorization
    ) async -> InsertResult {
        await held(text) {
            await real.copyWithoutInserting(
                text: text, reason: reason, concealed: concealed, commitAuthorization: commitAuthorization)
        }
    }

    func finishPendingClipboardRestore() async { await real.finishPendingClipboardRestore() }
}

/// The made-up clipboard. Knows what should be on it: the last lasting copy, whoever made it.
final class GatedPasteboard: RestorableClipboardService, @unchecked Sendable {
    let gate: StepGate
    static let ownCopy = "the person’s own copy"
    let board: FakePasteboard
    private let lock = NSLock()
    private var lasting = ownCopy

    /// `holdsAPassword`: a password manager put it there and marked it private.
    init(gate: StepGate, holdsAPassword: Bool = false) {
        self.gate = gate
        var item = Self.item(Self.ownCopy)
        if holdsAPassword { item.representations["org.nspasteboard.ConcealedType"] = Data() }
        board = FakePasteboard(items: [item])
    }

    static func item(_ text: String) -> FakePasteboard.Item {
        FakePasteboard.Item(representations: ["public.utf8-plain-text": Data(text.utf8)])
    }

    var expected: String { lock.withLock { lasting } }

    /// The words borrowed the clipboard for a paste that was then stopped, so they stay on it.
    func borrowedWordsStay() { lock.withLock { lasting = board.plainText ?? lasting } }

    func personCopies(_ text: String) {
        lock.withLock { lasting = text }
        board.userCopies(Self.item(text))
    }

    func setString(_ text: String) async throws {
        try await gate.during(.clipboardWrite) { try await board.setString(text) }
        lock.withLock { lasting = text }
    }

    func setConcealedString(_ text: String) async throws {
        try await gate.during(.clipboardWrite) { try await board.setConcealedString(text) }
        lock.withLock { lasting = text }
    }

    func makeRestorePoint() async -> ClipboardRestorePoint {
        (try? await gate.during(.clipboardRead) { await board.makeRestorePoint() }) ?? ClipboardRestorePoint(items: [])
    }

    func setTransientString(_ text: String) async throws -> Int {
        try await gate.during(.clipboardWrite) { try await board.setTransientString(text) }
    }

    func currentChangeCount() -> Int { board.currentChangeCount() }

    func restore(_ point: ClipboardRestorePoint, ifChangeCountIs count: Int) async -> Bool {
        (try? await gate.during(.clipboardRestore) { await board.restore(point, ifChangeCountIs: count) }) ?? false
    }
}

struct GatedHistory: HistoryStoreProtocol {
    let gate: StepGate
    let real: HistoryStore
    func append(entry: TranscriptEntry) async throws {
        try await gate.during(.historySave) { try await real.append(entry: entry) }
    }
    func delete(entryID: UUID) async throws { try await real.delete(entryID: entryID) }
    func recent(limit: Int) async -> [TranscriptEntry] { await real.recent(limit: limit) }
    func search(query: String) async -> [TranscriptEntry] { await real.search(query: query) }
    func retry(
        entryID: UUID, using engine: CleanupEngine, profile: StyleProfile, lexicon: PersonalLexicon
    ) async throws -> CleanTranscript {
        try await real.retry(entryID: entryID, using: engine, profile: profile, lexicon: lexicon)
    }
}

actor GatedUsage: UsageAnalyticsRecording {
    let gate: StepGate
    let real: UsageAnalyticsStore
    private(set) var events: [UsageEvent] = []
    init(gate: StepGate, real: UsageAnalyticsStore) {
        self.gate = gate
        self.real = real
    }
    func record(event: UsageEvent) async throws {
        try await gate.during(.usageSave) { try await real.record(event: event) }
        events.append(event)
    }
}

/// The real media service on a made-up Mac, held before it pauses or resumes.
@MainActor
final class GatedMedia: MediaInterruptionService {
    let gate: StepGate
    let mac = SimulatedMediaMac()
    let real: MacMediaInterruptionService
    let microphone: GatedMicrophone
    private(set) var asked = 0
    private(set) var answered = 0
    private(set) var violations: [String] = []
    /// The recording was an Option press, and the key is up again.
    var pressHasEnded: () -> Bool = { false }

    init(gate: StepGate, microphone: GatedMicrophone) {
        self.gate = gate
        self.microphone = microphone
        mac.addPlayer("Radio", kind: .sessionAndAssertion, isPlaying: false)
        mac.addPlayer("Game", kind: .noSession, isPlaying: true)
        mac.addPlayer("Music", kind: .sessionAndAssertion, isPlaying: true)
        real = mac.makeService()
        mac.beforeAnswering = { command in
            if command == .pause { try? await gate.during(.playerAnswers) {} }
        }
    }

    func beginInterruption() async -> MediaInterruptionToken? {
        asked += 1
        defer { answered += 1 }
        if await microphone.recorded.isEmpty { violations.append("media was paused before the microphone was on") }
        return try? await gate.during(.mediaPauses) {
            let commands = mac.commandCount, hasEnded = pressHasEnded()
            defer {
                if hasEnded, mac.commandCount > commands { violations.append("media was paused for a press that had ended") }
            }
            return await real.beginInterruption()
        }
    }

    func endInterruption(token: MediaInterruptionToken) async {
        try? await gate.during(.mediaResumes) { await real.endInterruption(token: token) }
    }

    func settle(within limit: Duration) async { await real.settle(within: limit) }
}

/// Everything the real key monitor tells the controller, sent by hand.
@MainActor
final class HandPlayedKeys: HotkeyService {
    var onPressToTalkStart: (() -> Void)?
    var onPressToTalkStop: (() -> Void)?
    var onToggleHandsFree: (() -> Void)?
    var onRegistrationStatusChanged: ((HotkeyRegistrationStatus) -> Void)?
    var onPressToTalkConfirmed: (() -> Void)?
    var onPressToTalkDiscarded: (() -> Void)?
    var onPasteLastShortcut: (() -> Void)?
    var pasteLastShortcut: GlobalShortcut?
    var discardsHandsFreeWithEscape = false
    var onHandsFreeEscape: (() -> Void)?
    var isOptionPressToTalkEnabled = true
    var globalToggleKeyCode: UInt16?
    var confirmsPressToTalk: Bool { true }
    /// Option is physically down.
    var optionIsDown = false
    /// The last dictation was started with it.
    var optionStartedIt = false
    func start() {}
    func stop() {}
}

/// Ends only when its task is canceled.
func untilCanceled() async {
    let (never, continuation) = AsyncStream.makeStream(of: Never.self)
    for await _ in never {}
    continuation.finish()
}
