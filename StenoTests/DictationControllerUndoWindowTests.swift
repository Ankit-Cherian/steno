import AppKit
import Foundation
import os
import Testing
@testable import Steno
@testable import StenoKit

/// An Option tap or Option shortcut inside the Undo window is not a dictation. With a
/// confirming hotkey (like production `MacHotkeyMonitor`) the window ends only once the
/// press confirms; a discarded press leaves Undo offered and the parked audio intact.
@MainActor
@Suite("DictationControllerUndoWindow", .serialized)
struct DictationControllerUndoWindowTests {
    // MARK: - Control: the harness really holds a discard

    @Test("Control: after a confirmed Option dictation is discarded, Undo is offered and the audio is parked")
    func discardedLongRecordingIsHeldForUndo() async throws {
        let harness = try UndoWindowHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller

        let audio = try await harness.recordWithOptionThenDiscard()

        #expect(controller.canUndoDiscard)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(controller.status == "Recording discarded. Undo restores it for a few seconds.")
        #expect(harness.presenter.hostedEvidenceRequestedStates().contains {
            if case .discarded = $0 { return true }
            return false
        }, "probe: the island offered the Discarded state")
        await harness.finish()
    }

    // MARK: - A press that is discarded before it confirms

    @Test(
        "An Option shortcut or short Option tap inside the Undo window leaves Undo and the parked audio alone",
        arguments: [false, true]
    )
    func optionShortcutInsideUndoWindowKeepsUndo(discardsBeforeCaptureStarts: Bool) async throws {
        let harness = try UndoWindowHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller

        let audio = try await harness.recordWithOptionThenDiscard()
        try #require(controller.canUndoDiscard)
        // Capture has closed and the discarded session has finished cleaning up, so the
        // next Option-down is not deferred by the cleanup gate.
        try #require(await undoWindowEventually { @MainActor in !controller.lifecycleDiagnostics.isCleanupInProgress })
        try #require(await undoWindowEventually { @MainActor in controller.recordingLifecycleState == .idle })
        try #require(FileManager.default.fileExists(atPath: audio.path))

        // Option goes down alone (the monitor emits start at once) ...
        harness.hotkey.onPressToTalkStart?()
        if !discardsBeforeCaptureStarts {
            // ... capture of the new press really starts (the start was not deferred) ...
            try #require(await undoWindowEventually { await harness.capture.startedCount() == 2 })
        }
        // ... and a second key arrives before 0.15 s: the filter emits discard, never confirm.
        harness.hotkey.onPressToTalkDiscarded?()

        try #require(await undoWindowEventually { @MainActor in controller.recordingLifecycleState == .idle })
        try #require(await undoWindowEventually { @MainActor in !controller.lifecycleDiagnostics.isCleanupInProgress })
        try await Task.sleep(for: .milliseconds(250))

        #expect(controller.canUndoDiscard, "an Option shortcut is not a dictation, so Undo is still offered")
        #expect(
            FileManager.default.fileExists(atPath: audio.path),
            "the discarded recording is still parked for Undo"
        )
        #expect(controller.status != "Recording discarded.", "the Undo status line was not rewritten")
        #expect(harness.presenter.hostedEvidenceIsVisible(), "the island still shows the discarded recording")
        #expect(harness.presenter.hostedEvidenceActionTitle() == "Undo", "the island still offers Undo")

        harness.presenter.hostedEvidencePressAction()
        #expect(await undoWindowEventually { @MainActor in controller.status == "Transcript typed." })
        let insertedTexts = await harness.transport.texts()
        #expect(insertedTexts == ["Restored words"])
        #expect(await harness.engine.transcriptionCount() == 1)
        await harness.finish()
    }

    // MARK: - Control: a real, confirmed dictation still ends the window

    @Test("A confirmed Option dictation inside the Undo window still ends it and deletes the discarded audio")
    func confirmedOptionDictationEndsUndoWindow() async throws {
        let harness = try UndoWindowHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller

        let audio = try await harness.recordWithOptionThenDiscard()
        try #require(controller.canUndoDiscard)
        try #require(await undoWindowEventually { @MainActor in !controller.lifecycleDiagnostics.isCleanupInProgress })
        try #require(await undoWindowEventually { @MainActor in controller.recordingLifecycleState == .idle })

        harness.hotkey.onPressToTalkStart?()
        harness.hotkey.onPressToTalkConfirmed?()
        try #require(await undoWindowEventually { @MainActor in controller.isRecording })

        #expect(await undoWindowEventually { @MainActor in !controller.canUndoDiscard })
        #expect(await undoWindowEventually { !FileManager.default.fileExists(atPath: audio.path) })

        controller.cancelActiveRecording()
        await harness.finish()
    }
}

