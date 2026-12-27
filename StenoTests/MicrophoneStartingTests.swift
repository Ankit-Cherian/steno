import AppKit
import Combine
import CoreAudio
import Foundation
import os
import Testing
@testable import Steno
@testable import StenoKit

/// Real session and capture code, with a stand-in microphone that turns on only when told to.
@MainActor
@Suite("A microphone that is not on yet", .serialized)
struct MicrophoneStartingTests {
    enum Ending: CaseIterable, Sendable {
        case endedByKey, stopButton, discardButton, escape, tooSlow, fails, sleep, quit
    }

    /// Every way a start can end, for both kinds of dictation. Escape is only for hands-free.
    nonisolated static let endings: [(RecordingMode, Ending)] = [RecordingMode.pressToTalk, .handsFree].flatMap { mode in
        Ending.allCases.filter { $0 != .escape || mode == .handsFree }.map { (mode, $0) }
    }

    @Test("An ordinary start never says the microphone is starting", arguments: [RecordingMode.pressToTalk, .handsFree])
    func ordinaryStart(mode: RecordingMode) async throws {
        let deadline = ContinuousClock.now + hangGuardCeiling
        var isOrdinary = false
        while !isOrdinary {
            let harness = StartingHarness()
            harness.microphone.setDelay(milliseconds: 20)
            // A start that pauses nothing is over once the microphone is on, not once the press is confirmed.
            harness.controller.preferences.media.pauseDuringPressToTalk = false
            var startedAt: ContinuousClock.Instant?
            let started = harness.controller.$isRecording.sink { if $0, startedAt == nil { startedAt = .now } }
            let pressed = ContinuousClock.now
            await harness.press(mode)
            let wasOnBeforeConfirmation = !harness.controller.hasStartInProgress
            try #require(await eventuallyOnMain { harness.controller.isRecording })
            started.cancel()
            try await Task.sleep(for: .milliseconds(300))
            // Again when the Mac was too busy for an ordinary start: a slow one does say so.
            let taken = try #require(startedAt) - pressed
            isOrdinary = mode == .handsFree ? taken < .seconds(PressToTalkKeyFilter.defaultConfirmationDelay) : wasOnBeforeConfirmation
            if isOrdinary {
                #expect(!harness.presenter.hostedEvidenceRequestedStates().contains(.busy(.microphoneStarting)), "on after \(taken)")
            }
            await harness.finish()
            try #require(isOrdinary || ContinuousClock.now < deadline, "no ordinary start in any attempt, the last took \(taken)")
        }
    }

