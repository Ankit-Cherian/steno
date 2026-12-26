#if os(macOS)
import Foundation
import StenoKitTestSupport
import Testing
@testable import StenoKit

/// A clipboard that refuses every write, as NSPasteboard can.
private struct RefusingClipboard: ClipboardService {
    struct Refused: LocalizedError {
        var errorDescription: String? { "The clipboard did not accept the transcript." }
    }

    func setString(_ text: String) async throws { throw Refused() }
    func setConcealedString(_ text: String) async throws { throw Refused() }
}

/// Words dictated into a password field stay private in History when no copy could be made.
@Suite("Refused copy of a password-field dictation")
struct RefusedCopyConcealmentTests {
    @Test("A password-field dictation stays marked as private when the clipboard refuses the copy",
          arguments: [false, true])
    func refusedCopyKeepsThePasswordMark(pastesFirst: Bool) async throws {
        let target = pastesFirst
            ? AppContext(bundleIdentifier: "com.apple.Terminal", appName: "Terminal")
            : productionPathContext
        let accessibility = FakeAccessibilityClient(secure: true, focusedBundle: target.bundleIdentifier)
        let service = makeProductionInsertionService(
            clipboard: RefusingClipboard(),
            keys: FakeKeyPoster(),
            activator: FakeApplicationActivator(frontmost: target.bundleIdentifier, running: [target.bundleIdentifier]),
            accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "hunter two", insertionService: service, accessibility: accessibility
        )
        let session = try await harness.coordinator.startPressToTalk(appContext: target, options: SessionStartOptions())
        let result = try await harness.coordinator.stopPressToTalk(sessionID: session)
        try #require(result.status == .failed)

        let saved = try #require(await harness.historyStore.recent(limit: 1).first)
        // Copy, Paste Last Dictation and Fix a Word all read this mark from the saved entry.
        #expect(saved.concealedCopy == true)
        #expect(result.copyIsConcealed == true)
    }

    @Test("Moving into a password field before a refused copy keeps the dictation private")
    func refusedCopyAfterMovingIntoAPasswordField() async throws {
        let accessibility = FakeAccessibilityClient()
        let service = makeProductionInsertionService(
            clipboard: RefusingClipboard(), keys: FakeKeyPoster(),
            activator: FakeApplicationActivator(), accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "hunter two", insertionService: service, accessibility: accessibility
        )
        let session = try await harness.coordinator.startPressToTalk(
            appContext: productionPathContext, options: SessionStartOptions()
        )
        accessibility.focus("password", secure: true)
        let result = try await harness.coordinator.stopPressToTalk(sessionID: session)
        try #require(result.status == .failed)
        #expect(result.copyIsConcealed == true)
        #expect(await harness.historyStore.recent(limit: 1).first?.concealedCopy == true)
    }
}
#endif
