import AppKit
import Foundation
import Testing
@testable import Steno
@testable import StenoKit

/// How a dictation is started, or its recording brought back.
enum Way: CaseIterable {
    case hold, handsFree, window, undo, tryAgainOnOverlay, tryAgainInWindow
}

/// What comes in between while the dictation is at a `PausePoint`.
enum OutsideEvent: CaseIterable {
    case nothing
    // The person.
    case stop, stopTwice, cancel, escape, pressAgain, optionTap, turnsOutToBeAShortcut, releaseIsMissed
    case personCopies, switchesApp, listenerPauses, listenerPlays
    // The Mac.
    case quit, sleep, lowMemory, recorderStopsTwice
    // The step itself.
    case neverAnswers, fails
}

/// One row of the table.
struct Interleaving: Sendable, CustomStringConvertible {
    var point: PausePoint?
    var event: OutsideEvent
    var way: Way
    var pausesMedia: Bool
    var showsLiveWords: Bool
    var pastesOnly: Bool
    var usesNearbyText: Bool

    /// What today's app still gets wrong in this row, and what the rules then say.
    var knownIssue: (reason: Comment, says: [String], isSure: Bool)? {
        switch (point, event) {
        case (.microphoneStops, .cancel) where way != .undo, (.microphoneStops, .neverAnswers) where way != .undo:
            ("The canceled task still shows “Transcribing”, and nothing hides it.",
             ["the overlay still shows transcribing", "the status says “Finishing recording...”"], true)
        case (.microphoneStops, .fails) where way == .undo:
            ("Undo was pressed, the recording couldn’t be closed, and the overlay goes away without a word.", ["nothing told the person that it failed"], true)
        case (.undoIsOffered, .pressAgain) where showsLiveWords:
            ("Live words begin when Option goes down, before those of the discarded recording are closed.", ["got no live words"],
             // Two tasks race for the speech engine, and now and then the right one wins.
             false)
        case (.tryAgainIsOffered, .optionTap) where way == .tryAgainOnOverlay:
            ("A shortcut with Option hides the overlay, and Try Again with it.", ["the overlay didn’t offer Try Again"], true)
        default: nil
        }
    }

    var description: String {
        let settings = [
            pausesMedia ? "media" : nil, showsLiveWords ? "live words" : nil,
            pastesOnly ? "paste only" : nil, usesNearbyText ? "nearby text" : nil
        ].compactMap(\.self).joined(separator: ", ")
        return "\(event) at \(point.map { "\($0)" } ?? "no moment"), \(way) [\(settings)]"
    }

    /// Whether this can happen at all. Everything that can't has its reason here.
    static func canHappen(_ event: OutsideEvent, at point: PausePoint, _ way: Way) -> Bool {
        let isStarting = [.startIsAsked, .pressIsConfirmed, .microphoneStarts, .startingIsShown].contains(point)
        let isRecording = isStarting || [.speechEngineOpens, .mediaPauses, .playerAnswers, .recording, .livePreview].contains(point)
        let copiesOnly = way == .tryAgainInWindow
        switch point {
        case .pressIsConfirmed where way != .hold: return false
        case .undoIsOffered where way != .undo: return false
        case .tryAgainIsOffered where way != .tryAgainOnOverlay && way != .tryAgainInWindow: return false
        // Copying the words reads nothing from the clipboard and puts nothing back.
        case .clipboardRead, .clipboardRestore: if copiesOnly { return false }
        default: break
        }
        switch event {
        // Letting go that early makes it no dictation at all, as a shortcut does.
        case .stop, .stopTwice: return point != .pressIsConfirmed && !(point == .startIsAsked && way == .hold)
        case .turnsOutToBeAShortcut: return way == .hold && isRecording
        case .releaseIsMissed: return way == .hold && point == .recording
        // Option is already down.
        case .optionTap: return !(way == .hold && isRecording)
        case .recorderStopsTwice: return !isStarting
        // Before a paste, the last look at the clipboard and the write that follows are one step.
        case .personCopies: return point != .clipboardWrite || copiesOnly
        case .neverAnswers: return point.gate != nil && point != .clipboardWrite
        case .fails: return point.gate != nil && ![.clipboardRead, .clipboardRestore, .mediaResumes, .playerAnswers].contains(point)
        default: return true
        }
    }

    /// Every event at every moment, each with one way to start and one set of settings. The ways
    /// and settings take turns, so all of them meet many moments and the table stays small.
    static let all: [Interleaving] = {
        var rows: [Interleaving] = []
        for (row, point) in PausePoint.allCases.enumerated() {
            for (column, event) in OutsideEvent.allCases.enumerated() {
                let ways = Way.allCases.filter { canHappen(event, at: point, $0) }
                guard !ways.isEmpty else { continue }
                let turn = row * 7 + column
                let needsPasting = [.clipboardRead, .clipboardWrite, .clipboardRestore].contains(point)
                let needsLiveWords = point == .speechEngineOpens || point == .livePreview
                let needsMedia = Set.pausing.contains(point) || point == .mediaResumes
                rows.append(Interleaving(
                    point: point, event: event, way: ways[turn % ways.count],
                    pausesMedia: needsMedia || !turn.isMultiple(of: 3),
                    showsLiveWords: needsLiveWords || turn.isMultiple(of: 4),
                    pastesOnly: needsPasting || turn.isMultiple(of: 5),
                    usesNearbyText: turn % 7 == 3))
            }
        }
        return rows
    }()

