import AppKit
import Foundation
import Testing
@testable import Steno
@testable import StenoKit

@MainActor
@Suite("The Mac sleeps during a dictation", .serialized)
struct DictationSleepTests {
    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    private func makeSession() -> (DictationController, DictationOutcomeCoordinator, NotificationCenter) {
        let center = NotificationCenter()
        let coordinator = DictationOutcomeCoordinator()
        let controller = makeTestDictationController(
            hotkey: ConfirmingHotkey(), coordinator: coordinator, workspaceNotificationCenter: center
        )
        return (controller, coordinator, center)
    }

    @Test("The words already spoken are transcribed and saved, and never inserted", arguments: [false, true])
    func sleepKeepsTheDictation(handsFree: Bool) async throws {
        let (controller, coordinator, center) = makeSession()
        if handsFree {
            controller.toggleHandsFree()
        } else {
            controller.pressToTalkStart()
            controller.pressToTalkConfirmed()
        }
        let recording = await eventually { controller.isRecording }
        try? await Task.sleep(for: .milliseconds(100))
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        let ended = await eventually { !controller.isRecording }
        let unloaded = await eventually { await coordinator.events.contains("unload") }
        let events = await coordinator.events
        let status = controller.status
        let error = controller.lastError
        await controller.teardownAndWait()
        try #require(recording && ended && unloaded, "\(events)")
        #expect(events == ["withhold", "saved", "unload"], "status: \(status)")
        #expect(status == "Your Mac went to sleep, so the dictation is in History only.")
        #expect(error.isEmpty)
    }

    @Test("If History refuses the write, nothing says the words are there, and Copy still offers them", arguments: [false, true])
    func sleepWithoutHistory(concealed: Bool) async throws {
        // A folder that can't be written, as after a disk or permission problem.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StenoSleepTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let history = HistoryStore(storageURL: directory.appendingPathComponent("history.json"))
        let center = NotificationCenter()
        let overlay = makeShortcutTestPresenter()
        let controller = makeTestDictationController(
            hotkey: ConfirmingHotkey(), overlay: overlay,
            coordinator: DictationOutcomeCoordinator(history: history, concealed: concealed),
            historyStore: history, workspaceNotificationCenter: center
        )
        controller.toggleHandsFree()
        let recording = await eventually { controller.isRecording }
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        let noticed = await eventually { controller.storageNotice != nil }
        let status = controller.status
        let notice = controller.storageNotice
        let shown = overlay.hostedEvidenceRequestedStates().last
        await controller.teardownAndWait()
        try #require(recording && noticed)
        #expect(status == "Your Mac went to sleep, so the text wasn't inserted. It couldn't be saved to History.")
        #expect(notice?.message == status)
        #expect(notice?.recoverableText == "Words")
        #expect((notice?.recoverableTextIsConcealed == true) == concealed)
        #expect(shown == .result(.failed(savedInHistory: false), showsWords: true))
    }

    @Test("A dictation already being transcribed when the Mac sleeps is saved, and never inserted")
    func sleepDuringTranscription() async throws {
        let (controller, coordinator, center) = makeSession()
        await coordinator.hold()
        controller.toggleHandsFree()
        let recording = await eventually { controller.isRecording }
        controller.stopRecording()
        let transcribing = await eventually { await coordinator.events == ["transcribing"] }
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        let withheld = await eventually { await coordinator.events.contains("withhold") }
        await coordinator.release()
        let unloaded = await eventually { await coordinator.events.contains("unload") }
        let events = await coordinator.events
        await controller.teardownAndWait()
        try #require(recording && transcribing && withheld && unloaded, "\(events)")
        #expect(events == ["transcribing", "withhold", "saved", "unload"])
    }

    @Test("If the Mac sleeps in the instant a kept recording is handed back, its text is still never inserted")
    func sleepWhileARecordingIsHandedBack() async throws {
        let (controller, coordinator, center) = makeSession()
        await coordinator.holdClaim()
        controller.toggleHandsFree()
        let recording = await eventually { controller.isRecording }
        controller.cancelActiveRecording()
        let undoable = await eventually { controller.canUndoDiscard }
        controller.undoDiscard()
        let claiming = await eventually { await coordinator.events == ["claiming"] }
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        // Too early: the coordinator doesn't have the recording yet.
        let early = await eventually { await coordinator.events.contains("too early") }
        await coordinator.releaseClaim()
        let unloaded = await eventually { await coordinator.events.contains("unload") }
        let events = await coordinator.events
        await controller.teardownAndWait()
        try #require(recording && undoable && claiming && early && unloaded, "\(events)")
        #expect(events == ["claiming", "too early", "withhold", "saved", "unload"])
    }

    @Test("An Option press not yet known to be a dictation leaves nothing behind")
    func unconfirmedPressIsDropped() async throws {
        let (controller, coordinator, center) = makeSession()
        controller.pressToTalkStart()
        let recording = await eventually { controller.recordingLifecycleState == .recordingPressToTalk }
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        let unloaded = await eventually { await coordinator.events.contains("unload") }
        let events = await coordinator.events
        await controller.teardownAndWait()
        try #require(recording)
        #expect(unloaded, "\(events)")
        #expect(!events.contains("saved") && !events.contains("inserted"), "\(events)")
    }
}

/// Records what became of each dictation.
actor DictationOutcomeCoordinator: DictationSessionCoordinating {
    private(set) var events: [String] = []
    private var withheld = false
    private var isHeld = false
    private var claimIsHeld = false
    private let history: HistoryStore?
    private let concealed: Bool

    /// With `history`, a withheld dictation is written there, as `SessionCoordinator` does.
    init(history: HistoryStore? = nil, concealed: Bool = false) {
        self.history = history
        self.concealed = concealed
    }

    func hold() { isHeld = true }
    func release() { isHeld = false }

    func startPressToTalk(appContext: AppContext) async throws -> SessionID { SessionID() }
    func endPressToTalkCapture(sessionID: SessionID) async throws {}
    /// Until the claim is released, the recording isn't the coordinator's to withhold.
    func holdClaim() { claimIsHeld = true }
    func releaseClaim() { claimIsHeld = false }
    func holdsCapturedRecording(sessionID: SessionID) async -> Bool {
        if claimIsHeld { events.append("claiming") }
        while claimIsHeld { try? await Task.sleep(for: .milliseconds(5)) }
        return true
    }
    func withholdInsertion(sessionID: SessionID) async {
        guard !claimIsHeld else { return events.append("too early") }
        withheld = true
        events.append("withhold")
    }
    func completePressToTalk(sessionID: SessionID, languageHints: [String]) async throws -> InsertResult {
        if isHeld { events.append("transcribing") }
        while isHeld { try await Task.sleep(for: .milliseconds(5)) }
        events.append(withheld ? "saved" : "inserted")
        guard withheld else { return InsertResult(status: .inserted, method: .direct, insertedText: "Words") }
        var result = InsertResult(
            status: .failed, method: .none, insertedText: "Words",
            errorMessage: SessionCoordinator.sleptBeforeInserting, copyIsConcealed: concealed ? true : nil
        )
        do {
            try await history?.append(entry: TranscriptEntry(
                appBundleID: "com.apple.mail", rawText: "words", cleanText: "Words", audioURL: nil, insertionStatus: .failed
            ))
        } catch {
            result.historyWarning = error.localizedDescription
        }
        return result
    }
    func cancel(sessionID: SessionID) async { events.append("cancel") }
    func setHandsFreeEnabled(_ enabled: Bool) async {}
    func unloadTranscriptionRuntime() async { events.append("unload") }
}
