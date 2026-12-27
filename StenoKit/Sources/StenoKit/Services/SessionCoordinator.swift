import Foundation

enum LiveCumulativeHypothesisReplacementReason: Sendable, Equatable {
    case noProvableOverlap
    case cumulativeLimitReached
}

enum LiveCumulativeHypothesisFailureReason: Sendable, Equatable {
    case invalidRollingWindow
    case oversizedRollingWindow
}

enum LiveCumulativeHypothesisAssembly: Sendable, Equatable {
    case accepted(String)
    case replacementWindow(
        text: String,
        reason: LiveCumulativeHypothesisReplacementReason
    )
    case unavailable(reason: LiveCumulativeHypothesisFailureReason)
}

private enum LiveHypothesisAssemblyError: Error {
    case unavailable(LiveCumulativeHypothesisFailureReason)
}

/// Bounded reconstruction for a decoder whose raw hypothesis is a rolling
/// window. It accepts ordinary revisions while they retain the reducer's stable
/// prefix, stitches only through a strong exact overlap at text boundaries,
/// and explicitly starts a replacement window when safe continuity is no
/// longer provable. Invalid or oversized raw input remains a hard failure.
struct LiveCumulativeHypothesisAssembler: Sendable {
    static let maximumUTF8Bytes = 16 * 1_024
    /// Joined text starts over past this size, which keeps the cost of an update level through a
    /// long dictation. `LiveTranscriptTrail` keeps the words on screen.
    static let maximumJoinedUTF8Bytes = 2 * 1_024
    private static let minimumOverlapGraphemes = 24
    private static let minimumOverlapWords = 4

    private(set) var cumulativeText = ""

    mutating func assemble(
        rollingText: String,
        stablePrefix: String
    ) -> LiveCumulativeHypothesisAssembly {
        guard rollingText.contains(where: { !$0.isWhitespace }) else {
            return .unavailable(reason: .invalidRollingWindow)
        }
        guard rollingText.utf8.count <= Self.maximumUTF8Bytes else {
            return .unavailable(reason: .oversizedRollingWindow)
        }
        if cumulativeText.isEmpty || stablePrefix.isEmpty || rollingText.hasPrefix(stablePrefix) {
            cumulativeText = rollingText
            return .accepted(rollingText)
        }

        guard let overlap = strongestExactOverlap(
            cumulative: cumulativeText,
            rolling: rollingText
        ) else {
            cumulativeText = rollingText
            return .replacementWindow(
                text: rollingText,
                reason: .noProvableOverlap
            )
        }
        let candidate = cumulativeText + rollingText[overlap...]
        guard candidate.hasPrefix(stablePrefix) else {
            cumulativeText = rollingText
            return .replacementWindow(
                text: rollingText,
                reason: .noProvableOverlap
            )
        }
        guard candidate.utf8.count <= Self.maximumJoinedUTF8Bytes else {
            cumulativeText = rollingText
            return .replacementWindow(
                text: rollingText,
                reason: .cumulativeLimitReached
            )
        }
        cumulativeText = candidate
        return .accepted(candidate)
    }

    private func strongestExactOverlap(
        cumulative: String,
        rolling: String
    ) -> String.Index? {
        var candidateStart = cumulative.startIndex
        var best: (graphemes: Int, rollingEnd: String.Index)?
        while candidateStart < cumulative.endIndex {
            guard isTextBoundary(in: cumulative, at: candidateStart) else {
                candidateStart = cumulative.index(after: candidateStart)
                continue
            }
            let suffix = cumulative[candidateStart...]
            if rolling.hasPrefix(suffix) {
                let graphemes = suffix.count
                let rollingEnd = rolling.index(rolling.startIndex, offsetBy: graphemes)
                if graphemes >= Self.minimumOverlapGraphemes,
                   isTextBoundary(in: rolling, at: rollingEnd),
                   wordCount(in: suffix) >= Self.minimumOverlapWords,
                   (best == nil || graphemes > best!.graphemes) {
                    best = (graphemes, rollingEnd)
                }
            }
            candidateStart = cumulative.index(after: candidateStart)
        }
        return best?.rollingEnd
    }

    private func isTextBoundary(in text: String, at index: String.Index) -> Bool {
        guard index != text.startIndex, index != text.endIndex else { return true }
        let previous = text[text.index(before: index)]
        let current = text[index]
        return !previous.isLetter && !previous.isNumber
            || !current.isLetter && !current.isNumber
    }

    private func wordCount(in text: Substring) -> Int {
        text.split { !$0.isLetter && !$0.isNumber }.count
    }
}

public struct SessionStartOptions: Sendable, Equatable {
    public var controllerGeneration: UUID
    public var livePreviewEnabled: Bool
    public var nearbyContextEnabled: Bool
    public var languageHints: [String]

    public init(
        controllerGeneration: UUID = UUID(),
        livePreviewEnabled: Bool = false,
        nearbyContextEnabled: Bool = false,
        languageHints: [String] = ["en-US"]
    ) {
        self.controllerGeneration = controllerGeneration
        self.livePreviewEnabled = livePreviewEnabled
        self.nearbyContextEnabled = nearbyContextEnabled
        self.languageHints = languageHints
    }

    public static var disabled: SessionStartOptions {
        SessionStartOptions()
    }
}

public enum LiveTranscriptUnavailableReason: Sendable, Equatable {
    case canonicalCaptureUnavailable
    case runtimeUnavailable
    case streamFailed
    /// The recording began in a password field, so its words are never shown.
    case passwordField
}

public enum SessionCoordinatorError: Error, LocalizedError {
    case sessionNotFound
    case runtimeUnavailable
    case shutDown

    public var errorDescription: String? {
        switch self {
        case .sessionNotFound:
            return "Session not found"
        case .runtimeUnavailable:
            return "The dictation runtime is temporarily unavailable"
        case .shutDown:
            return "The dictation runtime has shut down"
        }
    }
}