/// The key itself is tested with `MacHotkeyMonitor`. This is what the app does with it.
@MainActor
@Suite("Escape during a hands-free recording", .serialized)
struct HandsFreeEscapeControllerTests {
    enum Start: CaseIterable { case key, window, menuBar }

    @Test("Escape discards the recording with Undo, however it was started", arguments: Start.allCases)
    func escapeDiscards(start: Start) async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        let controller = harness.controller
        #expect(!harness.hotkey.discardsHandsFreeWithEscape)
        switch start {
        case .key: harness.hotkey.onToggleHandsFree?()
        case .window: controller.startDictationFromWindow()
        case .menuBar: controller.toggleHandsFree()
        }
        try #require(await undoWindowEventually { await harness.capture.startedCount() == 1 })
        try #require(await undoWindowEventually { @MainActor in controller.recordingLifecycleState == .recordingHandsFree })
        // On a slow Mac Escape is taken before the microphone is on, with no words yet to keep.
        #expect(await undoWindowEventually { @MainActor in
            controller.isRecording && harness.hotkey.discardsHandsFreeWithEscape
        })
        try await Task.sleep(for: .milliseconds(20))

        harness.hotkey.onHandsFreeEscape?()
        #expect(await undoWindowEventually { @MainActor in controller.canUndoDiscard })
        #expect(!harness.hotkey.discardsHandsFreeWithEscape, "Escape is still taken after the recording ended")
        #expect(harness.presenter.hostedEvidenceActionTitle() == "Undo")
        #expect(await harness.engine.transcriptionCount() == 0)

        harness.presenter.hostedEvidencePressAction()
        #expect(await undoWindowEventually { await harness.transport.texts() == ["Restored words"] })
        await harness.finish()
    }

    enum SlowStart: CaseIterable { case focusedFieldLookup, mediaPause }

    /// The microphone opens first, so words said while the rest of the start is slow are recorded.
    @Test("Escape while the start is still finishing keeps the words for Undo", arguments: SlowStart.allCases)
    func escapeDuringSlowStart(slow: SlowStart) async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        defer { harness.lookupIsSlow.withLock { $0 = false } }
        let controller = harness.controller
        switch slow {
        case .focusedFieldLookup: harness.lookupIsSlow.withLock { $0 = true }
        case .mediaPause: harness.media.holdsBegin = true
        }
        controller.toggleHandsFree()
        // On a slow Mac Escape is taken before the microphone is on, with no words yet to keep.
        try #require(await undoWindowEventually { @MainActor in
            controller.isRecording && harness.hotkey.discardsHandsFreeWithEscape
        })
        if slow == .mediaPause {
            try #require(await undoWindowEventually { @MainActor in harness.media.begun.count == 1 })
        }
        try #require(controller.hasStartInProgress, "probe: the start is still running")

        harness.hotkey.onHandsFreeEscape?()
        try #require(await undoWindowEventually { @MainActor in controller.canUndoDiscard }, "no Undo for words already recorded")
        #expect(harness.presenter.hostedEvidenceActionTitle() == "Undo")
        #expect(await undoWindowEventually { await harness.capture.endedURLs().count == 1 },
                "the microphone stayed open until the start finished")
        #expect(harness.media.ended.isEmpty)

        harness.presenter.hostedEvidencePressAction()
        harness.lookupIsSlow.withLock { $0 = false }
        // Undo does not wait for the media Pause.
        #expect(await undoWindowEventually { await harness.transport.texts() == ["Restored words"] })
        #expect(await harness.engine.transcriptionCount() == 1)
        if slow == .mediaPause {
            #expect(harness.media.ended.isEmpty, "probe: the Pause is still unanswered")
            harness.media.holdsBegin = false
        }
        #expect(await undoWindowEventually { @MainActor in harness.media.ended == harness.media.begun },
                "media stayed paused")
        await harness.finish()
    }

    @Test("A discard while a media Pause is unanswered deletes the recording when Undo runs out, and a new one can start")
    func slowStartUndoRunsOut() async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        let controller = harness.controller
        let undoIsOver = TestInput(false)
        controller.undoDiscardWait = { _ in
            while !undoIsOver.value, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        }
        harness.media.holdsBegin = true
        controller.toggleHandsFree()
        try #require(await undoWindowEventually { @MainActor in harness.media.begun.count == 1 && controller.handsFreeOn })
        harness.hotkey.onHandsFreeEscape?()
        try #require(await undoWindowEventually { @MainActor in controller.canUndoDiscard })
        try #require(await undoWindowEventually { await harness.capture.endedURLs().count == 1 })
        let audio = try #require(await harness.capture.endedURLs().first)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        undoIsOver.value = true
        #expect(await undoWindowEventually { @MainActor in !controller.canUndoDiscard })
        #expect(await undoWindowEventually { !FileManager.default.fileExists(atPath: audio.path) })

        controller.toggleHandsFree()
        #expect(await undoWindowEventually { await harness.capture.startedCount() == 2 })
        harness.media.holdsBegin = false
        #expect(await undoWindowEventually { @MainActor in controller.isRecording && !controller.hasStartInProgress })
        controller.stopRecording()
        #expect(await undoWindowEventually { await harness.transport.texts() == ["Restored words"] })
        #expect(await undoWindowEventually { @MainActor in Set(harness.media.ended) == Set(harness.media.begun) },
                "media stayed paused")
        await harness.finish()
    }

    @Test("A short Option recording is still discarded at once")
    func shortOptionRecording() async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        #expect(harness.controller.undoDiscardMinimumRecording == 30)
        harness.hotkey.onPressToTalkStart?()
        harness.hotkey.onPressToTalkConfirmed?()
        try #require(await undoWindowEventually { @MainActor in harness.controller.isRecording })
        try await Task.sleep(for: .milliseconds(20))
        harness.presenter.hostedEvidencePressCancel()
        #expect(await undoWindowEventually { @MainActor in !harness.controller.isRecording })
        #expect(!harness.controller.canUndoDiscard)
        #expect(harness.controller.status == "Recording canceled.")
        await harness.finish()
    }

    @Test("Stopping gives Escape back while the words are transcribed")
    func stoppingReleasesEscape() async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        harness.controller.toggleHandsFree()
        try #require(await undoWindowEventually { @MainActor in
            harness.controller.isRecording && harness.hotkey.discardsHandsFreeWithEscape
        })
        try await Task.sleep(for: .milliseconds(20))
        harness.controller.stopRecording()
        #expect(!harness.hotkey.discardsHandsFreeWithEscape)
        harness.hotkey.onHandsFreeEscape?()
        #expect(await undoWindowEventually { await harness.transport.texts() == ["Restored words"] })
        await harness.finish()
    }

    @Test("Holding Option leaves Escape alone")
    func optionLeavesEscape() async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        harness.hotkey.onPressToTalkStart?()
        harness.hotkey.onPressToTalkConfirmed?()
        try #require(await undoWindowEventually { @MainActor in harness.controller.isRecording })
        #expect(!harness.hotkey.discardsHandsFreeWithEscape)
        harness.hotkey.onHandsFreeEscape?()
        #expect(harness.controller.isRecording)
        harness.controller.cancelActiveRecording()
        await harness.finish()
    }

    @Test("With the menu bar panel open, Escape closes the panel and the next one discards")
    func panelClosesFirst() async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        let controller = harness.controller
        var panelIsOpen = true
        controller.closeMenuPanel = { defer { panelIsOpen = false }; return panelIsOpen }
        controller.toggleHandsFree()
        try #require(await undoWindowEventually { await harness.capture.startedCount() == 1 })
        try #require(await undoWindowEventually { @MainActor in controller.isRecording })
        try await Task.sleep(for: .milliseconds(20))
        harness.hotkey.onHandsFreeEscape?()
        #expect(controller.recordingLifecycleState == .recordingHandsFree)
        #expect(harness.hotkey.discardsHandsFreeWithEscape)
        harness.hotkey.onHandsFreeEscape?()
        #expect(await undoWindowEventually { @MainActor in controller.canUndoDiscard })
        await harness.finish()
    }

    @Test("The × names Escape only while it is really listened for", arguments: [true, false])
    func tooltip(listens: Bool) async throws {
        let harness = try UndoWindowHarness(shippedMinimum: true)
        defer { harness.removeDirectory() }
        harness.hotkey.listensForEscape = listens
        harness.controller.toggleHandsFree()
        try #require(await undoWindowEventually { await harness.capture.startedCount() == 1 })
        // Capture can start before the overlay is drawn, and there is no × until then.
        try #require(await undoWindowEventually { @MainActor in
            harness.controller.isRecording && harness.presenter.hostedEvidenceDiscardHelp().toolTip != nil
        })
        #expect(harness.presenter.hostedEvidenceDiscardHelp().toolTip == (listens ? "Discard (Esc)" : "Discard"))
        try await Task.sleep(for: .milliseconds(20))
        // × works either way.
        harness.presenter.hostedEvidencePressCancel()
        #expect(await undoWindowEventually { @MainActor in harness.controller.canUndoDiscard })
        await harness.finish()
    }
}