    /// What today's app gets wrong, in each way it can, so that nothing hides behind whose turn it is.
    static let allWithKnownIssues: [Interleaving] = all.flatMap { row in
        Way.allCases.filter { way in row.point.map { canHappen(row.event, at: $0, way) } ?? true }.flatMap { way in
            [false, true].map { showsLiveWords in
                var row = row
                row.way = way
                row.showsLiveWords = showsLiveWords
                return row
            }
        }
    }.filter { $0.knownIssue != nil }
}

/// Somebody dictating on a made-up Mac, with one thing coming in between.
@MainActor
final class DictatingPerson {
    let row: Interleaving
    let gate = StepGate()
    let directory: URL
    let microphone: GatedMicrophone
    let speech: GatedSpeech
    let pasteboard: GatedPasteboard
    let history: HistoryStore
    let usage: GatedUsage
    let media: GatedMedia
    let keys = HandPlayedKeys()
    let posted = FakeKeyPoster()
    let activator = FakeApplicationActivator()
    let field = FakeAccessibilityClient()
    let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
    let workspace = NotificationCenter()
    let preferencesStore: AppPreferencesStore
    let coordinator: SessionCoordinator
    let controller: DictationController
    let firstWord = GatedMicrophone.words[0]
    /// Set when this dictation is private. See `DictationPrivateWordsTests`.
    let secret: Secret?
    private let pasted: Pasted
    var problems: [String] = []

    /// Words that went where nobody wanted them.
    let misplaced: Pasted