public actor SessionCoordinator {
    private static let minimumLiveHypothesisAdvanceSamples: UInt64 = 3_200

    private final class CaptureStopRequestFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var requestedAt: ContinuousClock.Instant?
        /// When the stop was first requested, on the clock the dictation record's step times use.
        private var recordClockRequestedAt: ContinuousClock.Instant?

        func markRequested(at instant: ContinuousClock.Instant) -> ContinuousClock.Instant {
            lock.withLock {
                if let requestedAt {
                    return requestedAt
                }
                requestedAt = instant
                recordClockRequestedAt = ContinuousClock.now
                return instant
            }
        }

        var recordClockStopRequestedAt: ContinuousClock.Instant? {
            lock.withLock { recordClockRequestedAt }
        }

        var isRequested: Bool {
            lock.withLock { requestedAt != nil }
        }
    }

    fileprivate struct CaptureStopReceipt: Sendable {
        var audioURL: URL
        var monotonicEndedAt: ContinuousClock.Instant
        var recordClockStopRequestedAt: ContinuousClock.Instant?
        var interruption: CaptureInterruption?
    }

    private enum CaptureStopOutcome: Sendable {
        case captured(CaptureStopReceipt)
        case failed(String)
    }

    fileprivate actor CaptureStopGate {
        private let captureService: any AudioCaptureService
        private let sessionID: SessionID
        private nonisolated let monotonicNow: @Sendable () -> ContinuousClock.Instant
        private nonisolated let requestFlag = CaptureStopRequestFlag()
        private var stopTask: Task<CaptureStopOutcome, Never>?
        private var outcome: CaptureStopOutcome?
        private var isCancelled = false
        private var didDisposeCapturedFile = false

        init(
            captureService: any AudioCaptureService,
            sessionID: SessionID,
            monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant
        ) {
            self.captureService = captureService
            self.sessionID = sessionID
            self.monotonicNow = monotonicNow
        }

        func stop() async throws -> CaptureStopReceipt {
            let monotonicEndedAt = requestFlag.markRequested(at: monotonicNow())
            let recordClockStopRequestedAt = requestFlag.recordClockStopRequestedAt
            if isCancelled {
                throw CancellationError()
            }
            if let outcome {
                return try Self.value(from: outcome)
            }

            let task: Task<CaptureStopOutcome, Never>
            if let stopTask {
                task = stopTask
            } else {
                let captureService = self.captureService
                let sessionID = self.sessionID
                let created = Task<CaptureStopOutcome, Never> {
                    do {
                        let audioURL = try await captureService.endCapture(sessionID: sessionID)
                        return CaptureStopOutcome.captured(
                            CaptureStopReceipt(
                                audioURL: audioURL,
                                monotonicEndedAt: monotonicEndedAt,
                                recordClockStopRequestedAt: recordClockStopRequestedAt,
                                interruption: await captureService.takeCaptureInterruption(
                                    sessionID: sessionID
                                )
                            )
                        )
                    } catch {
                        return CaptureStopOutcome.failed(error.localizedDescription)
                    }
                }
                stopTask = created
                task = created
            }

            let resolved = await task.value
            if outcome == nil {
                outcome = resolved
                stopTask = nil
            }
            guard !isCancelled else {
                disposeCapturedFileIfNeeded(from: resolved)
                throw CancellationError()
            }
            return try Self.value(from: resolved)
        }

        func cancel() async {
            _ = requestFlag.markRequested(at: monotonicNow())
            guard !isCancelled else { return }
            isCancelled = true

            if let outcome {
                await disposeOrCancelCapture(from: outcome)
                return
            }
            if let stopTask {
                let resolved = await stopTask.value
                outcome = resolved
                self.stopTask = nil
                await disposeOrCancelCapture(from: resolved)
                return
            }
            await captureService.cancelCapture(sessionID: sessionID)
        }

        func hasReceivedStopRequest() -> Bool {
            isCancelled || stopTask != nil || outcome != nil
        }

        nonisolated func markStopRequested() {
            _ = requestFlag.markRequested(at: monotonicNow())
        }

        nonisolated var hasSynchronousStopRequest: Bool {
            requestFlag.isRequested
        }

        private func disposeCapturedFileIfNeeded(from outcome: CaptureStopOutcome) {
            guard !didDisposeCapturedFile,
                  case .captured(let receipt) = outcome else { return }
            didDisposeCapturedFile = true
            try? FileManager.default.removeItem(at: receipt.audioURL)
        }

        private func disposeOrCancelCapture(from outcome: CaptureStopOutcome) async {
            switch outcome {
            case .captured:
                disposeCapturedFileIfNeeded(from: outcome)
            case .failed:
                await captureService.cancelCapture(sessionID: sessionID)
            }
        }

        private static func value(
            from outcome: CaptureStopOutcome
        ) throws -> CaptureStopReceipt {
            switch outcome {
            case .captured(let receipt):
                return receipt
            case .failed(let message):
                throw CaptureStopFailure(message: message)
            }
        }
    }

    private struct CaptureStopFailure: Error, LocalizedError, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    fileprivate final class LiveAppendActivity: @unchecked Sendable {
        private let lock = NSLock()
        private var activeAppendCount = 0

        var isIdle: Bool {
            lock.withLock { activeAppendCount == 0 }
        }

        func begin() {
            lock.withLock { activeAppendCount += 1 }
        }

        func end() {
            lock.withLock {
                precondition(activeAppendCount > 0)
                activeAppendCount -= 1
            }
        }
    }

    #if os(macOS)
    private struct PreparedEditorCapture: Sendable {
        var handle: EditorTargetHandle?
        var continuationContext: ContinuationContextState
    }
    #endif

    fileprivate struct LivePipeline: Sendable {
        struct PendingHypothesis: Sendable {
            var watermark: UInt64
        }

        var identity: LiveTranscriptionSession
        var streamer: CanonicalWAVFrameStreamer
        var appendActivity = LiveAppendActivity()
        var pumpTask: Task<Void, Never>?
        var hypothesisTask: Task<Void, Never>?
        var pendingHypothesis: PendingHypothesis?
        var reducer: ProvisionalTranscriptReducer
        var request: TranscriptionRequest
        var revision: UInt64 = 0
        var decodedAudioWatermark: UInt64 = 0
        var hypothesisSchedulingEvaluationWatermark: UInt64 = 0
        var lastHypothesisWatermark: UInt64 = 0
        var hypothesisAssembler = LiveCumulativeHypothesisAssembler()
        var trail = LiveTranscriptTrail()
        var failed = false
        var unavailableNotified = false
    }

    fileprivate struct ActiveSession: Sendable {
        var appContext: AppContext
        var startedAt: Date
        var monotonicStartedAt: ContinuousClock.Instant
        var commitAuthorization: InsertionCommitAuthorization
        var captureStopGate: CaptureStopGate
        var livePipeline: LivePipeline?
        var setupTasks: [Task<Void, Never>]
        #if os(macOS)
        var editorTarget: EditorTargetHandle?
        var insertionGuard: InsertionTargetGuard?
        var continuationContext: ContinuationContextState
        #endif
    }

    fileprivate struct CapturedSession: Sendable {
        var active: ActiveSession
        var audioURL: URL
        var captureDurationMS: Int
        var captureInterruption: CaptureInterruption?
        var recordClockStopRequestedAt: ContinuousClock.Instant?
        /// An earlier try failed while its text was being inserted.
        var mayHaveInserted = false
    }

    private struct CleanupExecutionResult: Sendable {
        var transcript: CleanTranscript
        var outcome: CleanupOutcome
    }

    private let captureService: AudioCaptureService
    private let transcriptionEngine: TranscriptionEngine
    private let cleanupEngine: CleanupEngine
    private let fallbackCleanupEngine: CleanupEngine
    private let insertionService: InsertionServiceProtocol
    private let historyStore: HistoryStoreProtocol
    private let lexiconService: PersonalLexiconService
    private let styleProfileService: StyleProfileService
    private let snippetService: SnippetService
    private let usageRecorder: (any UsageAnalyticsRecording)?
    /// Settings each dictation's record names.
    private let recordSettings: DictationRecordSettings
    private let now: @Sendable () -> Date
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private let liveSnapshotHandler: @Sendable (LiveTranscriptionSnapshot) async -> Void
    private let liveUnavailableHandler: @Sendable (SessionID, LiveTranscriptUnavailableReason) async -> Void
    private let stepObserver: DictationStepObserver
    #if os(macOS)
    private let editorTargetCapture: @Sendable (AppContext) -> Result<EditorTargetHandle, EditorTargetUnavailableReason>
    #endif

    private var activeSessions: [SessionID: ActiveSession] = [:]
    private var capturedSessions: [SessionID: CapturedSession] = [:]
    private var commitAuthorizations: [SessionID: InsertionCommitAuthorization] = [:]
    #if os(macOS)
    private var pendingEditorCaptures: [SessionID: PreparedEditorCapture] = [:]
    #endif
    private var endingSessionIDs: Set<SessionID> = []
    private var endingSetupTasks: [SessionID: [Task<Void, Never>]] = [:]
    private var cancelledEndingSessionIDs: Set<SessionID> = []
    private var completingSessionIDs: Set<SessionID> = []
    private var cancelledCompletingSessionIDs: Set<SessionID> = []
    /// The completing recordings someone discarded, as opposed to those a runtime unload ended.
    private var discardedCompletingSessionIDs: Set<SessionID> = []
    /// Recordings whose transcription failed, until `takeKeptRecording` hands them over.
    private var failedSessions: [SessionID: CapturedSession] = [:]
    /// Dictations whose text may only be saved, because the Mac went to sleep.
    private var withheldSessionIDs: Set<SessionID> = []
    private var isShutDown = false
    private var isShutdownComplete = false
    private var shutdownWaiters: [CheckedContinuation<Void, Never>] = []
    private var isRuntimeTransitioning = false
    private var runtimeTransitionWaiters: [CheckedContinuation<Void, Never>] = []
    private var runtimeLifecycleGeneration: UInt64 = 0
    private(set) var isHandsFreeEnabled: Bool = false

    public init(
        captureService: AudioCaptureService,
        transcriptionEngine: TranscriptionEngine,
        cleanupEngine: CleanupEngine,
        insertionService: InsertionServiceProtocol,
        historyStore: HistoryStoreProtocol,
        lexiconService: PersonalLexiconService,
        styleProfileService: StyleProfileService,
        snippetService: SnippetService = SnippetService(),
        fallbackCleanupEngine: CleanupEngine = RuleBasedCleanupEngine(),
        usageRecorder: (any UsageAnalyticsRecording)? = nil,
        recordSettings: DictationRecordSettings = DictationRecordSettings(),
        now: @escaping @Sendable () -> Date = Date.init,
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
        liveSnapshotHandler: @escaping @Sendable (LiveTranscriptionSnapshot) async -> Void = { _ in },
        liveUnavailableHandler: @escaping @Sendable (SessionID, LiveTranscriptUnavailableReason) async -> Void = { _, _ in },
        editorTargetCapture: @escaping @Sendable (AppContext) -> Result<EditorTargetHandle, EditorTargetUnavailableReason> = EditorTargetHandle.capture,
        stepObserver: @escaping DictationStepObserver = { _ in }
    ) {
        self.captureService = captureService
        self.transcriptionEngine = transcriptionEngine
        self.cleanupEngine = cleanupEngine
        self.insertionService = insertionService
        self.historyStore = historyStore
        self.lexiconService = lexiconService
        self.styleProfileService = styleProfileService
        self.snippetService = snippetService
        self.fallbackCleanupEngine = fallbackCleanupEngine
        self.usageRecorder = usageRecorder
        self.recordSettings = recordSettings
        self.now = now
        self.monotonicNow = monotonicNow
        self.liveSnapshotHandler = liveSnapshotHandler
        self.liveUnavailableHandler = liveUnavailableHandler
        self.stepObserver = stepObserver
        #if os(macOS)
        self.editorTargetCapture = editorTargetCapture
        #endif
    }

    @discardableResult
    public func startPressToTalk(appContext: AppContext) async throws -> SessionID {
        try await startPressToTalk(appContext: appContext, options: .disabled)
    }

    @discardableResult
    public func startPressToTalk(
        appContext: AppContext,
        options: SessionStartOptions
    ) async throws -> SessionID {
        try await startPressToTalkWithCaptureStopCapability(
            appContext: appContext,
            options: options,
            captureStarted: { (_: PressToTalkCaptureStopCapability) in }
        )
    }

    @discardableResult
    public func startPressToTalk(
        appContext: AppContext,
        options: SessionStartOptions,
        captureStarted: @Sendable (SessionID) -> Void
    ) async throws -> SessionID {
        try await startPressToTalkWithCaptureStopCapability(
            appContext: appContext,
            options: options,
            captureStarted: { capability in
                captureStarted(capability.sessionID)
            }
        )
    }

    @discardableResult
    public func startPressToTalkWithCaptureStopCapability(
        appContext: AppContext,
        options: SessionStartOptions,
        captureStarted: @Sendable (PressToTalkCaptureStopCapability) -> Void
    ) async throws -> SessionID {
        guard !isShutDown, !isRuntimeTransitioning else {
            throw isShutDown
                ? SessionCoordinatorError.shutDown
                : SessionCoordinatorError.runtimeUnavailable
        }
        let lifecycleGeneration = runtimeLifecycleGeneration
        let sessionID = SessionID()
        try await captureService.beginCapture(sessionID: sessionID)
        do {
            try Task.checkCancellation()
        } catch {
            await captureService.cancelCapture(sessionID: sessionID)
            throw error
        }
        guard !isShutDown,
              !isRuntimeTransitioning,
              runtimeLifecycleGeneration == lifecycleGeneration
        else {
            await captureService.cancelCapture(sessionID: sessionID)
            throw isShutDown
                ? SessionCoordinatorError.shutDown
                : SessionCoordinatorError.runtimeUnavailable
        }
        let commitAuthorization = InsertionCommitAuthorization()
        let captureStopGate = CaptureStopGate(
            captureService: captureService,
            sessionID: sessionID,
            monotonicNow: monotonicNow
        )
        activeSessions[sessionID] = ActiveSession(
            appContext: appContext,
            startedAt: now(),
            monotonicStartedAt: monotonicNow(),
            commitAuthorization: commitAuthorization,
            captureStopGate: captureStopGate,
            livePipeline: nil,
            setupTasks: [],
            editorTarget: nil,
            insertionGuard: nil,
            continuationContext: .unavailable
        )
        commitAuthorizations[sessionID] = commitAuthorization

        // Capture and session ownership are established before the controller
        // enqueues any display or overlay work. The callback must remain
        // synchronous and nonblocking so exact target binding can proceed
        // immediately on this actor.
        captureStarted(PressToTalkCaptureStopCapability(
            sessionID: sessionID,
            stopOperation: {
                _ = try await captureStopGate.stop()
            },
            cancelOperation: {
                await captureStopGate.cancel()
            },
            markStopRequestedOperation: {
                captureStopGate.markStopRequested()
            }
        ))

        // Audio is already running. Look up the focused field synchronously
        // before start returns; only bounded context reads are deferred. Every
        // session keeps the lookup as a refusal-only guard against a secure
        // field or a focus change before insertion. Only nearby text also uses
        // it as the exact target.
        let result = editorTargetCapture(appContext)
        activeSessions[sessionID]?.insertionGuard = InsertionTargetGuard(
            startCapture: result,
            lookup: editorTargetCapture
        )
        if options.nearbyContextEnabled {
            if case .success(let handle) = result {
                activeSessions[sessionID]?.editorTarget = handle
            }
            guard !Task.isCancelled,
                  !captureStopGate.hasSynchronousStopRequest,
                  !(await captureStopGate.hasReceivedStopRequest()),
                  activeSessions[sessionID] != nil else {
                return sessionID
            }
            let allowsContext = Self.supportsAutomaticContinuation(
                appContext: appContext,
                languageHints: options.languageHints
            )
            let setupTask = Task.detached { [weak self] in
                let prepared = await Self.prepareEditorCapture(
                    result,
                    allowsContext: allowsContext
                )
                await self?.installEditorCapture(
                    prepared,
                    sessionID: sessionID
                )
            }
            // Publish cancellation ownership before the next actor suspension.
            activeSessions[sessionID]?.setupTasks.append(setupTask)
            #if DEBUG
            if let editorSetupTaskObserver {
                await editorSetupTaskObserver(setupTask)
            }
            #endif
        }
        guard !Task.isCancelled,
              !captureStopGate.hasSynchronousStopRequest,
              !(await captureStopGate.hasReceivedStopRequest()),
              activeSessions[sessionID] != nil else {
            return sessionID
        }
        if options.livePreviewEnabled {
            let startsInPasswordField = activeSessions[sessionID]?.insertionGuard?.startFieldIsSecure == true
            activeSessions[sessionID]?.setupTasks.append(Task.detached { [weak self] in
                guard !startsInPasswordField else {
                    await self?.notifyLiveUnavailable(sessionID: sessionID, reason: .passwordField)
                    return
                }
                await self?.prepareLivePipeline(
                    sessionID: sessionID,
                    appContext: appContext,
                    options: options
                )
            })
        }
        return sessionID
    }

    #if DEBUG
    private var editorSetupTaskObserver: (@Sendable (Task<Void, Never>) async -> Void)?

    func setEditorSetupTaskObserver(_ observer: (@Sendable (Task<Void, Never>) async -> Void)?) {
        editorSetupTaskObserver = observer
    }

    private var liveAppendWaitObserver: (@Sendable () async -> Void)?

    func setLiveAppendWaitObserver(_ observer: (@Sendable () async -> Void)?) {
        liveAppendWaitObserver = observer
    }

    /// Replaces the clock of the busy-append grace period, so a test can
    /// measure the period without depending on how busy the machine is.
    struct LiveAppendGraceClock: Sendable {
        var now: @Sendable () -> ContinuousClock.Instant
        var sleep: @Sendable (Duration) async throws -> Void
    }

    private var liveAppendGraceClock: LiveAppendGraceClock?

    func setLiveAppendGraceClock(_ clock: LiveAppendGraceClock?) {
        liveAppendGraceClock = clock
    }

    private var livePumpPollObserver: (@Sendable () async -> Void)?

    /// Runs on the pump after a poll returns and before its frames are appended.
    func setLivePumpPollObserver(_ observer: (@Sendable () async -> Void)?) {
        livePumpPollObserver = observer
    }

    private var completionCheckpointObserver: (@Sendable (SessionID) -> Void)?

    /// Runs synchronously on the completion task at every ownership check, so
    /// tests can cancel a completion at each of its suspension points.
    func setCompletionCheckpointObserver(_ observer: (@Sendable (SessionID) -> Void)?) {
        completionCheckpointObserver = observer
    }
    #endif

    func liveHypothesisSchedulingEvaluationWatermark(
        sessionID: SessionID
    ) -> UInt64? {
        activeSessions[sessionID]?.livePipeline?.hypothesisSchedulingEvaluationWatermark
    }

    public func stopPressToTalk(sessionID: SessionID, languageHints: [String] = ["en-US"]) async throws -> InsertResult {
        try await endPressToTalkCapture(sessionID: sessionID)
        return try await completePressToTalk(
            sessionID: sessionID,
            languageHints: languageHints
        )
    }

    /// Ends microphone capture without waiting for transcription or insertion.
    public func endPressToTalkCapture(sessionID: SessionID) async throws {
        // Remove session before the first await so actor reentrancy cannot process
        // the same session twice while transcription/cleanup are in flight.
        guard let active = activeSessions.removeValue(forKey: sessionID) else {
            throw SessionCoordinatorError.sessionNotFound
        }

        // Stop scheduling provisional work immediately. Cancellation is not
        // awaited here: canonical capture closes first, and the caller can
        // release media before final inference begins in completePressToTalk.
        // The active-session removal is the stop signal. Do not cancel an
        // in-flight preview call: finish must be allowed to supersede it without
        // turning an ordinary stop into runtime-failure fallback.

        endingSessionIDs.insert(sessionID)
        endingSetupTasks[sessionID] = active.setupTasks
        var transferredCapture = false
        defer {
            endingSetupTasks.removeValue(forKey: sessionID)
            if !transferredCapture {
                for task in active.setupTasks { task.cancel() }
            }
            endingSessionIDs.remove(sessionID)
            cancelledEndingSessionIDs.remove(sessionID)
            #if os(macOS)
            if capturedSessions[sessionID] == nil {
                pendingEditorCaptures.removeValue(forKey: sessionID)
            }
            #endif
        }

        let captureStopReceipt: CaptureStopReceipt
        do {
            captureStopReceipt = try await active.captureStopGate.stop()
            if cancelledEndingSessionIDs.contains(sessionID) {
                await active.captureStopGate.cancel()
                throw CancellationError()
            }
        } catch {
            // No registry owns this session now, so release its live stream
            // here or the engine refuses every later session.
            if let live = active.livePipeline {
                live.pumpTask?.cancel()
                live.hypothesisTask?.cancel()
                if let engine = transcriptionEngine as? any LiveTranscriptionEngine {
                    _ = await live.streamer.cancel(sessionID: sessionID)
                    await engine.cancelLiveTranscription(session: live.identity)
                }
            }
            throw error
        }
        stepObserver(.captureClosed)
        let audioURL = captureStopReceipt.audioURL
        let captureDurationMS = Self.durationMilliseconds(
            from: active.monotonicStartedAt,
            to: captureStopReceipt.monotonicEndedAt
        )
        var capturedActive = active
        #if os(macOS)
        if let prepared = pendingEditorCaptures.removeValue(forKey: sessionID) {
            capturedActive.editorTarget = prepared.handle
            capturedActive.continuationContext = prepared.continuationContext
        }
        #endif
        capturedSessions[sessionID] = CapturedSession(
            active: capturedActive,
            audioURL: audioURL,
            captureDurationMS: captureDurationMS,
            captureInterruption: captureStopReceipt.interruption,
            recordClockStopRequestedAt: captureStopReceipt.recordClockStopRequestedAt
        )
        transferredCapture = true
    }

    /// Transcribes and inserts audio whose capture has already ended.
    public func completePressToTalk(
        sessionID: SessionID,
        languageHints: [String] = ["en-US"]
    ) async throws -> InsertResult {
        try await completePressToTalk(sessionID: sessionID, languageHints: languageHints, copyingBecause: nil)
    }

    /// Transcribes audio whose capture has already ended. With a
    /// `copyReason`, the text is copied instead of inserted: no app is
    /// activated and no keystroke is sent. History and usage are recorded
    /// as for any dictation.
    public func completePressToTalk(
        sessionID: SessionID,
        languageHints: [String] = ["en-US"],
        copyingBecause copyReason: InsertionCopyReason?
    ) async throws -> InsertResult {
        try await completePressToTalk(
            sessionID: sessionID,
            languageHints: languageHints,
            copyingBecause: copyReason,
            whenDelivered: nil
        )
    }

    /// As above. `whenDelivered` receives the result as soon as the text is inserted or copied,
    /// before History and the usage ledger are written, so the result can be shown without
    /// waiting for them. It is not called when nothing was delivered, and it must return at once:
    /// the writes wait for it. The returned result is the same with any History or usage warning
    /// added.
    public func completePressToTalk(
        sessionID: SessionID,
        languageHints: [String] = ["en-US"],
        copyingBecause copyReason: InsertionCopyReason?,
        whenDelivered: (@Sendable (InsertResult) -> Void)?
    ) async throws -> InsertResult {
        // A recording the recorder cut short is still transcribed; the result
        // says so, including when nothing in it was recognized as speech.
        let captureWarning = capturedSessions[sessionID]?.captureInterruption?.message
        var deliverWithWarning: (@Sendable (InsertResult) -> Void)?
        if let whenDelivered {
            deliverWithWarning = { delivered in
                var delivered = delivered
                delivered.captureWarning = captureWarning
                whenDelivered(delivered)
            }
        }
        var result = try await completeCapturedPressToTalk(
            sessionID: sessionID,
            languageHints: languageHints,
            copyReason: copyReason,
            whenDelivered: deliverWithWarning
        )
        result.captureWarning = captureWarning
        return result
    }

    /// Said instead of an insertion error when the Mac slept before the text could be inserted.
    /// It says nothing about History, because the entry isn't written yet.
    public static let sleptBeforeInserting = "Your Mac went to sleep, so the text wasn't inserted."

    /// Undo restored a discarded recording. Its wait for the text begins now, not at the discard.
    public func restoreDiscardedRecording(sessionID: SessionID) {
        capturedSessions[sessionID]?.recordClockStopRequestedAt = ContinuousClock.now
    }

    /// Hands over a recording whose text was neither delivered nor saved. The caller owns its file from then on.
    /// Nil when there is none.
    public func takeKeptRecording(sessionID: SessionID) -> KeptRecording? {
        failedSessions.removeValue(forKey: sessionID).map { KeptRecording(id: sessionID, captured: $0) }
    }

    /// Takes a kept recording back, to be completed like one that was just stopped. It need not
    /// have been recorded by this coordinator: settings can have replaced the runtime since.
    /// Returns false, and leaves the recording with the caller, when it can't be completed here.
    public func resumeKeptRecording(_ kept: KeptRecording) -> Bool {
        guard !isShutDown, kept.isAvailable, capturedSessions[kept.id] == nil else { return false }
        var captured = kept.captured
        // The live stream ended with the first try, and an unload may have revoked its permission
        // to insert.
        captured.active.livePipeline = nil
        captured.active.commitAuthorization = InsertionCommitAuthorization()
        captured.recordClockStopRequestedAt = ContinuousClock.now
        commitAuthorizations[kept.id] = captured.active.commitAuthorization
        capturedSessions[kept.id] = captured
        return true
    }

    /// From now on this recording's text is only saved in History, as not inserted. An insertion
    /// that has not reached its commit point is stopped; one that has keeps its real outcome.
    public func withholdInsertion(sessionID: SessionID) {
        guard capturedSessions[sessionID] != nil || completingSessionIDs.contains(sessionID) else { return }
        withheldSessionIDs.insert(sessionID)
        commitAuthorizations[sessionID]?.invalidate()
    }

    /// Whether a recording whose capture has ended is still held, waiting to
    /// be completed or canceled.
    public func holdsCapturedRecording(sessionID: SessionID) -> Bool {
        capturedSessions[sessionID] != nil
    }

    /// Inserts text that is not a new dictation, such as Paste Last
    /// Dictation, into `target` through the same transports and refusal-only
    /// target check as a dictation: a secure field gets a copy instead. It
    /// is attempted once and records nothing in History or Insights.
    public func insertText(_ text: String, into target: AppContext) async -> InsertResult {
        await insertText(text, into: target, concealed: false)
    }

    /// `concealed` says the text was meant for a secure field, so every copy
    /// of it, including a refusal or recovery copy, is marked concealed.
    public func insertText(_ text: String, into target: AppContext, concealed: Bool) async -> InsertResult {
        guard !isShutDown else {
            return InsertResult(status: .failed, method: .none, insertedText: text, errorMessage: "Steno is shutting down.",
                                copyIsConcealed: concealed ? true : nil)
        }
        #if os(macOS)
        let insertionGuard = InsertionTargetGuard(
            startCapture: editorTargetCapture(target),
            lookup: editorTargetCapture
        )
        let authorization = InsertionCommitAuthorization()
        let insertionService = self.insertionService
        var result = await withTaskCancellationHandler {
            await insertionService.insert(
                text: text,
                target: target,
                editorTarget: nil,
                insertionGuard: insertionGuard,
                clipboardRecoveryText: text,
                commitAuthorization: authorization,
                concealsCopy: concealed
            )
        } onCancel: {
            // As for a dictation: a cancel before the commit point stops it.
            authorization.invalidate()
        }
        result.landing = insertionGuard.landing(of: text)
        return result
        #else
        return await insertionService.insert(text: text, target: target)
        #endif
    }

    private func completeCapturedPressToTalk(
        sessionID: SessionID,
        languageHints: [String],
        copyReason: InsertionCopyReason?,
        whenDelivered: (@Sendable (InsertResult) -> Void)?
    ) async throws -> InsertResult {
        guard let pendingCaptured = capturedSessions[sessionID] else {
            throw SessionCoordinatorError.sessionNotFound
        }
        // Context binding may still be finishing after capture closed. Waiting
        // here cannot delay media resume, and lets a very short dictation retain
        // the same exact-target safety as a longer one.
        for task in pendingCaptured.active.setupTasks {
            await task.value
        }
        guard let captured = capturedSessions.removeValue(forKey: sessionID) else {
            throw SessionCoordinatorError.sessionNotFound
        }

        let audioURL = captured.audioURL
        // Until its text is delivered or saved, the file is the only copy of what was said.
        var keepsRecording = false
        defer { if !keepsRecording { try? FileManager.default.removeItem(at: audioURL) } }
        completingSessionIDs.insert(sessionID)
        defer {
            completingSessionIDs.remove(sessionID)
            cancelledCompletingSessionIDs.remove(sessionID)
            discardedCompletingSessionIDs.remove(sessionID)
            withheldSessionIDs.remove(sessionID)
            commitAuthorizations.removeValue(forKey: sessionID)
        }
        var progress = CompletionProgress.beforeInsertion
        do {
            return try await transcribeAndDeliver(
                captured, sessionID: sessionID, languageHints: languageHints, copyReason: copyReason,
                whenDelivered: whenDelivered, progress: &progress)
        } catch {
            if progress != .delivered, !Task.isCancelled, !isShutDown, !discardedCompletingSessionIDs.contains(sessionID) {
                var failed = captured
                if progress == .insertionStarted { failed.mayHaveInserted = true }
                failedSessions[sessionID] = failed
                keepsRecording = true
            }
            throw error
        }
    }

    /// How far a completion got, which decides what may be done with its recording if it fails.
    private enum CompletionProgress {
        case beforeInsertion
        /// Text may have reached an app, so another try must not insert it again.
        case insertionStarted
        /// The text is in an app, on the clipboard or in History.
        case delivered
    }

    private func transcribeAndDeliver(
        _ captured: CapturedSession,
        sessionID: SessionID,
        languageHints: [String],
        copyReason: InsertionCopyReason?,
        whenDelivered: (@Sendable (InsertResult) -> Void)?,
        progress: inout CompletionProgress
    ) async throws -> InsertResult {
        let active = captured.active
        // The session is no longer registered, so cancel(sessionID:) cannot
        // reach its live stream. Until the engine owns finalization, any throw
        // must release that stream here, or the engine refuses every later
        // session.
        var liveFinishInvoked = false
        // Step timings for the dictation record use their own clock reads, separate from the
        // capture clock that measures recording length.
        var transcriptionStartedAt = ContinuousClock.now
        let request: TranscriptionRequest
        var rawTranscript: RawTranscript
        do {
            try checkCompletionOwnership(sessionID: sessionID)
            if let frozenLiveRequest = active.livePipeline?.request {
                request = frozenLiveRequest
            } else {
                request = TranscriptionRequest(
                    languageHints: languageHints,
                    appContext: active.appContext,
                    hotTerms: await lexiconService.hotTerms(for: active.appContext, limit: 8)
                )
            }
            try checkCompletionOwnership(sessionID: sessionID)
            transcriptionStartedAt = ContinuousClock.now
            stepObserver(.transcriptionStarted)
            rawTranscript = try await authoritativeTranscript(
                captured: captured,
                request: request,
                sessionID: sessionID,
                liveFinishInvoked: &liveFinishInvoked
            )
        } catch {
            if !liveFinishInvoked,
               let live = active.livePipeline,
               let liveEngine = transcriptionEngine as? any LiveTranscriptionEngine {
                await liveEngine.cancelLiveTranscription(session: live.identity)
            }
            throw error
        }
        let transcriptionMS = Self.durationMilliseconds(from: transcriptionStartedAt, to: ContinuousClock.now)
        stepObserver(.transcribed)
        try checkCompletionOwnership(sessionID: sessionID)

        // Recognized text with no letter or digit, such as a lone "." from a
        // cough, is not speech. Spoken commands like "period" or "new line"
        // arrive as words and become symbols only in cleanup.
        if !Self.containsLetterOrDigit(rawTranscript.text) {
            return noSpeechResult()
        }

        if let sanitizedPromptContamination = sanitizePromptContamination(
            rawTranscript,
            request: request
        ) {
            if !Self.containsLetterOrDigit(sanitizedPromptContamination) {
                return noSpeechResult()
            }
            rawTranscript.text = sanitizedPromptContamination
        }

        let cleanupStartedAt = ContinuousClock.now
        // Capture what the user actually dictated before a command or snippet
        // trigger can transform it into a different insertion payload.
        let spokenText = rawTranscript.text
        let continuationPolicy = DictationContinuationPolicy()
        let directivePlan = continuationPolicy.prepareDirective(in: rawTranscript.text)
        var cleanupTranscript = rawTranscript
        cleanupTranscript.text = directivePlan.textForCleanup
        cleanupTranscript.text = await snippetService.apply(
            to: cleanupTranscript.text,
            appContext: active.appContext
        )
        let historyRawText = directivePlan.kind == .none
            ? cleanupTranscript.text
            : rawTranscript.text
        try checkCompletionOwnership(sessionID: sessionID)

        let profile = await styleProfileService.resolve(for: active.appContext)
        try checkCompletionOwnership(sessionID: sessionID)
        let lexicon = await lexiconService.snapshot(for: active.appContext)
        try checkCompletionOwnership(sessionID: sessionID)

        let cleanupResult = try await prepareCleanTranscript(
            raw: cleanupTranscript,
            profile: profile,
            lexicon: lexicon,
            appContext: active.appContext
        )
        try checkCompletionOwnership(sessionID: sessionID)

        var cleanedTranscript = cleanupResult.transcript
        cleanedTranscript.text = continuationPolicy.applyDirective(
            directivePlan,
            toCleanedText: cleanedTranscript.text
        )
        // Cleanup can remove everything, for example fillers under the
        // aggressive policy. Nothing is left to insert or record.
        if cleanedTranscript.text.trimmingCharacters(in: .whitespaces).isEmpty {
            return noSpeechResult()
        }
        if directivePlan.kind != .none {
            cleanedTranscript.edits.append(TranscriptEdit(
                kind: .commandTransform,
                from: spokenText,
                to: cleanedTranscript.text
            ))
        }
        let cleanupMS = Self.durationMilliseconds(from: cleanupStartedAt, to: ContinuousClock.now)
        stepObserver(.cleanedUp)

        #if os(macOS)
        let validatedContext = await revalidatedContinuationContext(for: active)
        try checkCompletionOwnership(sessionID: sessionID)
        let protectedTerms = Self.protectedTerms(request: request, lexicon: lexicon)
        let insertionPayload = continuationPolicy.shapeInsertionPayload(
            cleanedText: cleanedTranscript.text,
            context: validatedContext,
            protectedTerms: protectedTerms
        ).text
        try checkCompletionOwnership(sessionID: sessionID)
        let insertionCommitAuthorization = active.commitAuthorization
        let insertionService = self.insertionService
        progress = .insertionStarted
        let insertionStartedAt = ContinuousClock.now
        let startedPrivate = active.insertionGuard?.startFieldIsSecure == true
        let withheldResult = InsertResult(
            status: .failed,
            method: .none,
            insertedText: cleanedTranscript.text,
            errorMessage: Self.sleptBeforeInserting,
            copyIsConcealed: startedPrivate ? true : nil
        )
        let isWithheld = withheldSessionIDs.contains(sessionID)
        var insertResult = await withTaskCancellationHandler {
            if isWithheld { return withheldResult }
            if let copyReason {
                return await insertionService.copyWithoutInserting(
                    text: cleanedTranscript.text,
                    reason: copyReason,
                    concealed: startedPrivate,
                    commitAuthorization: insertionCommitAuthorization
                )
            }
            return await insertionService.insert(
                text: insertionPayload,
                target: active.appContext,
                editorTarget: active.editorTarget,
                insertionGuard: active.insertionGuard,
                clipboardRecoveryText: cleanedTranscript.text,
                commitAuthorization: insertionCommitAuthorization
            )
        } onCancel: {
            // UI cancellation cancels the completion task directly. Invalidate
            // the same process-local authorization synchronously so an AX or
            // CGEvent commit cannot slip through while the insertion await is
            // suspended. A transport that already committed retains its
            // exactly-once owner-completes semantics.
            insertionCommitAuthorization.invalidate()
        }
        #else
        progress = .insertionStarted
        let insertionStartedAt = ContinuousClock.now
        var insertResult = await insertionService.insert(
            text: cleanedTranscript.text,
            target: active.appContext
        )
        #endif
        #if os(macOS)
        insertResult.landing = active.editorTarget?.landing(of: insertionPayload)
            ?? active.insertionGuard?.landing(of: insertionPayload)
        if withheldSessionIDs.contains(sessionID), insertResult.delivery == .failed {
            // Stopped before it wrote anything. A field found private on the way stays private.
            let concealed = insertResult.copyIsConcealed
            insertResult = withheldResult
            insertResult.copyIsConcealed = concealed ?? withheldResult.copyIsConcealed
        }
        #endif
        let insertionFinishedAt = ContinuousClock.now
        stepObserver(.inserted)
        let insertionMS = Self.durationMilliseconds(from: insertionStartedAt, to: insertionFinishedAt)
        let insertionCommitted = insertResult.status == .inserted || insertResult.status == .copiedOnly
        if insertionCommitted {
            progress = .delivered
        } else {
            try checkCompletionOwnership(sessionID: sessionID)
        }
        insertResult.cleanupOutcome = cleanupResult.outcome
        if insertionCommitted, let whenDelivered {
            whenDelivered(insertResult)
        }

        let cleanupComparison = CleanupChangeRecord.compare(from: historyRawText, to: cleanedTranscript.text)
        let entry = TranscriptEntry(
            createdAt: active.startedAt,
            appBundleID: active.appContext.bundleIdentifier,
            rawText: historyRawText,
            cleanText: cleanedTranscript.text,
            durationMS: rawTranscript.durationMS,
            // Audio artifacts are ephemeral; do not persist paths that are deleted on return.
            audioURL: nil,
            insertionStatus: insertResult.status,
            pasteAttempted: insertResult.pasteAttempted,
            concealedCopy: insertResult.copyIsConcealed,
            record: DictationRecord(
                schemaVersion: DictationRecord.currentSchemaVersion,
                attemptID: sessionID,
                outcome: DictationRecord.outcomeName(for: insertResult),
                copyReason: DictationRecord.copyReasonName(for: insertResult),
                recordingMS: captured.captureDurationMS,
                transcriptionMS: transcriptionMS,
                cleanupMS: cleanupMS,
                insertionMS: insertionMS,
                endToEndMS: captured.recordClockStopRequestedAt.map {
                    Self.durationMilliseconds(from: $0, to: insertionFinishedAt)
                },
                microphoneName: await captureService.takeInputDeviceName(sessionID: sessionID),
                modelName: recordSettings.modelName,
                modelID: recordSettings.modelID,
                language: request.languageHints.first,
                vadEnabled: recordSettings.vadEnabled,
                cleanupStyle: profile.fillerPolicy.rawValue,
                insertionMethod: DictationRecord.insertionMethodName(for: insertResult),
                appName: active.appContext.appName,
                appBundleID: active.appContext.bundleIdentifier,
                cleanupChanges: cleanupComparison.changes,
                cleanupChangeCount: cleanupComparison.changeCount,
                cleanupComparisonSkipped: cleanupComparison.wasSkipped ? true : nil
            )
        )
        do {
            try await historyStore.append(entry: entry)
            progress = .delivered
        } catch {
            // Delivery already happened (or was attempted) exactly once. A
            // History write failure is reported alongside that outcome and
            // never turns it into a failed transcription.
            StenoKitDiagnostics.logger.error("Transcript history write failed after insertion.")
            insertResult.historyWarning = error.localizedDescription
        }
        stepObserver(.historySaved)
        // Canceled and in neither an app nor History, it never happened. Once History has it, the
        // ledger counts it too, so the two agree.
        if !insertionCommitted, insertResult.historyWarning != nil {
            try checkCompletionOwnership(sessionID: sessionID)
        }

        if let usageRecorder {
            let event = UsageEvent.live(
                from: entry,
                captureDurationMS: captured.captureDurationMS,
                edits: cleanedTranscript.edits,
                spokenText: spokenText
            )
            do {
                try await usageRecorder.record(event: event)
            } catch {
                StenoKitDiagnostics.logger.error("Usage analytics event write failed.")
                insertResult.usageAnalyticsWarning = "This session’s exact usage details couldn’t be saved. Insights may show an estimate."
            }
            stepObserver(.usageRecorded)
        }
        if !insertionCommitted {
            try checkCompletionOwnership(sessionID: sessionID)
        }

        return insertResult
    }

    private func noSpeechResult() -> InsertResult {
        InsertResult(status: .noSpeech, method: .none, insertedText: "", copyIsConcealed: nil)
    }

    private static func containsLetterOrDigit(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    private func prepareLivePipeline(
        sessionID: SessionID,
        appContext: AppContext,
        options: SessionStartOptions
    ) async {
        guard !captureStopWasRequested(sessionID: sessionID) else { return }
        guard let liveEngine = transcriptionEngine as? any LiveTranscriptionEngine else {
            await notifyLiveUnavailable(
                sessionID: sessionID,
                reason: .runtimeUnavailable
            )
            return
        }
        guard let audioURL = await captureService.canonicalCaptureURL(sessionID: sessionID),
              activeSessions[sessionID] != nil,
              !captureStopWasRequested(sessionID: sessionID),
              let streamer = try? CanonicalWAVFrameStreamer(
                  sessionID: sessionID,
                  audioURL: audioURL,
                  maximumFramesPerPoll: 1
              ) else {
            await notifyLiveUnavailable(
                sessionID: sessionID,
                reason: .canonicalCaptureUnavailable
            )
            return
        }

        let request = TranscriptionRequest(
            languageHints: options.languageHints,
            appContext: appContext,
            hotTerms: await lexiconService.hotTerms(for: appContext, limit: 8)
        )
        guard activeSessions[sessionID] != nil,
              !captureStopWasRequested(sessionID: sessionID) else { return }

        do {
            let identity = try await liveEngine.startLiveTranscription(
                sessionID: sessionID,
                controllerGeneration: options.controllerGeneration,
                request: request
            )
            guard activeSessions[sessionID] != nil,
                  !captureStopWasRequested(sessionID: sessionID),
                  identity.sessionID == sessionID,
                  identity.controllerGeneration == options.controllerGeneration else {
                await liveEngine.cancelLiveTranscription(session: identity)
                return
            }

            activeSessions[sessionID]?.livePipeline = LivePipeline(
                identity: identity,
                streamer: streamer,
                reducer: ProvisionalTranscriptReducer(session: identity),
                request: request
            )
            let pump = Task { [weak self] in
                guard let self else { return }
                await self.runLivePump(sessionID: sessionID)
            }
            activeSessions[sessionID]?.livePipeline?.pumpTask = pump
        } catch is CancellationError {
            return
        } catch {
            guard !captureStopWasRequested(sessionID: sessionID) else { return }
            await notifyLiveUnavailable(
                sessionID: sessionID,
                reason: .runtimeUnavailable
            )
        }
    }

    private func runLivePump(sessionID: SessionID) async {
        while !Task.isCancelled {
            guard !captureStopWasRequested(sessionID: sessionID),
                  let pipeline = activeSessions[sessionID]?.livePipeline else {
                return
            }
            guard !pipeline.failed else { return }

            // Busy from poll through append. A polled frame has left the
            // canonical stream, so finalization must wait for it to reach the
            // runtime; otherwise the tail drain resumes after a missing frame
            // and the runtime rejects the gap.
            let appendActivity = pipeline.appendActivity
            appendActivity.begin()
            do {
                do {
                    defer { appendActivity.end() }
                    let poll = try await pipeline.streamer.poll(sessionID: sessionID)
                    #if DEBUG
                    if !poll.frames.isEmpty, let livePumpPollObserver {
                        await livePumpPollObserver()
                    }
                    #endif
                    try await processLiveFrames(poll.frames, sessionID: sessionID, identity: pipeline.identity)
                }
                launchPendingLiveHypothesisFromPump(sessionID: sessionID)
            } catch is CancellationError {
                return
            } catch {
                await failLivePipeline(sessionID: sessionID)
                return
            }

            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }

    /// Appends frames the pump has already polled. They are appended even if
    /// capture stopped meanwhile, because the final's tail drain continues
    /// after them; only a cancelled session discards them.
    private func processLiveFrames(
        _ frames: [LivePCMFrame],
        sessionID: SessionID,
        identity: LiveTranscriptionSession
    ) async throws {
        guard !frames.isEmpty,
              let liveEngine = transcriptionEngine as? any LiveTranscriptionEngine else {
            return
        }

        for frame in frames {
            try Task.checkCancellation()
            try await liveEngine.appendLiveAudio(frame, session: identity)
            try Task.checkCancellation()
            if activeSessions[sessionID]?.livePipeline?.identity == identity {
                activeSessions[sessionID]?.livePipeline?.decodedAudioWatermark =
                    frame.sampleOffset + UInt64(frame.sampleCount)
            }
        }

        guard !captureStopWasRequested(sessionID: sessionID),
              let pipeline = activeSessions[sessionID]?.livePipeline else {
            return
        }
        activeSessions[sessionID]?.livePipeline?.hypothesisSchedulingEvaluationWatermark =
            pipeline.decodedAudioWatermark
        guard pipeline.decodedAudioWatermark >= pipeline.lastHypothesisWatermark
                + Self.minimumLiveHypothesisAdvanceSamples else {
            return
        }
        let pending = LivePipeline.PendingHypothesis(
            watermark: pipeline.decodedAudioWatermark
        )
        guard pipeline.hypothesisTask == nil else {
            activeSessions[sessionID]?.livePipeline?.pendingHypothesis = pending
            return
        }
        launchLiveHypothesis(pending, sessionID: sessionID)
    }

    private func launchLiveHypothesis(
        _ pending: LivePipeline.PendingHypothesis,
        sessionID: SessionID
    ) {
        guard !captureStopWasRequested(sessionID: sessionID),
              var pipeline = activeSessions[sessionID]?.livePipeline,
              !pipeline.failed,
              pipeline.hypothesisTask == nil else {
            return
        }
        let identity = pipeline.identity
        let revision = pipeline.revision &+ 1
        pipeline.revision = revision
        pipeline.lastHypothesisWatermark = pending.watermark
        pipeline.pendingHypothesis = nil
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLiveHypothesis(
                sessionID: sessionID,
                identity: identity,
                revision: revision,
                watermark: pending.watermark
            )
        }
        pipeline.hypothesisTask = task
        activeSessions[sessionID]?.livePipeline = pipeline
    }

    private func performLiveHypothesis(
        sessionID: SessionID,
        identity: LiveTranscriptionSession,
        revision: UInt64,
        watermark: UInt64
    ) async {
        guard !captureStopWasRequested(sessionID: sessionID),
              let liveEngine = transcriptionEngine as? any LiveTranscriptionEngine else { return }
        do {
            let received = try await liveEngine.requestLiveHypothesis(
                session: identity,
                revision: revision,
                decodedAudioWatermark: watermark
            )
            try Task.checkCancellation()
            guard !captureStopWasRequested(sessionID: sessionID),
                  var current = activeSessions[sessionID]?.livePipeline,
                  current.identity == identity else {
                return
            }

            let isCorrelatedResponse = received.kind == .hypothesis
                && received.session == identity
                && received.revision == revision
                && received.decodedAudioWatermark == watermark
            let snapshot = current.reducer.snapshot
            let hasOrderingRejection = snapshot.lastAcceptedRevision.map {
                received.revision <= $0
            } == true
                || snapshot.decodedAudioWatermark.map {
                    received.decodedAudioWatermark < $0
                } == true
                || snapshot.emittedAtMonotonicNanos.map {
                    received.emittedAtMonotonicNanos < $0
                } == true
            let isSuppressedWithoutText = received.speechEvidence != .speechDetected
                || !received.fullHypothesisText.contains(where: { !$0.isWhitespace })

            // Correlation, ordering, and no-speech decisions never need the
            // rolling-window assembler. Reduce them first so rejected or
            // suppressed payloads cannot become reconstruction history.
            if !isCorrelatedResponse || hasOrderingRejection || isSuppressedWithoutText {
                var candidateReducer = current.reducer
                let reduction = candidateReducer.reduce(received)
                current.hypothesisTask = nil

                if isCorrelatedResponse {
                    // Exact correlated ordering rejections and suppressed
                    // hypotheses retain reducer counters/order watermarks.
                    current.reducer = candidateReducer
                } else if case .rejected = reduction.outcome {
                    // Preserve reducer rejection telemetry when its own
                    // identity/order checks reject an uncorrelated response.
                    current.reducer = candidateReducer
                }

                activeSessions[sessionID]?.livePipeline = current
                return
            }

            var candidateAssembler = current.hypothesisAssembler
            let assembledText: String
            let replacesContinuityWindow: Bool
            switch candidateAssembler.assemble(
                rollingText: received.fullHypothesisText,
                stablePrefix: current.reducer.snapshot.stablePrefix
            ) {
            case .accepted(let text):
                assembledText = text
                replacesContinuityWindow = false
            case .replacementWindow(let text, _):
                assembledText = text
                replacesContinuityWindow = true
            case .unavailable(let reason):
                throw LiveHypothesisAssemblyError.unavailable(reason)
            }
            let event = LiveTranscriptionEvent(
                kind: received.kind,
                session: received.session,
                revision: received.revision,
                decodedAudioWatermark: received.decodedAudioWatermark,
                emittedAtMonotonicNanos: received.emittedAtMonotonicNanos,
                fullHypothesisText: assembledText,
                speechEvidence: received.speechEvidence
            )
            var candidateReducer = current.reducer
            if replacesContinuityWindow {
                candidateReducer.beginContinuityWindowReplacement()
            }
            let reduction = candidateReducer.reduce(event)
            if reduction.outcome == .accepted {
                current.trail.update(window: received.fullHypothesisText, watermark: received.decodedAudioWatermark)
                current.reducer = candidateReducer
                current.hypothesisAssembler = candidateAssembler
            } else if !replacesContinuityWindow {
                // Preserve existing rejection telemetry without committing a
                // speculative continuity reset.
                current.reducer = candidateReducer
            }
            current.hypothesisTask = nil
            activeSessions[sessionID]?.livePipeline = current
            if reduction.outcome == .accepted,
               !captureStopWasRequested(sessionID: sessionID) {
                var shown = reduction.snapshot
                shown.words = current.trail.words
                await liveSnapshotHandler(shown)
            }
            // A queued preview is launched only by the pump, between its own
            // appends. Launching it here could reach the runtime while an
            // append is awaiting acknowledgement, which the runtime rejects.
        } catch is CancellationError {
            if activeSessions[sessionID]?.livePipeline?.identity == identity {
                activeSessions[sessionID]?.livePipeline?.hypothesisTask = nil
            }
        } catch {
            if activeSessions[sessionID]?.livePipeline?.identity == identity {
                activeSessions[sessionID]?.livePipeline?.hypothesisTask = nil
                await failLivePipeline(sessionID: sessionID)
            }
        }
    }

    /// Runs only on the pump, whose appends have all been acknowledged at
    /// this point. Active ownership is required, so ordinary stop never
    /// launches queued preview.
    private func launchPendingLiveHypothesisFromPump(sessionID: SessionID) {
        guard let latest = activeSessions[sessionID]?.livePipeline,
              latest.hypothesisTask == nil,
              let pending = latest.pendingHypothesis else {
            return
        }
        launchLiveHypothesis(pending, sessionID: sessionID)
    }

    private func failLivePipeline(sessionID: SessionID) async {
        guard !captureStopWasRequested(sessionID: sessionID),
              var pipeline = activeSessions[sessionID]?.livePipeline,
              !pipeline.failed else { return }
        pipeline.failed = true
        let shouldNotify = !pipeline.unavailableNotified
        pipeline.unavailableNotified = true
        activeSessions[sessionID]?.livePipeline = pipeline
        // Keep the identity and canonical stream alive. A retained engine marks
        // a failed preview internally and uses finishLiveTranscription to route
        // the completed WAV through its exactly-once authoritative fallback.
        if shouldNotify {
            await liveUnavailableHandler(sessionID, .streamFailed)
        }
    }

    private func notifyLiveUnavailable(
        sessionID: SessionID,
        reason: LiveTranscriptUnavailableReason
    ) async {
        guard activeSessions[sessionID] != nil,
              !captureStopWasRequested(sessionID: sessionID) else { return }
        await liveUnavailableHandler(sessionID, reason)
    }

    private func captureStopWasRequested(sessionID: SessionID) -> Bool {
        guard let active = activeSessions[sessionID] else { return true }
        return active.captureStopGate.hasSynchronousStopRequest
    }

    private func authoritativeTranscript(
        captured: CapturedSession,
        request: TranscriptionRequest,
        sessionID: SessionID,
        liveFinishInvoked: inout Bool
    ) async throws -> RawTranscript {
        guard let live = captured.active.livePipeline,
              let liveEngine = transcriptionEngine as? any LiveTranscriptionEngine else {
            return try await transcriptionEngine.transcribe(
                audioURL: captured.audioURL,
                request: request
            )
        }

        try checkCompletionOwnership(sessionID: sessionID)

        var completedSummary: LivePCMStreamSummary?
        do {
            // The pump may have already handed one canonical frame to the
            // runtime when capture closes. Give a healthy append a short,
            // content-free grace period to acknowledge before tail draining,
            // so finalization never races a second append. A stuck append must
            // not delay normal stop indefinitely; after the grace period the
            // runtime's exactly-once final path owns fail-closed fallback.
            let pumpAppendIsIdle = try await waitForLiveAppendIdle(
                live.appendActivity,
                sessionID: sessionID
            )
            var poll = try await live.streamer.finalize(sessionID: sessionID)
            var drainIterations = 0
            var acceptsTailAppends = pumpAppendIsIdle
            drainLoop: while true {
                for frame in poll.frames {
                    try checkCompletionOwnership(sessionID: sessionID)
                    if acceptsTailAppends {
                        do {
                            try await liveEngine.appendLiveAudio(frame, session: live.identity)
                        } catch {
                            // The live engine owns failed-stream fallback. Keep
                            // draining for byte-exact summary, then finish once.
                            acceptsTailAppends = false
                        }
                    }
                }
                switch poll.state {
                case .finalized(let finalizedSummary):
                    completedSummary = finalizedSummary
                    break drainLoop
                case .draining, .streaming, .waitingForHeader:
                    drainIterations += 1
                    guard drainIterations <= 4_096 else {
                        throw CanonicalWAVFrameStreamerError.inconsistentDataSize
                    }
                    poll = try await live.streamer.drain(sessionID: sessionID)
                case .cancelled, .staleSession:
                    throw CancellationError()
                }
            }
        } catch is CancellationError {
            await liveEngine.cancelLiveTranscription(session: live.identity)
            throw CancellationError()
        } catch {
            await liveEngine.cancelLiveTranscription(session: live.identity)
            try checkCompletionOwnership(sessionID: sessionID)
            return try await transcriptionEngine.transcribe(
                audioURL: captured.audioURL,
                request: request
            )
        }

        try checkCompletionOwnership(sessionID: sessionID)
        guard let summary = completedSummary else {
            throw CanonicalWAVFrameStreamerError.inconsistentDataSize
        }
        // From this ownership transfer onward, no coordinator fallback is
        // legal: the live engine either returns its authoritative result or its
        // single internal canonical fallback error propagates to the caller.
        liveFinishInvoked = true
        return try await liveEngine.finishLiveTranscription(
            session: live.identity,
            canonicalAudioURL: captured.audioURL,
            streamSummary: summary,
            request: live.request
        )
    }

    private func waitForLiveAppendIdle(
        _ activity: LiveAppendActivity,
        sessionID: SessionID
    ) async throws -> Bool {
        #if DEBUG
        if !activity.isIdle, let liveAppendWaitObserver {
            // Let tests observe the busy append before starting its grace period.
            await liveAppendWaitObserver()
            try checkCompletionOwnership(sessionID: sessionID)
        }
        #endif
        let clock = ContinuousClock()
        var now: @Sendable () -> ContinuousClock.Instant = { clock.now }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        #if DEBUG
        if let liveAppendGraceClock {
            now = liveAppendGraceClock.now
            sleep = liveAppendGraceClock.sleep
        }
        #endif
        let deadline = now().advanced(by: .milliseconds(150))
        while !activity.isIdle {
            try checkCompletionOwnership(sessionID: sessionID)
            guard now() < deadline else { return false }
            try await sleep(.milliseconds(5))
        }
        return true
    }

    #if os(macOS)
    private nonisolated static func prepareEditorCapture(
        _ result: Result<EditorTargetHandle, EditorTargetUnavailableReason>,
        allowsContext: Bool
    ) async -> PreparedEditorCapture {
        guard !Task.isCancelled else {
            return PreparedEditorCapture(
                handle: nil,
                continuationContext: .unavailable
            )
        }
        switch result {
        case .failure:
            return PreparedEditorCapture(
                handle: nil,
                continuationContext: .unavailable
            )
        case .success(let handle):
            guard allowsContext,
                  supportsAutomaticContinuationSurface(metadata: handle.metadata) else {
                return PreparedEditorCapture(
                    handle: handle,
                    continuationContext: .unavailable
                )
            }
            let contextResult = await handle.context()
            guard !Task.isCancelled else {
                return PreparedEditorCapture(
                    handle: nil,
                    continuationContext: .unavailable
                )
            }
            switch contextResult {
            case .unavailable:
                return PreparedEditorCapture(
                    handle: handle,
                    continuationContext: .unavailable
                )
            case .available(let context):
                return PreparedEditorCapture(
                    handle: handle,
                    continuationContext: .validated(ContinuationContextSnapshot(
                        targetIdentityToken: handle.targetIdentityToken.uuidString,
                        leadingText: context.prefix,
                        trailingText: context.suffix,
                        boundaryStyle: continuationBoundaryStyle(
                            leadingText: context.prefix,
                            trailingText: context.suffix
                        )
                    ))
                )
            }
        }
    }

    private func installEditorCapture(
        _ prepared: PreparedEditorCapture,
        sessionID: SessionID
    ) {
        if activeSessions[sessionID] != nil {
            activeSessions[sessionID]?.editorTarget = prepared.handle
            activeSessions[sessionID]?.continuationContext = prepared.continuationContext
            return
        }
        if capturedSessions[sessionID] != nil {
            capturedSessions[sessionID]?.active.editorTarget = prepared.handle
            capturedSessions[sessionID]?.active.continuationContext = prepared.continuationContext
            return
        }
        if endingSessionIDs.contains(sessionID) {
            pendingEditorCaptures[sessionID] = prepared
        }
    }

    private func revalidatedContinuationContext(for active: ActiveSession) async -> ContinuationContextState {
        guard let handle = active.editorTarget else { return .unavailable }
        switch await handle.revalidate() {
        case .success:
            break
        case .failure(let reason):
            return Self.isTargetCompromised(reason) ? .drifted : .unavailable
        }
        guard case .validated = active.continuationContext else { return .unavailable }
        switch await handle.context() {
        case .available:
            return active.continuationContext
        case .unavailable(let reason):
            return Self.isTargetCompromised(reason) ? .drifted : .unavailable
        }
    }
    #endif

    private static func supportsAutomaticContinuation(
        appContext: AppContext,
        languageHints: [String]
    ) -> Bool {
        let supportedOrdinaryProseBundleIDs: Set<String> = [
            "com.apple.mail",
            "com.apple.notes",
            "com.apple.textedit",
        ]
        guard appContext != .unknown,
              !appContext.isIDE,
              !appContext.isRemoteDesktop,
              let language = languageHints.first?.lowercased(),
              language == "en" || language.hasPrefix("en-") || language.hasPrefix("en_"),
              supportedOrdinaryProseBundleIDs.contains(
                  appContext.bundleIdentifier.lowercased()
              ) else {
            return false
        }
        return true
    }

    private nonisolated static func supportsAutomaticContinuationSurface(
        metadata: EditorTargetMetadata
    ) -> Bool {
        guard !metadata.isProtected,
              metadata.subrole == nil else {
            return false
        }
        switch metadata.role {
        case "AXTextArea", "AXTextField":
            return true
        default:
            return false
        }
    }

    private enum ContinuationBoundaryScriptSignal: Equatable {
        case latin
        case number
        case eastAsianWithoutInterwordSpacing
        case thaiWithoutInterwordSpacing
        case ambiguous
    }

    /// Classifies only the nearest word-bearing grapheme on either side of the
    /// insertion point. English language preference plus a Latin boundary is
    /// positive evidence for interword spacing. Mixed or unrecognized scripts
    /// remain unknown; no-space behavior requires matching evidence on both
    /// sides of the boundary.
    nonisolated static func continuationBoundaryStyle(
        leadingText: String,
        trailingText: String
    ) -> ContinuationBoundaryStyle {
        let signals = [
            nearestBoundarySignalBeforeInsertion(in: leadingText),
            nearestBoundarySignalAfterInsertion(in: trailingText),
        ].compactMap { $0 }

        guard !signals.isEmpty,
              !signals.contains(.ambiguous) else {
            return .unknown
        }
        if signals.contains(.latin),
           signals.allSatisfy({ $0 == .latin || $0 == .number }) {
            return .usesInterwordSpacing
        }
        if signals.count == 2,
           signals.allSatisfy({ $0 == .eastAsianWithoutInterwordSpacing }) {
            return .doesNotUseInterwordSpacing
        }
        if signals.count == 2,
           signals.allSatisfy({ $0 == .thaiWithoutInterwordSpacing }) {
            return .doesNotUseInterwordSpacing
        }
        return .unknown
    }

    private nonisolated static func nearestBoundarySignalBeforeInsertion(
        in text: String
    ) -> ContinuationBoundaryScriptSignal? {
        for grapheme in text.reversed() where !isBoundarySeparator(grapheme) {
            return boundaryScriptSignal(for: grapheme)
        }
        return nil
    }

    private nonisolated static func nearestBoundarySignalAfterInsertion(
        in text: String
    ) -> ContinuationBoundaryScriptSignal? {
        for grapheme in text where !isBoundarySeparator(grapheme) {
            return boundaryScriptSignal(for: grapheme)
        }
        return nil
    }

    private nonisolated static func isBoundarySeparator(_ grapheme: Character) -> Bool {
        grapheme.isWhitespace || grapheme.isPunctuation
    }

    private nonisolated static func boundaryScriptSignal(
        for grapheme: Character
    ) -> ContinuationBoundaryScriptSignal {
        var signal: ContinuationBoundaryScriptSignal?
        for scalar in grapheme.unicodeScalars {
            if isCombiningMark(scalar) || isVariationSelector(scalar) {
                continue
            }
            let candidate: ContinuationBoundaryScriptSignal
            if isLatinScalar(scalar) {
                candidate = .latin
            } else if scalar.properties.numericType != nil {
                candidate = .number
            } else if isEastAsianNoSpacingScalar(scalar) {
                candidate = .eastAsianWithoutInterwordSpacing
            } else if isThaiScalar(scalar) {
                candidate = .thaiWithoutInterwordSpacing
            } else {
                return .ambiguous
            }
            if let signal, signal != candidate {
                return .ambiguous
            }
            signal = candidate
        }
        return signal ?? .ambiguous
    }

    private nonisolated static func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return false
        }
    }

    private nonisolated static func isVariationSelector(_ scalar: Unicode.Scalar) -> Bool {
        (0xFE00...0xFE0F).contains(scalar.value)
            || (0xE0100...0xE01EF).contains(scalar.value)
    }

    private nonisolated static func isLatinScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0041...0x005A, 0x0061...0x007A,
             0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x024F,
             0x1D00...0x1DBF, 0x1E00...0x1EFF,
             0xA720...0xA7FF, 0xAB30...0xAB6F,
             0xFF21...0xFF3A, 0xFF41...0xFF5A:
            return true
        default:
            return false
        }
    }

    private nonisolated static func isEastAsianNoSpacingScalar(
        _ scalar: Unicode.Scalar
    ) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FFF, 0x3040...0x312F, 0x31A0...0x31FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0xFF66...0xFF9D, 0x20000...0x323AF:
            return true
        default:
            return false
        }
    }

    private nonisolated static func isThaiScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x0E00...0x0E7F).contains(scalar.value)
    }

    private nonisolated static func isTargetCompromised(
        _ reason: EditorTargetUnavailableReason
    ) -> Bool {
        switch reason {
        case .applicationUnavailable,
             .applicationNotFrontmost,
             .bundleIdentifierMismatch,
             .processIdentityUnavailable,
             .focusedWindowUnavailable,
             .focusedElementUnavailable,
             .secureOrProtectedElement,
             .targetChanged:
            return true
        case .accessibilityPermissionMissing,
             .unsupportedElement,
             .selectionUnavailable,
             .malformedSelection,
             .characterCountUnavailable,
             .parameterizedTextUnavailable,
             .selectedTextNotSettable,
             .cancelled,
             .timedOut,
             .accessibilityError:
            return false
        }
    }

    private static func protectedTerms(
        request: TranscriptionRequest,
        lexicon: PersonalLexicon
    ) -> Set<String> {
        var terms = Set(request.hotTerms)
        for entry in lexicon.entries {
            terms.insert(entry.term)
            terms.insert(entry.preferred)
            terms.formUnion(entry.aliases)
        }
        return terms
    }

    private static func durationMilliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Int {
        let components = start.duration(to: end).components
        let milliseconds = (Double(components.seconds) * 1_000)
            + (Double(components.attoseconds) / 1_000_000_000_000_000)
        guard milliseconds.isFinite, milliseconds > 0 else { return 0 }
        let rounded = milliseconds.rounded()
        guard rounded < Double(Int.max) else { return Int.max }
        return Int(rounded)
    }

    public func cancel(sessionID: SessionID) async {
        commitAuthorizations[sessionID]?.invalidate()
        var captureStopGate: CaptureStopGate?
        if let active = activeSessions.removeValue(forKey: sessionID) {
            captureStopGate = active.captureStopGate
            for task in active.setupTasks { task.cancel() }
            active.livePipeline?.pumpTask?.cancel()
            active.livePipeline?.hypothesisTask?.cancel()
            if let live = active.livePipeline,
               let engine = transcriptionEngine as? any LiveTranscriptionEngine {
                await live.streamer.cancel(sessionID: sessionID)
                await engine.cancelLiveTranscription(session: live.identity)
            }
        }
        if endingSessionIDs.contains(sessionID) {
            cancelledEndingSessionIDs.insert(sessionID)
            for task in endingSetupTasks[sessionID] ?? [] { task.cancel() }
        }
        #if os(macOS)
        pendingEditorCaptures.removeValue(forKey: sessionID)
        #endif
        if let captured = capturedSessions.removeValue(forKey: sessionID) {
            captureStopGate = captured.active.captureStopGate
            for task in captured.active.setupTasks { task.cancel() }
            captured.active.livePipeline?.pumpTask?.cancel()
            captured.active.livePipeline?.hypothesisTask?.cancel()
            if let live = captured.active.livePipeline,
               let engine = transcriptionEngine as? any LiveTranscriptionEngine {
                _ = await live.streamer.cancel(sessionID: sessionID)
                await engine.cancelLiveTranscription(session: live.identity)
            }
        }
        if completingSessionIDs.contains(sessionID) {
            cancelledCompletingSessionIDs.insert(sessionID)
            discardedCompletingSessionIDs.insert(sessionID)
        } else {
            withheldSessionIDs.remove(sessionID)
        }
        commitAuthorizations.removeValue(forKey: sessionID)
        if let captureStopGate {
            await captureStopGate.cancel()
        } else if !endingSessionIDs.contains(sessionID),
                  !completingSessionIDs.contains(sessionID) {
            await captureService.cancelCapture(sessionID: sessionID)
        }
    }

    private func checkCompletionOwnership(sessionID: SessionID) throws {
        #if DEBUG
        completionCheckpointObserver?(sessionID)
        #endif
        try Task.checkCancellation()
        guard completingSessionIDs.contains(sessionID),
              !cancelledCompletingSessionIDs.contains(sessionID)
        else {
            throw CancellationError()
        }
    }

    public func setHandsFreeEnabled(_ enabled: Bool) {
        isHandsFreeEnabled = enabled
    }

    public func unloadTranscriptionRuntime() async {
        guard !isShutDown else { return }
        runtimeLifecycleGeneration &+= 1
        await beginRuntimeTransition()
        guard !isShutDown else {
            endRuntimeTransition()
            return
        }
        await cancelAllSessions()
        await transcriptionEngine.unloadRetainedResources()
        endRuntimeTransition()
    }

    public func shutdown() async {
        if isShutDown {
            guard !isShutdownComplete else { return }
            await withCheckedContinuation { continuation in
                shutdownWaiters.append(continuation)
            }
            return
        }
        isShutDown = true
        runtimeLifecycleGeneration &+= 1
        await beginRuntimeTransition()
        await cancelAllSessions()
        for failed in failedSessions.values {
            try? FileManager.default.removeItem(at: failed.audioURL)
        }
        failedSessions.removeAll()
        await transcriptionEngine.shutdown()
        #if os(macOS)
        await insertionService.finishPendingClipboardRestore()
        #endif
        endRuntimeTransition()
        isShutdownComplete = true
        let waiters = shutdownWaiters
        shutdownWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func cancelAllSessions() async {
        for authorization in commitAuthorizations.values {
            authorization.invalidate()
        }
        commitAuthorizations.removeAll()
        withheldSessionIDs.formIntersection(completingSessionIDs)
        let active = Array(activeSessions)
        activeSessions.removeAll()
        let captured = Array(capturedSessions)
        // Clear every actor-owned session registry before the first await.
        // Otherwise unload/shutdown cancellation can suspend in a helper call
        // and let a reentrant completion claim the same captured session.
        capturedSessions.removeAll()
        #if os(macOS)
        pendingEditorCaptures.removeAll()
        #endif
        cancelledEndingSessionIDs.formUnion(endingSessionIDs)
        cancelledCompletingSessionIDs.formUnion(completingSessionIDs)
        let endingTasks = endingSetupTasks.values.flatMap { $0 }
        endingSetupTasks.removeAll()
        for task in endingTasks { task.cancel() }
        for (_, session) in captured {
            for task in session.active.setupTasks { task.cancel() }
        }
        for (_, session) in active {
            for task in session.setupTasks { task.cancel() }
        }

        for (sessionID, captured) in captured {
            captured.active.livePipeline?.pumpTask?.cancel()
            captured.active.livePipeline?.hypothesisTask?.cancel()
            if let live = captured.active.livePipeline,
               let engine = transcriptionEngine as? any LiveTranscriptionEngine {
                _ = await live.streamer.cancel(sessionID: sessionID)
                await engine.cancelLiveTranscription(session: live.identity)
            }
            await captured.active.captureStopGate.cancel()
        }

        for (sessionID, session) in active {
            session.livePipeline?.pumpTask?.cancel()
            session.livePipeline?.hypothesisTask?.cancel()
            if let live = session.livePipeline,
               let engine = transcriptionEngine as? any LiveTranscriptionEngine {
                await live.streamer.cancel(sessionID: sessionID)
                await engine.cancelLiveTranscription(session: live.identity)
            }
        }
        for (_, session) in active {
            await session.captureStopGate.cancel()
        }
    }

    private func beginRuntimeTransition() async {
        if !isRuntimeTransitioning {
            isRuntimeTransitioning = true
            return
        }

        await withCheckedContinuation { continuation in
            runtimeTransitionWaiters.append(continuation)
        }
    }

    private func endRuntimeTransition() {
        if runtimeTransitionWaiters.isEmpty {
            isRuntimeTransitioning = false
            return
        }

        let next = runtimeTransitionWaiters.removeFirst()
        next.resume()
    }

    private func prepareCleanTranscript(
        raw: RawTranscript,
        profile: StyleProfile,
        lexicon: PersonalLexicon,
        appContext: AppContext
    ) async throws -> CleanupExecutionResult {
        if profile.commandPolicy == .passthrough,
           appContext.isIDE,
           raw.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
            return CleanupExecutionResult(
                transcript: CleanTranscript(text: raw.text),
                outcome: CleanupOutcome(source: .localOnly)
            )
        }

        do {
            let cleaned = try await cleanupEngine.cleanup(raw: raw, profile: profile, lexicon: lexicon)
            return CleanupExecutionResult(
                transcript: cleaned,
                outcome: CleanupOutcome(source: .localSuccess)
            )
        } catch {
            var fallback = try await fallbackCleanupEngine.cleanup(raw: raw, profile: profile, lexicon: lexicon)
            let warning = "Primary cleanup unavailable, used local fallback."
            fallback.uncertaintyFlags.append(warning)
            return CleanupExecutionResult(
                transcript: fallback,
                outcome: CleanupOutcome(source: .localFallback, warning: warning)
            )
        }
    }

    private func sanitizePromptContamination(
        _ transcript: RawTranscript,
        request: TranscriptionRequest
    ) -> String? {
        let trimmed = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        guard containsPromptMetadataLabel(trimmed) else { return nil }

        let promptFragments = WhisperRuntimeConfiguration.promptFragments(for: request)
        guard promptFragments.isEmpty == false else { return nil }

        let normalizedTranscript = normalizePromptComparable(trimmed)
        guard normalizedTranscript.isEmpty == false else { return nil }

        let normalizedPrompt = normalizePromptComparable(promptFragments.joined(separator: " "))
        let normalizedFragments = promptFragments.map(normalizePromptComparable).filter { !$0.isEmpty }

        if normalizedTranscript == normalizedPrompt || normalizedFragments.contains(normalizedTranscript) {
            return ""
        }

        let transcriptTokens = Set(normalizedTranscript.split(separator: " ").map(String.init))
        let promptTokens = Set(normalizedPrompt.split(separator: " ").map(String.init))
        if transcriptTokens.isEmpty == false && transcriptTokens.isSubset(of: promptTokens) {
            return ""
        }

        guard metadataLabelCount(in: trimmed) >= 2 else {
            return nil
        }

        let strippedLabels = stripPromptMetadataLabels(from: trimmed)
        let normalizedStripped = normalizePromptComparable(strippedLabels)
        guard normalizedStripped.isEmpty == false else { return "" }

        let strippedTokens = Set(normalizedStripped.split(separator: " ").map(String.init))
        if strippedTokens.isEmpty == false && strippedTokens.isSubset(of: promptTokens) {
            return ""
        }

        return strippedLabels == trimmed ? nil : strippedLabels
    }

    private func containsPromptMetadataLabel(_ text: String) -> Bool {
        text.range(
            of: #"(^|[.!?]\s*)(language|app|terms)\s*:"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private func normalizePromptComparable(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .split(separator: " ")
            .joined(separator: " ")
    }

    private func metadataLabelCount(in text: String) -> Int {
        let pattern = try? NSRegularExpression(
            pattern: #"(^|[.!?]\s*)(language|app|terms)\s*:"#,
            options: [.caseInsensitive]
        )
        let fullRange = NSRange(text.startIndex..., in: text)
        return pattern?.numberOfMatches(in: text, options: [], range: fullRange) ?? 0
    }

    private func stripPromptMetadataLabels(from text: String) -> String {
        text
            .replacingOccurrences(
                of: #"(^|[.!?]\s*)(language|app|terms)\s*:\s*"#,
                with: "$1",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+([,.!?])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A finished recording Steno couldn't turn into text, with what it needs to try again. Its file
/// belongs to whoever holds this, and is deleted by `discard`.
public struct KeptRecording: Sendable, Identifiable {
    public let id: SessionID
    fileprivate let captured: SessionCoordinator.CapturedSession

    fileprivate init(id: SessionID, captured: SessionCoordinator.CapturedSession) {
        self.id = id
        self.captured = captured
    }

    public var startedAt: Date { captured.active.startedAt }
    public var durationMS: Int { captured.captureDurationMS }
    /// The app the recording was meant for.
    public var appContext: AppContext { captured.active.appContext }
    /// It failed while its text was being inserted, so another try must not insert it.
    public var mayHaveInserted: Bool { captured.mayHaveInserted }
    public var isAvailable: Bool { FileManager.default.fileExists(atPath: captured.audioURL.path) }

    public func discard() {
        try? FileManager.default.removeItem(at: captured.audioURL)
    }

    /// The same recording with its file moved into `directory`, readable only by its owner.
    public func moved(into directory: URL) throws -> KeptRecording {
        let destination = directory.appendingPathComponent(captured.audioURL.lastPathComponent)
        guard destination.standardizedFileURL != captured.audioURL.standardizedFileURL else { return self }
        try FileManager.default.moveItem(at: captured.audioURL, to: destination)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        var moved = captured
        moved.audioURL = destination
        return KeptRecording(id: id, captured: moved)
    }
}