private func undoWindowEventually(_ condition: @escaping @Sendable () async -> Bool) async -> Bool {
    await cancelTestEventually(condition)
}

// MARK: - Harness

/// Keeps every callback the controller sets and confirms presses, as `MacHotkeyMonitor` does.
private final class UndoWindowConfirmingHotkey: HotkeyService {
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
    var discardsHandsFreeWithEscape = false {
        didSet { onHandsFreeEscapeAvailabilityChanged?(discardsHandsFreeWithEscape && listensForEscape) }
    }
    var onHandsFreeEscape: (() -> Void)?
    var onHandsFreeEscapeAvailabilityChanged: ((Bool) -> Void)?
    /// False stands for macOS refusing the listener.
    var listensForEscape = true
    func start() {}
    func stop() {}
}

private actor UndoWindowEngine: TranscriptionEngine {
    private var count = 0
    func transcribe(audioURL: URL, request: TranscriptionRequest) async throws -> RawTranscript {
        count += 1
        return RawTranscript(text: "restored words")
    }
    func transcriptionCount() -> Int { count }
}

/// A fake that grants every Pause and records each call. It sends nothing to any real player.
@MainActor
private final class UndoWindowMediaService: MediaInterruptionService {
    private(set) var begun: [UUID] = []
    private(set) var ended: [UUID] = []
    /// True stands for a player that has not answered the Pause yet.
    var holdsBegin = false