    @Test("A slow start says so, and says it is listening only once the microphone is on",
          arguments: [RecordingMode.pressToTalk, .handsFree])
    func slowStart(mode: RecordingMode) async throws {
        let harness = StartingHarness()
        let controller = harness.controller
        await harness.press(mode)
        try #require(await harness.showsStarting())
        #expect(!controller.isRecording)
        // The menu panel opened now shows the dictation that the overlay shows.
        #expect(MenuBarController().snapshot(of: controller).iconState == .recording)
        #expect(controller.recordingElapsed == 0)
        #expect(harness.hotkey.discardsHandsFreeWithEscape == (mode == .handsFree))
        #expect(harness.media.begun == 0, "media was touched before the microphone was on")

        harness.microphone.turnOn()
        try #require(await eventuallyOnMain { controller.isRecording })
        #expect(harness.presenter.hostedEvidenceRequestedStates()
            == [.busy(.microphoneStarting), .listening(handsFree: mode == .handsFree, elapsedSeconds: 0)])
        #expect(harness.hotkey.discardsHandsFreeWithEscape == (mode == .handsFree))
        #expect(await eventuallyOnMain { harness.media.begun == 1 })
        controller.stopRecording()
        #expect(await eventuallyOnMain { await harness.transport.texts() == ["Words"] }, "\(controller.status)")
        await harness.finish()
    }

    @Test("However a slow start ends, nothing stays on screen, nothing is inserted and the microphone closes",
          arguments: endings)
    func everyEnding(mode: RecordingMode, ending: Ending) async throws {
        let harness = StartingHarness()
        let controller = harness.controller
        await harness.press(mode)
        try #require(await harness.showsStarting())
        let message: String?
        switch ending {
        case .endedByKey:
            if mode == .handsFree { controller.toggleHandsFree() } else { controller.pressToTalkStop() }
            message = DictationController.microphoneWasNotOn
        case .stopButton:
            controller.stopRecording()
            message = DictationController.microphoneWasNotOn
        case .discardButton:
            harness.presenter.hostedEvidencePressCancel()
            message = nil
        case .escape:
            harness.hotkey.onHandsFreeEscape?()
            message = nil
        case .tooSlow:
            harness.limitIsOver.withLock { $0 = true }
            message = DictationController.microphoneNotResponding
        case .fails:
            harness.microphone.turnOn(false)
            message = DictationController.recordingDidNotStart
        case .sleep:
            harness.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            message = DictationController.microphoneWasNotOn
        case .quit:
            // Returns while the microphone still does not answer.
            await controller.teardownAndWait()
            #expect(harness.microphone.isWaiting)
            message = nil
        }
        #expect(await eventuallyOnMain { !harness.isStartingOnScreen }, "still says it is starting")
        #expect(await eventuallyOnMain { controller.recordingLifecycleState == .idle || ending == .quit })
        #expect(!harness.hotkey.discardsHandsFreeWithEscape)
        if let message {
            #expect(await eventuallyOnMain { harness.lines.last != .busy(.microphoneStarting) })
            #expect(harness.lines.last == .failure(message: message), "\(harness.lines)")
        } else {
            #expect(await eventuallyOnMain { !harness.presenter.hostedEvidenceIsVisible() })
        }

        harness.microphone.turnOn()
        #expect(await eventuallyOnMain { harness.allClosed })
        #expect(await eventuallyOnMain { harness.leftoverFiles.isEmpty }, "\(harness.leftoverFiles)")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!harness.isStartingOnScreen)
        #expect(!controller.isRecording)
        #expect(!harness.lines.contains(.noSpeechDetected))
        #expect(harness.media.begun == 0)
        #expect(await harness.transport.texts().isEmpty)
        await harness.finish()
    }

    @Test("While macOS has not answered, a new press is refused, an Option shortcut is silent, and later presses work",
          arguments: [RecordingMode.pressToTalk, .handsFree])
    func refusedWhileStuck(mode: RecordingMode) async throws {
        let harness = StartingHarness()
        let controller = harness.controller
        let notResponding = OverlayState.failure(message: DictationController.microphoneNotResponding)
        await harness.press(mode)
        try #require(await harness.showsStarting())
        harness.limitIsOver.withLock { $0 = true }
        try #require(await eventuallyOnMain { harness.lines == [.busy(.microphoneStarting), notResponding] })
        controller.pressToTalkStop()

        harness.hotkey.onPressToTalkStart?()
        try #require(await eventuallyOnMain { controller.recordingLifecycleState == .idle })
        harness.hotkey.onPressToTalkDiscarded?()
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.lines.count == 2, "an Option shortcut said something: \(harness.lines)")

        await harness.press(mode)
        #expect(await eventuallyOnMain { harness.lines.count == 3 && harness.lines.last == notResponding }, "\(harness.lines)")
        controller.pressToTalkStop()
        #expect(harness.recorders.count == 1)

        harness.limitIsOver.withLock { $0 = false }
        harness.microphone.setDelay(milliseconds: 5)
        harness.microphone.turnOn()
        try #require(await eventuallyOnMain { harness.allClosed })
        await harness.press(mode)
        #expect(await eventuallyOnMain { controller.isRecording }, "\(controller.status)")
        #expect(harness.mostOpenAtOnce == 1)
        await harness.finish()
    }

    @Test("Cancelling and pressing again at ordinary speed records", arguments: [RecordingMode.pressToTalk, .handsFree])
    func fastCancelThenPress(mode: RecordingMode) async throws {
        let harness = StartingHarness()
        let controller = harness.controller
        harness.microphone.setDelay(milliseconds: 64)
        for round in 1...5 {
            // Counted, because on a slow Mac it can be on before anyone sees it waiting.
            let asked = harness.microphone.timesAsked
            if mode == .handsFree {
                controller.toggleHandsFree()
                try #require(await eventuallyOnMain { harness.microphone.timesAsked == asked + 1 })
                controller.cancelActiveRecording()
                controller.toggleHandsFree()
            } else {
                harness.hotkey.onPressToTalkStart?()
                try #require(await eventuallyOnMain { harness.microphone.timesAsked == asked + 1 })
                harness.hotkey.onPressToTalkDiscarded?()
                await harness.press(mode)
            }
            try #require(await eventuallyOnMain { controller.isRecording }, "round \(round): \(controller.status)")
            #expect(harness.recorders.count == round * 2)
            controller.cancelActiveRecording()
            try #require(await eventuallyOnMain {
                harness.allClosed && !controller.lifecycleDiagnostics.isCleanupInProgress
            })
        }
        #expect(!harness.lines.contains { $0.isFailure }, "\(harness.lines)")
        #expect(harness.mostOpenAtOnce == 1)
        await harness.finish()
    }

    enum Waiting: CaseIterable, Sendable { case starts, discardButton, endedByKey, escape }

    @Test("A press that waits for an earlier microphone says it is starting, then records or is called off",
          arguments: [RecordingMode.pressToTalk, .handsFree], Waiting.allCases)
    func waitingPress(mode: RecordingMode, then: Waiting) async throws {
        guard then != .escape || mode == .handsFree else { return }
        let harness = StartingHarness()
        let controller = harness.controller
        await harness.press(mode)
        try #require(await harness.showsStarting())
        controller.cancelActiveRecording()
        controller.pressToTalkStop()
        #expect(!harness.presenter.hostedEvidenceIsVisible())
        await harness.press(mode)
        try #require(await eventuallyOnMain {
            harness.isStartingOnScreen && harness.hotkey.discardsHandsFreeWithEscape == (mode == .handsFree)
        })
        #expect(harness.recorders.count == 1)

        switch then {
        case .starts: break
        case .discardButton: harness.presenter.hostedEvidencePressCancel()
        case .escape: harness.hotkey.onHandsFreeEscape?()
        case .endedByKey:
            if mode == .handsFree { controller.toggleHandsFree() } else { controller.pressToTalkStop() }
        }
        if then != .starts {
            #expect(await eventuallyOnMain { !harness.isStartingOnScreen })
            #expect(!harness.hotkey.discardsHandsFreeWithEscape)
            #expect(controller.status == (then == .endedByKey
                ? DictationController.microphoneWasNotOn : "Recording canceled."))
        }
        harness.microphone.setDelay(milliseconds: 5)
        harness.microphone.turnOn()
        if then == .starts {
            #expect(await eventuallyOnMain { controller.isRecording }, "\(controller.status)")
            #expect(harness.recorders.count == 2)
            #expect(harness.recorders.first?.isRecording == false)
        } else {
            #expect(await eventuallyOnMain { !controller.lifecycleDiagnostics.isCleanupInProgress })
            try await Task.sleep(for: .milliseconds(50))
            #expect(harness.recorders.count == 1, "a press that was called off still recorded")
            #expect(!harness.isStartingOnScreen)
            #expect((harness.lines.last == .failure(message: DictationController.microphoneWasNotOn)) == (then == .endedByKey))
        }
        #expect(harness.mostOpenAtOnce == 1)
        await harness.finish()
    }

    @Test("Hands-free pressed twice at once says the microphone was not on, not that no speech was heard",
          arguments: [true, false])
    func quickDoublePress(leavesAudio: Bool) async throws {
        let harness = StartingHarness(words: "", audioSeconds: leavesAudio ? 0.05 : 0)
        harness.controller.toggleHandsFree()
        try #require(await eventuallyOnMain { harness.microphone.isWaiting })
        harness.controller.toggleHandsFree()
        harness.microphone.turnOn()
        #expect(await eventuallyOnMain {
            harness.lines.last == .failure(message: DictationController.microphoneWasNotOn)
        }, "\(harness.lines)")
        #expect(await eventuallyOnMain { harness.controller.recordingLifecycleState == .idle })
        #expect(harness.controller.status == DictationController.microphoneWasNotOn)
        #expect(harness.controller.lastError.isEmpty)
        #expect(!harness.lines.contains(.noSpeechDetected))
        await harness.finish()
    }

    @Test("Silence after the microphone was on is still no speech, not a microphone that was off",
          arguments: [RecordingMode.pressToTalk, .handsFree], [false, true])
    func silenceIsNoSpeech(mode: RecordingMode, slowStart: Bool) async throws {
        let harness = StartingHarness(words: "")
        if !slowStart { harness.microphone.setDelay(milliseconds: 5) }
        await harness.press(mode)
        if slowStart {
            try #require(await harness.showsStarting())
            harness.microphone.turnOn()
        }
        try #require(await eventuallyOnMain { harness.controller.isRecording })
        if mode == .handsFree { harness.controller.toggleHandsFree() } else { harness.controller.pressToTalkStop() }
        #expect(await eventuallyOnMain { harness.lines.last == .noSpeechDetected }, "\(harness.lines)")
        #expect(await eventuallyOnMain { harness.controller.recordingLifecycleState == .idle })
        #expect(harness.controller.status == "No speech detected.")
        #expect(!harness.lines.contains { $0.isFailure })
        await harness.finish()
    }

    @Test("A recorder that stops by itself after a slow start still ends the dictation and keeps its words")
    func recorderStopsAfterSlowStart() async throws {
        let harness = StartingHarness()
        // As `bootstrap` wires it, which would also replace the coordinator.
        harness.capture.onRecorderStoppedEarly = { harness.controller.recorderStoppedEarly(sessionID: $0) }
        await harness.press(.handsFree)
        try #require(await harness.showsStarting())
        harness.microphone.turnOn()
        try #require(await eventuallyOnMain { harness.controller.isRecording })
        let recorder = try #require(harness.recorders.last)
        recorder.stop()
        harness.capture.recorderDidFinish(recorder, successfully: true)
        #expect(await eventuallyOnMain { await harness.transport.texts() == ["Words"] }, "\(harness.controller.status)")
        #expect(await eventuallyOnMain { harness.controller.recordingLifecycleState == .idle })
        await harness.finish()
    }
}