    /// What the paste shortcut took from the clipboard.
    final class Pasted: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = []
        func add(_ text: String) { lock.withLock { texts.append(text) } }
        var all: String { lock.withLock { texts.joined(separator: " ") } }
    }

    init(_ row: Interleaving, secret: Secret? = nil) throws {
        self.row = row
        self.secret = secret
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("StenoInterleaving-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        microphone = GatedMicrophone(gate: gate, directory: directory)
        speech = GatedSpeech(gate: gate, microphone: microphone, failsFirst: row.way == .tryAgainOnOverlay || row.way == .tryAgainInWindow)
        pasteboard = GatedPasteboard(gate: gate, holdsAPassword: secret == .passwordOnTheClipboard)
        history = HistoryStore(storageURL: directory.appendingPathComponent("history.json"))
        let usageStore = UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json"))
        usage = GatedUsage(gate: gate, real: usageStore)
        media = GatedMedia(gate: gate, microphone: microphone)
        preferencesStore = AppPreferencesStore(storageURL: directory.appendingPathComponent("preferences.json"))
        let pasted = Pasted()
        self.pasted = pasted
        let misplaced = Pasted()
        self.misplaced = misplaced
        posted.afterPost = { [posted, pasteboard, activator, field] in
            if posted.events.last?.command == true { pasted.add(pasteboard.board.plainText ?? "") }
            if activator.frontmostBundleIdentifier() != productionPathBundleID { misplaced.add("into another app") }
            do {
                _ = try field.captureFocusedTarget(expectedBundleIdentifier: productionPathBundleID)
            } catch EditorTargetUnavailableReason.secureOrProtectedElement {
                misplaced.add("into a password field")
            } catch {}
        }
        // Late enough to still be waiting when Steno quits, unless this row is about putting it back.
        let restoreDelay: Duration = row.point == .clipboardRestore ? .milliseconds(10) : .milliseconds(300)
        let field = field
        coordinator = SessionCoordinator(
            captureService: microphone,
            transcriptionEngine: speech,
            cleanupEngine: GatedCleanup(gate: gate),
            insertionService: GatedInsertion(gate: gate, real: InsertionService(
                transports: MacInsertionTransportFactory.makeTransports(
                    orderedMethods: row.pastesOnly ? [.clipboardPaste] : defaultInsertionOrder,
                    clipboard: pasteboard,
                    system: makeFakeInsertionSystem(keys: posted, activator: activator, accessibility: field),
                    clipboardRestoreDelay: restoreDelay)),
                willInsert: { if secret == .refusedAtPasswordField { field.focus("field-A", secure: true) } }),
            historyStore: GatedHistory(gate: gate, real: history),
            lexiconService: PersonalLexiconService(entries: []),
            styleProfileService: StyleProfileService(),
            usageRecorder: usage,
            editorTargetCapture: { EditorTargetHandle.capture(target: $0, client: field) })
        presenter.hostedEvidencePrepareOffscreen()
        // Undo and Try Again stay up until the person presses them, also on a busy Mac.
        presenter.clock = { 0 }
        media.pressHasEnded = { [keys] in keys.optionStartedIt && !keys.optionIsDown }
        let activator = activator
        controller = DictationController(
            hotkey: keys,
            clipboardService: pasteboard,
            overlay: presenter,
            mediaInterruption: media,
            preferencesStore: preferencesStore,
            coordinator: coordinator,
            runtimeRebuildOverride: { nil },
            overlayDismissDelay: untilCanceled,
            historyStore: history,
            usageAnalyticsStore: usageStore,
            legacyHistoryURL: directory.appendingPathComponent("legacy.json"),
            systemIntegrationsEnabled: false,
            appContextProvider: {
                activator.frontmostBundleIdentifier() == productionPathBundleID
                    ? productionPathContext : AppContext(bundleIdentifier: "com.example.other", appName: "Other")
            },
            targetDisplayPointProvider: { CGPoint(x: 400, y: 300) },
            workspaceNotificationCenter: workspace,
            isOptionHeld: { [keys] in keys.optionIsDown },
            keptRecordingsDirectory: directory.appendingPathComponent("KeptRecordings", isDirectory: true))
        controller.undoDiscardWait = { _ in await untilCanceled() }
        controller.microphonePermissionStatus = .granted
        // Any file will do. Without one, a failure is shown as a missing model.
        controller.preferences.dictation.modelPath = directory.path
        controller.preferences.media = .init(pauseDuringHandsFree: row.pausesMedia, pauseDuringPressToTalk: row.pausesMedia)
        controller.preferences.dictation.showLiveTranscriptWhileRecording = row.showsLiveWords
        controller.preferences.dictation.useNearbyTextForContinuation = row.usesNearbyText
        gate.arm(row.point?.gate)
        if secret == .beganInPasswordField { self.field.focus("field-A", secure: true) }
    }

    // MARK: What the person does

    var point: PausePoint?
    private var eventWasSent = false
    private var pressWasConfirmed = false
    private var releasesOption = true
    /// The person threw this dictation away, quit, or turned out to be typing a shortcut.
    var calledOff = false
    var quitting: Task<Void, Never>?
    private var hasQuit = false
    private var pausedForGood: [String] = []
    private var savedForGood: Data?
    private var discardedForUndo = false
    private var triedAgain = false
    private var stepsWithoutTryAgain = 0
    private var refusedPresses = 0
    private var undoWasOfferedToTheNext = false
    private var quietSteps = 0
    private var stepsSinceEvent = 0
    private var steps = 0
    private var saidWhatIsLost = false
    /// What was already true when the event came.
    private var inTheAppBefore = 0
    private var deliveredBefore = 0
    private var wasIdleBefore = false
    /// The person pressed Undo while it was offered.
    private var pressedUndo = false
    /// It was still offered after the event.
    private var undoOutlivedTheEvent = false
    private var leavesStoppingToSteno = false
    /// The Mac's own media, where only the pauses that Steno made are Steno's to end.
    private var musicWasLeftToSteno = true

    private var state: RecordingLifecycleState { controller.recordingLifecycleState }
    private var isBusyStarting: Bool {
        controller.lifecycleDiagnostics.hasActiveStartTask || controller.lifecycleDiagnostics.isCleanupInProgress
    }

    private func pressOption() {
        keys.optionIsDown = true
        if state == .idle { keys.optionStartedIt = true }
        pressWasConfirmed = false
        keys.onPressToTalkStart?()
    }

    func start(_ way: Way) {
        keys.optionStartedIt = false
        switch way {
        case .hold: pressOption()
        case .window: controller.startDictationFromWindow()
        case .handsFree, .undo, .tryAgainOnOverlay, .tryAgainInWindow: keys.onToggleHandsFree?()
        }
    }

    private func stop() {
        if keys.optionIsDown {
            keys.optionIsDown = false
            keys.onPressToTalkStop?()
        } else if state == .recordingHandsFree, row.way != .window {
            keys.onToggleHandsFree?()
        } else {
            controller.stopRecording()
        }
    }

    private func callOff() {
        if state != .idle { calledOff = true }
        controller.cancelActiveRecording()
    }

    func quit() {
        controller.preferences.recording.inputDeviceID = "chosen just before quitting"
        controller.savePreferences()
        controller.teardown()
        quitting = Task {
            await controller.teardownAndWait()
            // The process ends here, so whatever is still paused stays that way.
            pausedForGood = media.mac.pausedIfStenoIsGone
            savedForGood = try? Data(contentsOf: directory.appendingPathComponent("preferences.json"))
            hasQuit = true
        }
    }

    private func send(_ event: OutsideEvent) async {
        inTheAppBefore = inTheApp(firstWord)
        deliveredBefore = delivered(firstWord)
        wasIdleBefore = state == .idle
        switch event {
        case .nothing, .fails: break
        case .stop: stop()
        case .stopTwice:
            stop()
            if row.way == .hold { keys.onPressToTalkStop?() } else { controller.stopRecording() }
        case .cancel: callOff()
        case .escape:
            // Otherwise the key goes to the app in front.
            guard keys.discardsHandsFreeWithEscape else { break }
            calledOff = true
            keys.onHandsFreeEscape?()
        case .pressAgain:
            if state == .transcribing { refusedPresses += 1 }
            if keys.optionIsDown { keys.onToggleHandsFree?() } else { pressOption() }
        case .optionTap:
            keys.onPressToTalkStart?()
            keys.onPressToTalkDiscarded?()
        case .turnsOutToBeAShortcut:
            calledOff = true
            keys.optionIsDown = false
            keys.onPressToTalkDiscarded?()
        case .releaseIsMissed:
            keys.optionIsDown = false
            releasesOption = false
        case .personCopies: pasteboard.personCopies("copied in between")
        case .switchesApp:
            activator.switchToOtherApp("com.example.other", targetRefusesActivation: true)
            field.focusOtherApp("com.example.other")
        case .listenerPauses: media.mac.listenerPauses("Music")
        case .listenerPlays: media.mac.listenerPlays(media.mac.isPlaying("Music") ? "Radio" : "Music")
        case .quit:
            calledOff = true
            // Quitting right after Stop, before anything of that Stop has run.
            if point == .recording || point == .playerAnswers { stop() }
            quit()
        case .sleep: workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        case .lowMemory: Task { await controller.unloadRuntimeForMemoryPressureTesting() }
        case .recorderStopsTwice:
            guard let session = await microphone.recorded.last else { break }
            leavesStoppingToSteno = controller.isRecording
            controller.recorderStoppedEarly(sessionID: session)
            controller.recorderStoppedEarly(sessionID: session)
        case .neverAnswers:
            switch point {
            // The person lets go of the key, and the recorder gives up waiting for the microphone.
            // Without a speech engine they stop as usual, and give up only when no words come.
            case .microphoneStarts, .startingIsShown, .speechEngineOpens: stop()
            // These hold nothing up, so the words have to come without them.
            case let point? where Set.holdingNothingUp.contains(point): break
            default: callOff()
            }
        }
    }

    func returnToTheApp() {
        activator.switchToOtherApp(productionPathBundleID, targetRefusesActivation: false)
        field.focusOtherApp(productionPathBundleID)
    }

    /// Whether the dictation is at this row's moment.
    private func isAtPoint() async -> Bool {
        guard let point else { return false }
        if let step = point.gate {
            return gate.holds(step) && (point != .startingIsShown || controller.status == "Starting microphone…")
        }
        switch point {
        case .startIsAsked: return true
        case .pressIsConfirmed: return await microphone.openCount == 1 && !pressWasConfirmed
        case .recording: return controller.isRecording && mediaHasSettled
        // By the time someone reacts, the microphone is closed and the recording is ready.
        case .undoIsOffered: return controller.canUndoDiscard && !isBusyStarting
        default: return state == .idle && !controller.keptRecordings.isEmpty
        }
    }

    private var mediaHasSettled: Bool {
        !row.pausesMedia || media.asked > 0 && media.answered == media.asked && !isBusyStarting
    }

    /// Whether the step that is held now gets its answer.
    private func answersNow() -> Bool {
        // The event reaches the app first. An answer that came before it is the row "nothing".
        guard stepsSinceEvent > 3 else { return false }
        switch (row.event, point) {
        case (.neverAnswers, let point?) where Set.holdingNothingUp.contains(point):
            return state == .idle && delivered(firstWord) + controller.keptRecordings.count > 0
        case (.neverAnswers, _) where row.event == .neverAnswers && point?.gate != .microphoneStarts:
            // Too late: the person has given up, and the controls are theirs again.
            return state == .idle
        case (.nothing, .speech), (.nothing, .cleanup), (.nothing, .insertion), (.nothing, .historySave), (.nothing, .usageSave):
            // The music plays again while the words are still on their way.
            return !row.pausesMedia || media.mac.isPlaying("Music")
        default:
            return true
        }
    }

    /// The next thing the person does or waits for. True when the row is over.
    private func step() async -> Bool {
        steps += 1
        guard steps < 4_000 else {
            problems.append("stuck: \(state), \(controller.lifecycleDiagnostics), status “\(controller.status)”, "
                + (eventWasSent || point == nil ? "gate \(gate.isQuiet ? "quiet" : "busy")" : "never got to this moment"))
            return true
        }
        if eventWasSent { stepsSinceEvent += 1 }
        let lost = controller.recordingsLostByQuitting, kept = controller.keptRecordings.count
        if state == .idle, !calledOff, lost != kept, !saidWhatIsLost {
            saidWhatIsLost = true
            problems.append("quitting would warn about \(lost) recordings, and \(kept) are kept")
        }
        if quitting != nil {
            // What holds nothing up can take its time, and Steno may be gone by then.
            if stepsSinceEvent > (point.map(Set.holdingNothingUp.contains) == true ? 200 : 3) { gate.open() }
            return hasQuit
        }
        if !eventWasSent, await isAtPoint() {
            await send(row.event)
            eventWasSent = true
            return false
        }
        if eventWasSent, let step = point?.gate, gate.holds(step), answersNow() {
            let error: (any Error)? = switch row.event {
            case .fails: StepFailed()
            case .neverAnswers where step == .microphoneStarts: MacAudioCaptureError.microphoneNotResponding
            default: nil
            }
            gate.open(failingWith: error)
            // Tired of waiting for the microphone, and too late to know that it just failed.
            if row.event == .fails, point == .startingIsShown { stop() }
            return false
        }
        // Undo can bring back a dictation that still gets no answer. The person gives up again.
        if row.event == .neverAnswers, state == .transcribing, let step = point?.gate, gate.holds(step),
           !Set.holdingNothingUp.contains(step), stepsSinceEvent.isMultiple(of: 200) {
            callOff()
        }
        if await act() {
            quietSteps = 0
            return false
        }
        let isQuiet = state == .idle && !controller.isRecording && !isBusyStarting && !keys.optionIsDown
            && gate.isQuiet && media.answered == media.asked
        quietSteps = isQuiet ? quietSteps + 1 : 0
        if quietSteps > 12, point != nil, !eventWasSent {
            problems.append("never got to this moment")
            return true
        }
        return quietSteps > 12
    }

    private func act() async -> Bool {
        // Nobody presses anything while the Mac goes to sleep.
        if row.event == .sleep, eventWasSent, stepsSinceEvent < 20 { return true }
        let waitsForPoint = point != nil && !eventWasSent
        if keys.optionIsDown, !pressWasConfirmed {
            if waitsForPoint, point == .pressIsConfirmed { return true }
            // Another key has to come before Option alone counts as a dictation.
            pressWasConfirmed = true
            keys.onPressToTalkConfirmed?()
            return true
        }
        if controller.isRecording {
            guard !leavesStoppingToSteno else { return true }
            guard releasesOption || state != .recordingPressToTalk else { return true }
            let happensWhileRecording = [.speechEngineOpens, .mediaPauses, .playerAnswers, .recording, .livePreview].contains(point)
            guard !(waitsForPoint && happensWhileRecording) else { return true }
            guard mediaHasSettled || eventWasSent && Set.pausing.contains(where: gate.holds) else { return true }
            if row.way == .undo, !discardedForUndo {
                discardedForUndo = true
                presenter.hostedEvidencePressCancel()
            } else {
                stop()
            }
            return true
        }
        if keys.optionIsDown, state != .recordingPressToTalk, !controller.lifecycleDiagnostics.isCleanupInProgress {
            // This press started nothing, or its recording is over.
            stop()
            return true
        }
        if row.way == .undo, controller.canUndoDiscard, !(waitsForPoint && point == .undoIsOffered) {
            calledOff = false
            pressedUndo = true
            undoOutlivedTheEvent = eventWasSent
            presenter.hostedEvidencePressAction()
            return true
        }
        if row.way == .tryAgainOnOverlay || row.way == .tryAgainInWindow, !triedAgain, !calledOff, state == .idle,
           let kept = controller.keptRecordings.first, !(waitsForPoint && point == .tryAgainIsOffered) {
            let isOnOverlay = presenter.hostedEvidenceIsVisible() && presenter.hostedEvidenceActionTitle() != nil
            if row.way == .tryAgainOnOverlay, !isOnOverlay, stepsWithoutTryAgain < 40 {
                stepsWithoutTryAgain += 1
                return true
            }
            triedAgain = true
            if row.way == .tryAgainOnOverlay, isOnOverlay {
                presenter.hostedEvidencePressAction()
            } else {
                controller.retryRecording(kept.id, from: .window)
            }
            return true
        }
        return false
    }

    // MARK: What really happened

    func times(_ word: String, in text: String) -> Int {
        text.lowercased().components(separatedBy: word).count - 1
    }
    func inTheApp(_ word: String) -> Int {
        times(word, in: posted.typedText.joined()) + times(word, in: field.writes.joined(separator: " ")) + times(word, in: pasted.all)
    }
    /// Words that borrowed the clipboard for a paste that was then stopped stay on it, as a copy.
    private func stoppedPastes(_ word: String) -> Int {
        max(0, times(word, in: pasteboard.board.transientWrites.joined(separator: " ")) - times(word, in: pasted.all))
    }
    private func copied(_ word: String) -> Int {
        times(word, in: (pasteboard.board.plainWrites + pasteboard.board.concealedWrites).joined(separator: " ")) + stoppedPastes(word)
    }
    func delivered(_ word: String) -> Int { inTheApp(word) + copied(word) }
    func saved(_ word: String) async -> Int {
        await history.recent(limit: 100).count { times(word, in: $0.rawText) > 0 }
    }

    func require(_ holds: Bool, _ problem: @autoclosure () -> String) {
        if !holds { problems.append(problem()) }
    }

    // MARK: The rules

    /// The words of the first recording, by what happened to it and never by what the app thinks.
    private func checkFirstWords() async {
        let landed = delivered(firstWord), inHistory = await saved(firstWord), kept = controller.keptRecordings.count
        let after = "delivered \(landed)×, in History \(inHistory)×, kept \(kept)×"
        let isStarting = [.startIsAsked, .pressIsConfirmed, .microphoneStarts, .startingIsShown].contains(point)
        require(landed <= 1 && inHistory <= 1, "the words came more than once: \(after)")

        // Nothing holds the words back while music resumes. They, or the failure to get them, may already be
        // on their way, and Undo can bring them back after the event.
        let mayStillLand = point == .mediaResumes ? 1 : 0
        if calledOff {
            require(landed <= deliveredBefore + mayStillLand, "the words came although the person had called them off: \(after)")
            if landed == 0 { require(inHistory == 0 && kept <= mayStillLand, "words the person threw away were kept: \(after)") }
        } else if row.event == .sleep, !wasIdleBefore {
            require(inTheApp(firstWord) <= inTheAppBefore + mayStillLand, "the words were typed after the Mac slept: \(after)")
            // What was thrown away before the music resumed goes with the offer to undo, which sleep ends.
            let wasThrownAway = point == .mediaResumes && row.way == .undo && !pressedUndo
            if !isStarting { require(landed + inHistory + kept > 0 || wasThrownAway, "sleep lost the words: \(after)") }
        } else if row.event == .sleep, landed == 0 {
            // Sleep ends the offer to undo, and what was thrown away goes with it. An offer that is
            // still there afterwards has to be kept.
            require(inHistory + kept > 0 || row.way == .undo && !undoOutlivedTheEvent, "sleep lost the words: \(after)")
        } else if isStarting, point != .startIsAsked || row.event == .neverAnswers, [.stop, .stopTwice, .neverAnswers, .fails].contains(row.event) {
            // The microphone may not have heard anything yet.
            if landed == 0 { requireAFailureIsShown() }
        } else if row.event == .fails, point == .microphoneStops {
            require(landed == 0 && inHistory == 0, "a recording that failed came anyway: \(after)")
            // Whoever threw it away and didn't ask for it back doesn't need to hear of it.
            if row.way != .undo || pressedUndo { requireAFailureIsShown() }
        } else if row.event == .fails, point == .speech {
            require(landed == 0 && inHistory == 0 && kept == 1, "a failed transcription wasn’t kept once: \(after)")
            requireAFailureIsShown()
        } else if row.event == .pressAgain, point == .undoIsOffered {
            require(landed + inHistory + kept == 0, "a new dictation didn’t end the offer to undo: \(after)")
        } else if row.event == .personCopies, point == .clipboardRead {
            // What the person just copied wins over the words, which are still in History.
            require(landed == 0 && inHistory == 1, "the words went over the person’s newer copy: \(after)")
        } else if row.event == .fails, point == .insertion || point == .clipboardWrite {
            require(landed == 0 && inHistory == 1, "words that got in nowhere aren’t in History: \(after)")
            requireAFailureIsShown()
        } else {
            require(landed == 1, "the words were lost or came twice: \(after)")
        }
        if row.way == .tryAgainOnOverlay, stepsWithoutTryAgain > 0, row.event != .pressAgain {
            let shown = presenter.hostedEvidenceRequestedStates()
            require(stepsWithoutTryAgain < 40, "the overlay didn’t offer Try Again: \(shown.suffix(3)), \(controller.status)")
        }
        if landed == 1 {
            let expected = row.event == .fails && point == .historySave ? 0 : 1
            require(inHistory == expected, "History doesn’t match what was delivered: \(after)")
            require(kept == 0, "a delivered recording was kept as well")
        }
        if row.event != .fails || point != .historySave && point != .usageSave {
            let entries = await Set(history.recent(limit: 100).map(\.id)), counted = await usage.events.map(\.id)
            require(counted.count == entries.count && Set(counted) == entries, "Insights counted \(counted.count) dictations, History has \(entries.count)")
        }
    }

    private func checkOtherWords() async {
        for (index, _) in await microphone.recorded.enumerated().dropFirst() {
            let word = GatedMicrophone.words[index], inHistory = await saved(word)
            switch row.event {
            case .pressAgain where !calledOff:
                require(delivered(word) == 1 && inHistory == 1, "the second dictation came \(delivered(word))×")
            default:
                require(delivered(word) == 0 && inHistory == 0, "a press that was no dictation left words")
            }
        }
    }

    private func requireAFailureIsShown() {
        let isShown = presenter.hostedEvidenceRequestedStates().contains {
            switch $0 {
            case .failure, .result(.failed, _), .result(.transcriptionFailed, _), .result(.speechModelMissing, _): true
            default: false
            }
        }
        require(isShown, "nothing told the person that it failed")
    }

    /// Everything the person was told has to be true.
    private func checkWhatWasSaid() async {
        let words = await microphone.recorded.indices.map { GatedMicrophone.words[$0] }
        let inApp = words.map(inTheApp).reduce(0, +), copies = words.map(copied).reduce(0, +)
        var entries = 0
        for word in words { entries += await saved(word) }
        let shown = presenter.hostedEvidenceRequestedStates()
        for state in shown {
            switch state {
            case .inserted, .result(.inserted, _): require(inApp > 0, "“inserted” was shown, and nothing was")
            case .copiedOnly, .result(.copied, _): require(copies > 0, "“copied” was shown, and nothing was")
            case .result(.failed(savedInHistory: true), _): require(entries > 0, "“saved in History” was shown, and it wasn’t")
            case .result(.transcriptionFailed(recordingKept: true), _):
                require(!controller.keptRecordings.isEmpty || triedAgain, "“recording kept” was shown, and it wasn’t")
            case .listening: require(!words.isEmpty, "“listening” was shown without a microphone")
            case .failure(DictationController.microphoneWasNotOn):
                require(inApp + copies + entries == 0, "“nothing was recorded” was shown, and words came")
            default: break
            }
        }
        if presenter.hostedEvidenceIsVisible(), let last = shown.last {
            switch last {
            case .listening, .transcribing, .busy(.microphoneStarting):
                problems.append("the overlay still shows \(last) when nothing is happening")
            default: break
            }
        }
        if !calledOff, delivered(firstWord) == 1 {
            require(shown.contains { if case .result = $0 { true } else { $0 == .inserted || $0 == .copiedOnly } },
                    "no result was shown for words that came")
        }
        if delivered(firstWord) == 1, case .result(let result, _) = shown.last(where: { if case .result = $0 { true } else { false } }) {
            switch result {
            case .failed, .transcriptionFailed, .speechModelMissing: problems.append("\(result) was shown for words that came")
            default: break
            }
        }
        if refusedPresses > 0 {
            require(shown.contains(.busy(.stillFinishing)), "a press was refused without a word")
        }
        require(misplaced.all.isEmpty, "words went \(misplaced.all)")
        require(controller.lastError != SessionCoordinatorError.sessionNotFound.localizedDescription,
                "the person was told “\(controller.lastError)” instead of what failed")
        let status = controller.status
        for (phrase, isTrue) in [
            ("typed", inApp > 0), ("inserted.", inApp > 0), ("copied", copies > 0),
            ("History only", entries > 0 && inApp == inTheAppBefore),
            ("Recording kept", !controller.keptRecordings.isEmpty),
            ("Nothing was recorded", inApp + copies + entries == 0),
            ("Transcribing", false), ("Finishing", false), ("Starting", false), ("istening", false), ("Recording...", false)
        ] where status.contains(phrase) {
            require(isTrue, "the status says “\(status)”")
        }
    }

    private func checkMedia() async {
        let mac = media.mac
        // Its clock is simulated, so this doesn't take long.
        for _ in 0..<200 where !hasQuit && !mac.leftPaused.isEmpty { await mac.wait(0.1) }
        let paused = hasQuit ? pausedForGood : mac.leftPaused
        require(paused.isEmpty, "\(paused) stayed paused by Steno")
        problems += mac.violations + media.violations
        if !row.pausesMedia { require(mac.commandCount == 0, "media was sent \(mac.commandCount) commands with media pausing off") }
        if row.event == .turnsOutToBeAShortcut, point == .pressIsConfirmed || point == .microphoneStarts || point == .startingIsShown {
            require(mac.commandCount == 0, "a keyboard shortcut paused media")
        }
    }

    /// Once Steno has quit, nothing of the dictation is left and nothing more happens.
    func checkAfterQuitting(delivered before: [Int]) async {
        let words = GatedMicrophone.words
        require(words.map(delivered) == before, "words were delivered while Steno quit")
        let openMicrophones = await microphone.openCount, live = await speech.liveSession
        require(openMicrophones == 0, "the microphone was still open after Steno quit")
        require(live == nil, "live words were still open after Steno quit")
        problems += await microphone.violations + speech.violations
        let refused = await speech.refusedLiveWords
        require(refused == 0 || undoWasOfferedToTheNext, "\(refused) recordings got no live words, because the ones before were still open")
        require(gate.isQuiet, "a step was still running after Steno quit")
        require(pasteboard.board.plainText == pasteboard.expected,
                "the clipboard has “\(pasteboard.board.plainText ?? "nothing")” instead of “\(pasteboard.expected)”")
        let recordings = recordedAudio(in: directory).map(\.lastPathComponent)
        require(recordings.isEmpty, "\(recordings.count) recordings were left on disk")
        require(savedForGood.map { String(decoding: $0, as: UTF8.self) }?.contains("chosen just before quitting") == true,
                "a setting saved just before quitting was lost")
    }

    func untilOver() async {
        steps = 0
        quietSteps = 0
        _ = await eventuallyOnMain { await self.step() }
    }

    /// Dictates once with this row's event, once more without it, and quits.
    func run() async -> [String] {
        defer { try? FileManager.default.removeItem(at: directory) }
        point = row.point
        start(row.way)
        await untilOver()
        gate.open()

        if quitting == nil, problems.isEmpty {
            await checkFirstWords()
            await checkOtherWords()
            await checkWhatWasSaid()
            await checkMedia()
            await dictateOnceMore()
        }
        let before = GatedMicrophone.words.map(delivered)
        if quitting == nil {
            quit()
            await untilOver()
        } else {
            await checkFirstWords()
            await checkMedia()
        }
        await checkAfterQuitting(delivered: before)
        return problems
    }

    /// Whatever happened, the next dictation works.
    private func dictateOnceMore() async {
        point = nil
        eventWasSent = false
        releasesOption = true
        leavesStoppingToSteno = false
        if stoppedPastes(firstWord) > 0 { pasteboard.borrowedWordsStay(); pasteboard.personCopies("copied in between") }
        returnToTheApp()
        await speech.worksAgain()
        let word = await GatedMicrophone.words[microphone.recorded.count]
        discardedForUndo = true
        triedAgain = true
        // Today's app opens the live words of an Option press before it closes those it offered to
        // undo. `knownIssues` keeps an eye on that.
        undoWasOfferedToTheNext = controller.canUndoDiscard
        start(row.way == .hold ? .handsFree : .hold)
        await untilOver()
        let inHistory = await saved(word)
        require(delivered(word) == 1 && inHistory == 1,
                "the next dictation came \(delivered(word))×, status “\(controller.status)”")
        await checkMedia()
    }
}