    func beginInterruption() async -> MediaInterruptionToken? {
        let token = MediaInterruptionToken()
        begun.append(token.id)
        // Not cut short by a cancel, so the token always comes back to be released.
        while holdsBegin { await Task { try? await Task.sleep(for: .milliseconds(5)) }.value }
        return token
    }

    func endInterruption(token: MediaInterruptionToken) async {
        ended.append(token.id)
    }
}

/// The real controller and coordinator with a fake capture, engine, transport, clipboard and
/// media service, an offscreen overlay presenter and a temporary preferences file.
@MainActor
private final class UndoWindowHarness {
    let directory: URL
    let hotkey = UndoWindowConfirmingHotkey()
    let capture: TranscriptionCancelCapture
    let engine = UndoWindowEngine()
    let transport = TranscriptionCancelTransport()
    let clipboard = MemoryClipboardService()
    let media = UndoWindowMediaService()
    /// True while the focused field is slow to answer, which blocks the lookup as it does in the app.
    let lookupIsSlow = OSAllocatedUnfairLock(initialState: false)
    let history: HistoryStore
    let preferencesStore: AppPreferencesStore
    let coordinator: SessionCoordinator
    let presenter: WaveformOverlayPresenter
    let controller: DictationController
    var frontmost = AppContext(bundleIdentifier: "com.example.steno-test-editor", appName: "Test Editor")

