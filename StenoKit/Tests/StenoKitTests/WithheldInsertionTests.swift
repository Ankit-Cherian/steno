#if os(macOS)
import Foundation
import StenoKitTestSupport
import Testing
@testable import StenoKit

/// When the Mac sleeps mid-dictation the text is only saved: by the time it is ready another app
/// or field can be in front.
@Suite("Dictation saved without inserting")
struct WithheldInsertionTests {
    @Test("Nothing is typed, pasted or copied, and History keeps the words with their private mark", arguments: [false, true])
    func savesOnly(secure: Bool) async throws {
        let pasteboard = FakePasteboard()
        let keys = FakeKeyPoster()
        let accessibility = FakeAccessibilityClient(secure: secure)
        let service = makeProductionInsertionService(
            clipboard: pasteboard, keys: keys, activator: FakeApplicationActivator(), accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "meet at noon", insertionService: service, accessibility: accessibility
        )
        let session = try await harness.coordinator.startPressToTalk(appContext: productionPathContext, options: SessionStartOptions())
        try await harness.coordinator.endPressToTalkCapture(sessionID: session)
        await harness.coordinator.withholdInsertion(sessionID: session)
        let result = try await harness.coordinator.completePressToTalk(sessionID: session)

        #expect(result.delivery == .failed)
        #expect(result.errorMessage == SessionCoordinator.sleptBeforeInserting)
        #expect(result.historyWarning == nil)
        #expect(result.copyIsConcealed == (secure ? true : nil))
        #expect(keys.events.isEmpty)
        #expect(pasteboard.items.isEmpty, "the clipboard was written")
        let saved = try #require(await harness.historyStore.recent(limit: 1).first)
        #expect(saved.cleanText == "Meet at noon")
        #expect(saved.insertionStatus == .failed)
        #expect(saved.concealedCopy == (secure ? true : nil))
    }

    @Test("When History refuses the write, the result says so and claims nothing about History", arguments: [false, true])
    func historyRefusesTheWrite(secure: Bool) async throws {
        let accessibility = FakeAccessibilityClient(secure: secure)
        let pasteboard = FakePasteboard()
        let service = makeProductionInsertionService(
            clipboard: pasteboard, keys: FakeKeyPoster(), activator: FakeApplicationActivator(), accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "meet at noon", insertionService: service, accessibility: accessibility
        )
        let session = try await harness.coordinator.startPressToTalk(appContext: productionPathContext, options: SessionStartOptions())
        try await harness.coordinator.endPressToTalkCapture(sessionID: session)
        await harness.coordinator.withholdInsertion(sessionID: session)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: harness.files.url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: harness.files.url.path) }
        let result = try await harness.coordinator.completePressToTalk(sessionID: session)

        #expect(result.delivery == .failed && result.historyWarning != nil)
        #expect(result.insertedText == "Meet at noon")
        #expect(result.errorMessage == SessionCoordinator.sleptBeforeInserting)
        #expect(result.errorMessage?.contains("History") == false)
        #expect(result.copyIsConcealed == (secure ? true : nil))
        #expect(pasteboard.items.isEmpty)
        #expect(await harness.historyStore.recent(limit: 1).isEmpty)
        #expect(DictationResultPresentation.overlayResult(for: result, appName: "Mail", hasHistoryEntry: true) == .failed(savedInHistory: false))
    }

    @Test("The next dictation is inserted as usual")
    func appliesToOneDictation() async throws {
        let accessibility = FakeAccessibilityClient()
        let service = makeProductionInsertionService(
            clipboard: FakePasteboard(), keys: FakeKeyPoster(), activator: FakeApplicationActivator(), accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "meet at noon", insertionService: service, accessibility: accessibility
        )
        await harness.coordinator.withholdInsertion(sessionID: SessionID())
        let session = try await harness.coordinator.startPressToTalk(appContext: productionPathContext, options: SessionStartOptions())
        let result = try await harness.coordinator.stopPressToTalk(sessionID: session)
        #expect(result.delivery != .failed, "\(result)")
    }
}
#endif