// MARK: - Harness

/// Holds the thread that turns the microphone on, as macOS does while it checks permission.
private final class HeldMicrophone: Sendable {
    private struct State { var delay: Int?; var answers: [Bool] = []; var waiting = 0; var timesAsked = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isWaiting: Bool { state.withLock { $0.waiting > 0 } }
    var timesAsked: Int { state.withLock { $0.timesAsked } }
    /// From now on it turns on by itself after this long.
    func setDelay(milliseconds: Int) { state.withLock { $0.delay = milliseconds } }
    /// Answers the start that is waiting.
    func turnOn(_ works: Bool = true) { state.withLock { if $0.waiting > 0 { $0.answers.append(works) } } }

    func wait() -> Bool {
        let delay = state.withLock { state in
            state.waiting += 1
            state.timesAsked += 1
            return state.delay
        }
        defer { state.withLock { $0.waiting -= 1 } }
        if let delay {
            Thread.sleep(forTimeInterval: Double(delay) / 1_000)
            return true
        }
        while true {
            if let answer = state.withLock({ $0.answers.isEmpty ? nil : $0.answers.removeFirst() }) { return answer }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
}

@MainActor
private final class HeldRecorder: CaptureRecorder {
    let url: URL
    private let microphone: HeldMicrophone
    private let audioSeconds: Double
    private let opened: (Int) -> Void
    var isMeteringEnabled = false
    private(set) var isRecording = false

    init(url: URL, microphone: HeldMicrophone, audioSeconds: Double, opened: @escaping (Int) -> Void) {
        self.url = url
        self.microphone = microphone
        self.audioSeconds = audioSeconds
        self.opened = opened
    }

    func prepareToRecord() -> Bool { FileManager.default.createFile(atPath: url.path, contents: cancelTestWAV(seconds: 0)) }
    func startOperation() -> @Sendable () -> Bool { { [microphone] in microphone.wait() } }
    func started() {
        isRecording = true
        opened(1)
    }
    func stop() {
        guard isRecording else { return }
        isRecording = false
        opened(-1)
        try? cancelTestWAV(seconds: audioSeconds).write(to: url)
    }
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { -50 }
}

@MainActor
private final class StartingHarness {
    let microphone = HeldMicrophone()
    let hotkey = StartingHotkey()
    let media = CountingMedia()
    let transport = TranscriptionCancelTransport()
    let presenter = makeShortcutTestPresenter()
    let workspace = NotificationCenter()
    let limitIsOver = OSAllocatedUnfairLock(initialState: false)
    let directory: URL
    private(set) var recorders: [HeldRecorder] = []
    private(set) var mostOpenAtOnce = 0
    private var open = 0
    private(set) var capture: MacAudioCaptureService!
    private var builtController: DictationController!
    var controller: DictationController { builtController }
    private var coordinator: SessionCoordinator!

    init(words: String = "Words", audioSeconds: Double = 1) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("StenoStarting-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let recordings = directory.appendingPathComponent("recordings")
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        capture = MacAudioCaptureService(
            recordingDirectory: recordings,
            makeRecorder: { [unowned self] url, _, _ in
                let recorder = HeldRecorder(url: url, microphone: microphone, audioSeconds: audioSeconds) { [unowned self] change in
                    open += change
                    mostOpenAtOnce = max(mostOpenAtOnce, open)
                }
                recorders.append(recorder)
                return recorder
            },
            inputDeviceName: { _ in nil },
            uptime: { ProcessInfo.processInfo.systemUptime },
            inputLevelMeter: InputLevelMeter(schedulesTimer: false),
            openingLimit: { [limitIsOver] in
                while !limitIsOver.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            }
        )
        let history = HistoryStore(storageURL: directory.appendingPathComponent("history.json"))
        coordinator = SessionCoordinator(
            captureService: capture,
            transcriptionEngine: FixedWordsEngine(words: words),
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: [transport]),
            historyStore: history,
            lexiconService: PersonalLexiconService(entries: []),
            styleProfileService: StyleProfileService(),
            editorTargetCapture: { _ in .failure(.unsupportedElement) }
        )
        builtController = makeTestDictationController(
            hotkey: hotkey,
            overlay: presenter,
            mediaInterruption: media,
            preferencesStore: AppPreferencesStore(storageURL: directory.appendingPathComponent("preferences.json")),
            coordinator: coordinator,
            runtimeRebuildOverride: { [unowned self] in coordinator },
            overlayDismissDelay: { try? await Task.sleep(for: .seconds(60)) },
            historyStore: history,
            usageAnalyticsStore: UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json")),
            legacyHistoryURL: directory.appendingPathComponent("legacy.json"),
            testDirectory: directory,
            workspaceNotificationCenter: workspace,
            captureService: capture
        )
        controller.undoDiscardMinimumRecording = 60
    }

    var lines: [OverlayState] { presenter.hostedEvidenceRequestedStates() }
    var isStartingOnScreen: Bool {
        presenter.hostedEvidenceIsVisible()
            && presenter.hostedEvidenceUserFacingStrings().first == "Starting microphone\u{2026}"
    }
    var allClosed: Bool { !microphone.isWaiting && !capture.isTurningOnMicrophone && recorders.allSatisfy { !$0.isRecording } }
    var leftoverFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: capture.recordingDirectory.path)) ?? []
    }

    /// Hands-free, or Option held as long as the shortcut monitor asks before it is a dictation.
    func press(_ mode: RecordingMode) async {
        if mode == .handsFree {
            hotkey.onToggleHandsFree?()
        } else {
            hotkey.onPressToTalkStart?()
            try? await Task.sleep(for: .seconds(PressToTalkKeyFilter.defaultConfirmationDelay))
            hotkey.onPressToTalkConfirmed?()
        }
    }

    func showsStarting() async -> Bool { await eventuallyOnMain { self.isStartingOnScreen && self.microphone.isWaiting } }

    func finish() async {
        await controller.teardownAndWait()
        // Lets go of the thread a test left waiting.
        microphone.setDelay(milliseconds: 0)
        microphone.turnOn()
        _ = await eventuallyOnMain { !self.capture.isTurningOnMicrophone }
        await coordinator.shutdown()
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor FixedWordsEngine: TranscriptionEngine {
    let words: String
    init(words: String) { self.words = words }
    func transcribe(audioURL: URL, request: TranscriptionRequest) async throws -> RawTranscript { RawTranscript(text: words) }
}

@MainActor
private final class CountingMedia: MediaInterruptionService {
    private(set) var begun = 0
    func beginInterruption() async -> MediaInterruptionToken? {
        begun += 1
        return nil
    }
    func endInterruption(token: MediaInterruptionToken) async {}
}

@MainActor
private final class StartingHotkey: HotkeyService {
    var onPressToTalkStart: (() -> Void)?
    var onPressToTalkStop: (() -> Void)?
    var onToggleHandsFree: (() -> Void)?
    var onRegistrationStatusChanged: ((HotkeyRegistrationStatus) -> Void)?
    var onPressToTalkConfirmed: (() -> Void)?
    var onPressToTalkDiscarded: (() -> Void)?
    var onPasteLastShortcut: (() -> Void)?
    var pasteLastShortcut: GlobalShortcut?
    var isOptionPressToTalkEnabled = true
    var globalToggleKeyCode: UInt16?
    var confirmsPressToTalk: Bool { true }
    var discardsHandsFreeWithEscape = false
    var onHandsFreeEscape: (() -> Void)?
    var onHandsFreeEscapeAvailabilityChanged: ((Bool) -> Void)?
    func start() {}
    func stop() {}
}