    init(shippedMinimum: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StenoUndoWindow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        capture = TranscriptionCancelCapture(directory: directory)
        history = HistoryStore(
            storageURL: directory.appendingPathComponent("history.json")
        )
        preferencesStore = AppPreferencesStore(storageURL: directory.appendingPathComponent("preferences.json"))
        let lookupIsSlow = self.lookupIsSlow
        let lookup: @Sendable (AppContext) -> Result<EditorTargetHandle, EditorTargetUnavailableReason> = { _ in
            while lookupIsSlow.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
            return .failure(.unsupportedElement)
        }
        coordinator = SessionCoordinator(
            captureService: capture,
            transcriptionEngine: engine,
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: [
                transport,
                ClipboardInsertionTransport(clipboard: clipboard),
            ]),
            historyStore: history,
            lexiconService: PersonalLexiconService(entries: []),
            styleProfileService: StyleProfileService(),
            editorTargetCapture: lookup
        )
        presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        // Undo stays up until it is pressed, also on a busy Mac.
        presenter.clock = { 0 }
        var provider: (@MainActor () -> AppContext)?
        controller = DictationController(
            hotkey: hotkey,
            clipboardService: clipboard,
            overlay: presenter,
            mediaInterruption: media,
            preferencesStore: preferencesStore,
            coordinator: coordinator,
            runtimeRebuildOverride: { nil },
            overlayDismissDelay: { try? await Task.sleep(for: .seconds(60)) },
            historyStore: history,
            usageAnalyticsStore: UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json")),
            legacyHistoryURL: directory.appendingPathComponent("legacy.json"),
            systemIntegrationsEnabled: false,
            appContextProvider: { provider?() ?? .unknown },
            targetDisplayPointProvider: { CGPoint(x: 400, y: 300) },
            workspaceNotificationCenter: nil,
            permissionStatusReader: {
                PermissionStatusSnapshot(microphone: .granted, accessibility: .granted, inputMonitoring: .granted)
            }
        )
        controller.microphonePermissionStatus = .granted
        provider = { [unowned self] in self.frontmost }
        if !shippedMinimum { controller.undoDiscardMinimumRecording = 0 }
        controller.undoDiscardWindow = .seconds(30)
    }

    /// Holds Option past the confirmation delay, then discards with the island's x. Returns the
    /// parked audio file. Waits until the media pause was released and Undo is offered.
    func recordWithOptionThenDiscard() async throws -> URL {
        hotkey.onPressToTalkStart?()
        hotkey.onPressToTalkConfirmed?()
        try #require(await undoWindowEventually { await self.capture.startedCount() == 1 })
        try #require(await undoWindowEventually { @MainActor in self.controller.isRecording })
        try #require(await undoWindowEventually { @MainActor in self.media.begun.count == 1 })
        try #require(await undoWindowEventually { @MainActor in !self.controller.lifecycleDiagnostics.hasActiveStartTask })
        try await Task.sleep(for: .milliseconds(20))
        presenter.hostedEvidencePressCancel()
        try #require(await undoWindowEventually { @MainActor in !self.controller.isRecording })
        try #require(await undoWindowEventually { @MainActor in self.media.ended == self.media.begun })
        try #require(await undoWindowEventually { @MainActor in self.controller.canUndoDiscard })
        try #require(await undoWindowEventually { await self.capture.endedURLs().count == 1 })
        return try #require(await capture.endedURLs().first)
    }

    func finish() async {
        await controller.teardownAndWait()
        await coordinator.shutdown()
    }

    func removeDirectory() {
        try? FileManager.default.removeItem(at: directory)
    }
}
