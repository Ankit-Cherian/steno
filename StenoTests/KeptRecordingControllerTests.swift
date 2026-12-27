import AppKit
import Combine
import Foundation
@testable import StenoKit
import Testing
@testable import Steno

private struct HelperCrashed: Error {}

private extension HistoryStore {
    /// Keeps every other call waiting until `end`, as a slow disk would.
    func hold(until end: DispatchSemaphore, whenHeld: @Sendable () -> Void) {
        whenHeld()
        _ = end.wait(timeout: .now() + .seconds(Int(hangGuardCeiling.components.seconds)))
    }
}

/// A recording whose transcription failed, from the failure to its end, through the real
/// controller and coordinator.
@Suite("Kept recordings", .serialized)
@MainActor
struct KeptRecordingControllerTests {
    private func eventually(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        await insertionEventually { @MainActor in condition() }
    }

    private func dictateAndFail(_ harness: InsertionBehaviourHarness, errors: Int = 1) async throws {
        await harness.engine.fail(with: Array(repeating: HelperCrashed(), count: errors))
        let kept = harness.controller.keptRecordings.count
        harness.controller.pressToTalkStart()
        try #require(await eventually { harness.controller.isRecording })
        harness.controller.pressToTalkStop()
        try #require(await eventually { harness.controller.keptRecordings.count == kept + 1 })
        try #require(await eventually { harness.controller.recordingLifecycleState == .idle })
    }

    private func pressTryAgain(_ harness: InsertionBehaviourHarness) {
        harness.presenter.onTryAgain?()
    }

    private let offer = OverlayState.result(.transcriptionFailed(recordingKept: true), showsWords: true)

    @Test("The overlay offers Try Again, which inserts the text once, saves it and deletes the recording")
    func retryFromOverlayInserts() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        controller.speechModelExists = { _ in true }
        try await dictateAndFail(harness)

        #expect(harness.presenter.hostedEvidenceRequestedStates().last == offer)
        #expect(controller.status == "Transcription failed. Recording kept.")
        let file = try #require(recordedAudio(in: harness.directory).first)
        #expect(recordedAudio(in: harness.directory).count == 1)
        #expect(file.pathComponents.contains("KeptRecordings"), "out of the temporary folder")
        #expect(await harness.history.recent(limit: 5).isEmpty)
        #expect(await eventually { harness.media.endedMatchesBegun() })