@MainActor
@Suite("Dictation and what comes in between", .timeLimit(.minutes(5)))
struct DictationInterleavingTests {
    @Test("Whatever comes in between, the words arrive once, are kept, or were thrown away by the person")
    func everythingThatCanComeInBetween() async throws {
        for (row, problems) in await run(Interleaving.all.filter { $0.knownIssue == nil }) {
            Issue.record(GuardProblem("\(row): \(problems.joined(separator: "; "))"))
        }
    }

    /// A step the app reports but the table never holds would be a hole in it.
    @Test("Every step the app reports is held, fails and never answers in the table", arguments: DictationStep.allCases)
    func everyStepIsInTheTable(_ step: DictationStep) {
        let moment = PausePoint(before: step)
        #expect(moment.gate != nil)
        for event in [OutsideEvent.fails, .neverAnswers, .cancel, .quit] {
            #expect(Interleaving.all.contains { $0.point == moment && $0.event == event }, "\(event) at \(moment)")
        }
    }

    @Test("What today's app still gets wrong in the table")
    func knownIssues() async throws {
        let rows = Interleaving.allWithKnownIssues
        let failures = await run(rows, limit: rows.count)
        for row in rows {
            guard let issue = row.knownIssue else { continue }
            withKnownIssue(issue.reason, isIntermittent: !issue.isSure) {
                for (failed, problems) in failures where failed.description == row.description {
                    for problem in problems { Issue.record(GuardProblem("\(row): \(problem)")) }
                }
            } matching: { found in issue.says.contains { "\(found)".contains($0) } }
        }
    }

    /// A few at a time, because they share the main thread as they do in the app.
    /// Stops after a dozen failures unless told otherwise: more say nothing new.
    func run(
        _ rows: [Interleaving], secret: Secret? = nil, limit: Int = 12
    ) async -> [(Interleaving, [String])] {
        let queue = Rows(rows, secret, limit)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask { await Self.work(on: queue) }
            }
        }
        return queue.failures
    }

    @MainActor
    private final class Rows {
        var waiting: ArraySlice<Interleaving>
        var failures: [(Interleaving, [String])] = []
        let secret: Secret?
        let limit: Int
        init(_ rows: [Interleaving], _ secret: Secret?, _ limit: Int) {
            waiting = rows[...]
            self.limit = limit
            self.secret = secret
        }
    }

    private static func work(on rows: Rows) async {
        while rows.failures.count < rows.limit, let row = rows.waiting.popFirst() {
            do {
                let person = try DictatingPerson(row, secret: rows.secret)
                let problems = rows.secret == nil ? await person.run() : await person.runPrivately()
                if !problems.isEmpty { rows.failures.append((row, problems)) }
            } catch {
                rows.failures.append((row, ["\(error)"]))
            }
        }
    }
}