        pressTryAgain(harness)
        // Pressed twice, and from the window too: one try.
        pressTryAgain(harness)
        if let id = controller.keptRecordings.first?.id { controller.retryRecording(id, from: .window) }
        #expect(await insertionEventually { await harness.transport.texts().count == 1 })
        #expect(await eventually { controller.recordingLifecycleState == .idle })
        #expect(await harness.engine.transcriptionCount() == 2)
        #expect(await harness.history.recent(limit: 5).count == 1)
        #expect(controller.keptRecordings.isEmpty && controller.recordingsLostByQuitting == 0)
        #expect(recordedAudio(in: harness.directory).isEmpty)
        pressTryAgain(harness)
        #expect(controller.recordingLifecycleState == .idle)
        await harness.finish()
    }

    @Test("After moving to another app, Try Again on the overlay copies, as Undo does")
    func retryAfterAppChangeCopies() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        harness.controller.speechModelExists = { _ in true }
        try await dictateAndFail(harness)
        harness.frontmost = AppContext(bundleIdentifier: "com.example.other", appName: "Other")
        pressTryAgain(harness)
        #expect(await eventually { !harness.controller.lastTranscript.isEmpty && harness.controller.recordingLifecycleState == .idle })
        #expect(await harness.transport.texts().isEmpty)
        #expect(await harness.history.recent(limit: 5).map(\.insertionStatus) == [.copiedOnly])
        #expect(harness.presenter.hostedEvidenceRequestedStates().contains(.result(.copied(.appChanged), showsWords: true)))
        await harness.finish()
    }

    @Test("From the window or the menu bar the text is copied and saved, never inserted, in any app")
    func retryFromWindowNeverInserts() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        try await dictateAndFail(harness)
        let id = try #require(harness.controller.keptRecordings.first?.id)
        harness.controller.retryRecording(id, from: .window)
        #expect(await eventually { !harness.controller.lastTranscript.isEmpty && harness.controller.recordingLifecycleState == .idle })
        let entry = try #require(await harness.history.recent(limit: 5).first)
        #expect(await harness.clipboard.latestValue == entry.cleanText)
        #expect(entry.insertionStatus == .copiedOnly)
        #expect(await harness.transport.texts().isEmpty)
        #expect(recordedAudio(in: harness.directory).isEmpty)
        await harness.finish()
    }

    @Test("A second failure keeps the recording and says so, and a third try can still work")
    func retryFails() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        controller.speechModelExists = { _ in true }
        try await dictateAndFail(harness, errors: 2)
        let id = try #require(controller.keptRecordings.first?.id)
        pressTryAgain(harness)
        #expect(await insertionEventually { await harness.engine.transcriptionCount() == 2 })
        #expect(await eventually { controller.recordingLifecycleState == .idle })
        #expect(controller.keptRecordings.map(\.id) == [id])
        #expect(controller.recordingsLostByQuitting == 1)
        #expect(harness.presenter.hostedEvidenceRequestedStates().last == offer)
        #expect(recordedAudio(in: harness.directory).count == 1)
        pressTryAgain(harness)
        #expect(await insertionEventually { await harness.transport.texts().count == 1 })
        await harness.finish()
    }

    @Test("A new dictation works while one waits, two failures keep both, and each is tried on its own")
    func twoFailures() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        try await dictateAndFail(harness)
        let first = try #require(controller.keptRecordings.first?.id)
        try await harness.dictate()
        #expect(controller.keptRecordings.map(\.id) == [first])
        try await dictateAndFail(harness)
        #expect(controller.keptRecordings.count == 2)
        #expect(controller.keptRecordings.last?.id == first)
        #expect(recordedAudio(in: harness.directory).count == 2)

        controller.retryRecording(first, from: .window)
        #expect(await insertionEventually { await harness.history.recent(limit: 5).count == 2 })
        #expect(await eventually { controller.recordingLifecycleState == .idle })
        #expect(controller.keptRecordings.count == 1 && controller.keptRecordings.first?.id != first)
        #expect(recordedAudio(in: harness.directory).count == 1)
        await harness.finish()
    }

    @Test("Discard deletes it, and so does canceling a second try")
    func discardAndCancel() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        try await dictateAndFail(harness)
        controller.discardKeptRecording(try #require(controller.keptRecordings.first?.id))
        #expect(controller.keptRecordings.isEmpty)
        #expect(recordedAudio(in: harness.directory).isEmpty)

        try await dictateAndFail(harness)
        await harness.engine.blockUntilCanceled()
        controller.retryRecording(try #require(controller.keptRecordings.first?.id), from: .window)
        #expect(await insertionEventually { await harness.engine.transcriptionCount() == 3 })
        #expect(controller.recordingsLostByQuitting == 1, "quitting would lose the one being tried")
        controller.cancelActiveRecording()
        #expect(await insertionEventually { recordedAudio(in: harness.directory).isEmpty })
        #expect(controller.keptRecordings.isEmpty)
        #expect(await eventually { controller.recordingsLostByQuitting == 0 })
        #expect(await harness.history.recent(limit: 5).isEmpty)
        #expect(await harness.transport.texts().isEmpty)
        await harness.finish()
    }

    @Test("Once Try Again has delivered the text, quitting loses nothing, though History is still being read",
          arguments: [false, true])
    func settledBeforeHistoryIsRead(newDictation: Bool) async throws {
        let harness = try InsertionBehaviourHarness(controllerReadsHistoryItself: true)
        defer { harness.removeDirectory() }
        let controller = harness.controller
        try await dictateAndFail(harness)
        let started = TestInput(false), end = DispatchSemaphore(value: 0)
        let reader = harness.controllerHistory
        let hold = Task.detached {
            await reader.hold(until: end) { Task { @MainActor in started.value = true } }
        }
        #expect(await eventually { started.value })
        defer { end.signal() }

        pressTryAgain(harness)
        #expect(controller.recordingsLostByQuitting == 1, "not transcribed yet")
        #expect(await insertionEventually { await harness.transport.texts().count == 1 })
        #expect(await eventually { controller.recordingLifecycleState == .idle })
        #expect(controller.recentEntries.isEmpty, "probe: History is still being read")
        #expect(controller.recordingsLostByQuitting == 0)

        if newDictation {
            await harness.engine.blockUntilCanceled()
            controller.pressToTalkStart()
            try #require(await eventually { controller.isRecording })
            controller.pressToTalkStop()
            #expect(await insertionEventually { await harness.engine.transcriptionCount() == 3 })
            #expect(controller.recordingsLostByQuitting == 0)
        }
        end.signal()
        await hold.value
        #expect(await eventually { controller.recentEntries.count == 1 })
        #expect(controller.recordingsLostByQuitting == 0)
        if newDictation { controller.cancelActiveRecording() }
        await harness.finish()
    }

    @Test("A try that fails again is counted once at every moment, and one whose file is gone not at all")
    func countedOnce() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        try await dictateAndFail(harness, errors: 2)
        let id = try #require(controller.keptRecordings.first?.id)
        controller.retryRecording(id, from: .window)
        #expect(controller.keptRecordings.isEmpty && controller.recordingsLostByQuitting == 1)
        var counts: [Int] = []
        let watch = controller.$keptRecordings.dropFirst().sink { _ in counts.append(controller.recordingsLostByQuitting) }
        defer { watch.cancel() }
        #expect(await eventually { controller.keptRecordings.count == 1 && controller.recordingLifecycleState == .idle })
        #expect(counts == [1])
        #expect(controller.recordingsLostByQuitting == 1)

        try FileManager.default.removeItem(at: try #require(recordedAudio(in: harness.directory).first))
        controller.retryRecording(id, from: .window)
        #expect(await eventually { controller.status == "That recording is no longer available." })
        #expect(controller.keptRecordings.isEmpty && controller.recordingsLostByQuitting == 0)
        await harness.finish()
    }

    @Test("A canceled try that ends late leaves the count of the one being tried alone")
    func canceledTryEndsLate() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        try await dictateAndFail(harness)
        try await dictateAndFail(harness)
        let ids = controller.keptRecordings.map(\.id)
        await harness.engine.blockUntilReleased()
        controller.retryRecording(ids[0], from: .window)
        #expect(await insertionEventually { await harness.engine.transcriptionCount() == 3 })
        #expect(controller.recordingsLostByQuitting == 2)
        controller.cancelActiveRecording()
        controller.retryRecording(ids[1], from: .window)
        #expect(await insertionEventually { await harness.engine.transcriptionCount() == 4 })
        #expect(recordedAudio(in: harness.directory).count == 2, "probe: the canceled try hasn't ended")

        await harness.engine.release()
        #expect(await insertionEventually { recordedAudio(in: harness.directory).count == 1 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.recordingsLostByQuitting == 1)
        controller.cancelActiveRecording()
        await harness.engine.release()
        #expect(await insertionEventually { recordedAudio(in: harness.directory).isEmpty })
        #expect(await eventually { controller.recordingsLostByQuitting == 0 })
        await harness.finish()
    }

    @Test("Undo of a discarded recording that then fails keeps it too")
    func undoFails() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        await harness.engine.fail(with: [HelperCrashed()])
        try await harness.recordThenDiscard()
        harness.controller.undoDiscard()
        #expect(await eventually { harness.controller.keptRecordings.count == 1 })
        #expect(recordedAudio(in: harness.directory).count == 1)
        await harness.finish()
    }

    @Test("A failure at the 30-minute cutoff keeps the recording")
    func failureAtTheCutoff() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        let controller = harness.controller
        let skipped = TestInput<TimeInterval>(0)
        controller.recordingLimitClock = { Date().addingTimeInterval(skipped.value) }
        await harness.engine.fail(with: [WhisperCLITranscriptionError.timedOut])
        controller.toggleHandsFree()
        try #require(await eventually { controller.isRecording })
        skipped.value = 29 * 60 + 1
        #expect(await eventually { controller.status == "Recording stops automatically in one minute." })
        skipped.value = 30 * 60
        #expect(await eventually { controller.keptRecordings.count == 1 })
        #expect(recordedAudio(in: harness.directory).count == 1)
        await harness.finish()
    }

    @Test("Steno asks before quitting with one waiting: Don't Quit keeps it, and quitting deletes it")
    func quitting() async throws {
        let harness = try InsertionBehaviourHarness()
        defer { harness.removeDirectory() }
        try await dictateAndFail(harness)
        let delegate = AppDelegate()
        delegate.controller = harness.controller
        var asked: [Int] = []
        delegate.confirmsQuit = { asked.append($0); return false }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(asked == [1])
        #expect(harness.controller.keptRecordings.count == 1)
        #expect(recordedAudio(in: harness.directory).count == 1)

        var quit = 0
        delegate.finishQuitting = { _ in quit += 1 }
        delegate.confirmsQuit = { [unowned delegate] in
            asked.append($0)
            // Asked again while the question is up, as an installer or a logout can.
            #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
            return true
        }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateLater)
        #expect(await eventually { quit == 1 })
        #expect(asked == [1, 1])
        #expect(recordedAudio(in: harness.directory).isEmpty)
        #expect(harness.controller.keptRecordings.isEmpty)
        await harness.coordinator.shutdown()
    }

    @Test("In the quit question, Return and Escape both mean Don't Quit")
    func quitKeys() throws {
        let buttons = KeptRecordingsQuitPrompt.alert(count: 1).buttons
        #expect(buttons.map(\.title) == ["Don’t Quit", "Quit and Delete"])
        #expect(buttons.map(\.keyEquivalent) == ["\r", ""])
        func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        #expect(KeptRecordingsQuitPrompt.isEscape(try key(53, "\u{1b}")))
        #expect(!KeptRecordingsQuitPrompt.isEscape(try key(36, "\r")))
    }

    @Test("A launch clears what a crash left, and never another running Steno's recordings")
    func folder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KeptFolder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        let running = KeptRecordingFolder(root: root)
        let directory = try #require(running.claim())
        #expect(running.claim() == directory)
        #expect(try mode(root) == 0o700 && mode(directory) == 0o700)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // A folder nobody has locked, as after a crash.
        let crashed = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: crashed, withIntermediateDirectories: false)
        try Data([1]).write(to: crashed.appendingPathComponent("speech.wav"))

        KeptRecordingFolder.removeLeftovers(in: root)
        #expect(!FileManager.default.fileExists(atPath: crashed.path))
        #expect(FileManager.default.fileExists(atPath: directory.path))
        running.remove()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("Tests and previews never name Steno's real folder")
    func realFolderIsOptIn() {
        #expect(makeTestDictationController(hotkey: TranscriptionCancelHotkey()).keptRecordingsDirectory == nil)
        #expect(IsolatedAppPreview.makeController(populated: false).keptRecordingsDirectory == nil)
    }

    @Test("The window lists three recordings and counts the rest; the menu bar offers the same ones")
    func listing() {
        let recordings = (0..<5).map { index in
            KeptRecordingSummary(id: SessionID(), startedAt: Date(timeIntervalSince1970: Double(index) * 60), durationMS: 1_800_000)
        }
        let strips = RecoveryStrips.keptRecordings(recordings, canTryAgain: true)
        let busy = RecoveryStrips.keptRecordings(recordings, canTryAgain: false)
        #expect(strips.allSatisfy { $0.isPrimaryEnabled } && busy.allSatisfy { !$0.isPrimaryEnabled })
        #expect(strips != busy)
        #expect(strips.compactMap(\.recordingID) == recordings.prefix(3).map(\.id))
        #expect(Set(strips.map(\.id)).count == 3)
        #expect(strips.last?.body.hasSuffix("2 more are waiting.") == true)
        #expect(strips.allSatisfy { $0.body.contains("30 minutes") && !$0.dismissible })

        var snapshot = MenuBarSnapshot(keptRecordings: recordings)
        func retries() -> [GroveMenuRow] {
            GroveMenuLayout.make(snapshot: snapshot, expanded: []).targets.filter { $0.id.hasPrefix("try-again.") }
        }
        #expect(retries().map(\.behaviour) == recordings.prefix(3).map { .action(.tryAgain($0.id)) })
        #expect(retries().allSatisfy { $0.isEnabled })
        snapshot.lifecycle = .transcribing
        #expect(retries().allSatisfy { !$0.isEnabled })
    }

    @Test("Lengths read as people say them", arguments: [(400, "1 second"), (12_060, "12 seconds"), (61_000, "1 minute"), (1_800_000, "30 minutes")])
    func lengths(milliseconds: Int, text: String) {
        #expect(KeptRecordingSummary(id: SessionID(), startedAt: .now, durationMS: milliseconds).length == text)
    }
}
