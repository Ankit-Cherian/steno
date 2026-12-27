#if os(macOS)
import Foundation
import Testing
@testable import StenoKit

private let terminalContext = AppContext(
    bundleIdentifier: "com.apple.Terminal",
    appName: "Terminal"
)

private func makeTerminalService(
    pasteboard: FakePasteboard,
    keys: FakeKeyPoster,
    activator: FakeApplicationActivator = FakeApplicationActivator(
        frontmost: terminalContext.bundleIdentifier,
        running: [terminalContext.bundleIdentifier]
    ),
    restoreDelay: Duration = .milliseconds(50)
) -> InsertionService {
    InsertionService(transports: MacInsertionTransportFactory.makeTransports(
        orderedMethods: defaultInsertionOrder,
        clipboard: pasteboard,
        system: makeFakeInsertionSystem(
            keys: keys,
            activator: activator,
            accessibility: FakeAccessibilityClient(focusedBundle: terminalContext.bundleIdentifier)
        ),
        clipboardRestoreDelay: restoreDelay
    ))
}

@Test("A paste-based insertion puts the user's previous clipboard back")
func pasteRestoresPreviousClipboard() async {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)

    let result = await service.insert(text: "git status", target: terminalContext)

    #expect(keys.commandShortcuts.count == 1)
    #expect(result.method == .clipboardPaste)
    #expect(pasteboard.transientWrites == ["git status"])
    #expect(await eventually { pasteboard.restoreCount == 1 })
    #expect(pasteboard.items == [copiedImageItem])
}

@Test("A second auto-paste inside the restore delay still puts the user's own clipboard back")
func secondPasteInsideRestoreDelayRestoresUsersClipboard() async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)
    pasteboard.holdRestores()

    _ = await service.insert(text: "one", target: terminalContext)
    _ = await service.insert(text: "two", target: terminalContext)

    // Both pastes were sent before any restore ran.
    #expect(keys.commandShortcuts.count == 2)
    #expect(pasteboard.transientWrites == ["one", "two"])
    try #require(pasteboard.restoreAttemptCount == 0, "a restore ran before the second paste finished")

    // The first pending restore must neither leave the dictation behind nor restore twice.
    pasteboard.releaseRestores()
    #expect(await eventually { pasteboard.restoreAttemptCount == 2 })
    #expect(pasteboard.restoreCount == 1)
    #expect(pasteboard.items == [copiedImageItem])
}

@Test("A private item another app writes between two quick pastes is not put back")
func privateItemBetweenQuickPastesIsNotRestored() async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)
    let secret = FakePasteboard.Item(representations: [
        "public.utf8-plain-text": Data("hunter2".utf8),
        "org.nspasteboard.ConcealedType": Data()
    ])

    pasteboard.holdRestores()

    _ = await service.insert(text: "one", target: terminalContext)
    pasteboard.userCopies(secret)
    _ = await service.insert(text: "two", target: terminalContext)

    // Only the first paste has a restore to try.
    pasteboard.releaseRestores()
    #expect(await eventually { pasteboard.restoreAttemptCount == 1 })
    await service.finishPendingClipboardRestore()
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.plainText == "two")
}

@Test("A copy-only fallback leaves the dictation on the clipboard")
func copyOnlyFallbackKeepsDictationOnClipboard() async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let activator = FakeApplicationActivator(
        frontmost: "com.apple.Notes",
        running: [terminalContext.bundleIdentifier, "com.apple.Notes"],
        activatable: ["com.apple.Notes"]
    )
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys, activator: activator)

    let result = await service.insert(text: "git status", target: terminalContext)

    #expect(result.status == .copiedOnly)
    #expect(keys.events.isEmpty)
    await service.finishPendingClipboardRestore()
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.plainText == "git status")
}

@Test("A copy made while Steno reads the previous clipboard wins without a paste or a second write")
func copyDuringSnapshotWins() async {
    let copy = FakePasteboard.Item(representations: ["public.utf8-plain-text": Data("new copy".utf8)])
    let pasteboard = FakePasteboard(items: [copiedImageItem], copyDuringSnapshot: copy)
    let keys = FakeKeyPoster()
    let result = await makeTerminalService(pasteboard: pasteboard, keys: keys)
        .insert(text: "draft text", target: terminalContext)

    #expect(result.delivery == .notPasted)
    #expect(result.insertedText == "draft text")
    #expect(keys.events.isEmpty)
    #expect(pasteboard.transientWrites.isEmpty)
    #expect(pasteboard.items == [copy])
}

@Test("Steno's own restore from the last paste never refuses the next one")
func ownRestoreDuringSnapshotStillPastes() async {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)
    pasteboard.holdRestores()

    _ = await service.insert(text: "one", target: terminalContext)
    pasteboard.duringNextSnapshot {
        pasteboard.releaseRestores()
        _ = await eventually { pasteboard.restoreCount == 1 }
    }
    let second = await service.insert(text: "two", target: terminalContext)

    #expect(second.delivery == .pasteSent)
    #expect(keys.commandShortcuts.count == 2)
    #expect(pasteboard.transientWrites == ["one", "two"])
    #expect(await eventually { pasteboard.restoreCount == 2 })
    #expect(pasteboard.items == [copiedImageItem])
}

@Test("A copy made while Steno's last paste is still on the clipboard is never lost", arguments: [false, true])
func copyOverOwnWriteDuringSnapshotSurvives(isPrivate: Bool) async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)
    pasteboard.holdRestores()
    var copy = FakePasteboard.Item(representations: ["public.utf8-plain-text": Data("new copy".utf8)])
    if isPrivate { copy.representations["org.nspasteboard.ConcealedType"] = Data() }

    _ = await service.insert(text: "one", target: terminalContext)
    pasteboard.duringNextSnapshot { [copy] in pasteboard.userCopies(copy) }
    let second = await service.insert(text: "two", target: terminalContext)

    // A private item can't be put back, so Steno leaves it alone. An ordinary copy returns after the paste.
    #expect(second.delivery == (isPrivate ? .notPasted : .pasteSent))
    pasteboard.releaseRestores()
    #expect(await eventually { pasteboard.restoreAttemptCount == (isPrivate ? 1 : 2) })
    #expect(pasteboard.items == [copy])
}

@Test("Paste is not sent when the clipboard changed after Steno's write")
func pasteSkippedWhenClipboardChangedBeforeKeystroke() async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let other = FakePasteboard.Item(representations: ["public.utf8-plain-text": Data("other".utf8)])
    pasteboard.simulateExternalWriteAfterNextTransientWrite(other)
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)

    let result = await service.insert(text: "rm -rf build", target: terminalContext)

    #expect(keys.events.isEmpty)
    #expect(result.status == .copiedOnly)
    #expect(result.errorMessage?.localizedCaseInsensitiveContains("clipboard changed") == true)
    await service.finishPendingClipboardRestore()
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.items == [other])
}

@Test("A copy made after the paste is not overwritten by the restore")
func restoreSkipsWhenUserCopiedAfterPaste() async throws {
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)
    let fresh = FakePasteboard.Item(representations: ["public.utf8-plain-text": Data("fresh copy".utf8)])
    // The user copies right after the paste, before the restore is due.
    keys.afterPost = { pasteboard.userCopies(fresh) }

    _ = await service.insert(text: "make test", target: terminalContext)
    #expect(await eventually { pasteboard.restoreAttemptCount == 1 })

    #expect(keys.commandShortcuts.count == 1)
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.items == [fresh])
}
#endif

#if os(macOS)
@Test(
    "A password or other private item on the clipboard is not put back after a paste",
    arguments: [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType"
    ]
)
func pasteDoesNotRestorePrivateClipboardContent(marker: String) async throws {
    let password = FakePasteboard.Item(representations: [
        "public.utf8-plain-text": Data("correct horse battery staple".utf8),
        marker: Data()
    ])
    let pasteboard = FakePasteboard(items: [password])
    let keys = FakeKeyPoster()
    let service = makeTerminalService(pasteboard: pasteboard, keys: keys)

    let result = await service.insert(text: "git status", target: terminalContext)

    #expect(keys.commandShortcuts.count == 1)
    #expect(result.pasteAttempted == true)
    await service.finishPendingClipboardRestore()
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.plainText == "git status")
    #expect(!pasteboard.items.contains(password))
}

@Test("A restore point recognizes private clipboard markers on any item")
func restorePointRecognizesPrivateMarkers() {
    let ordinary = ClipboardRestorePoint.Item(representations: [
        .init(type: "public.utf8-plain-text", data: Data("note".utf8))
    ])
    let concealed = ClipboardRestorePoint.Item(representations: [
        .init(type: "org.nspasteboard.ConcealedType", data: Data())
    ])

    #expect(!ClipboardRestorePoint(items: [ordinary]).holdsPrivateContent)
    #expect(ClipboardRestorePoint(items: [ordinary, concealed]).holdsPrivateContent)
}
#endif

#if os(macOS)
@Test("A paste into a remote-desktop client leaves the transcript on the clipboard")
func remoteDesktopPasteKeepsTranscriptOnClipboard() async throws {
    let remote = AppContext.classified(
        bundleIdentifier: "com.microsoft.rdc.macos",
        appName: "Microsoft Remote Desktop"
    )
    #expect(remote.isRemoteDesktop)
    let pasteboard = FakePasteboard(items: [copiedImageItem])
    let keys = FakeKeyPoster()
    let service = InsertionService(transports: MacInsertionTransportFactory.makeTransports(
        orderedMethods: defaultInsertionOrder,
        clipboard: pasteboard,
        system: makeFakeInsertionSystem(
            keys: keys,
            activator: FakeApplicationActivator(
                frontmost: remote.bundleIdentifier,
                running: [remote.bundleIdentifier]
            ),
            accessibility: FakeAccessibilityClient(focusedBundle: remote.bundleIdentifier)
        ),
        clipboardRestoreDelay: .milliseconds(50)
    ))

    let result = await service.insert(text: "remote text", target: remote)

    #expect(result.status == .copiedOnly)
    #expect(result.method == .clipboardPaste)
    #expect(result.pasteAttempted == true)
    #expect(result.errorMessage == nil)
    #expect(keys.commandShortcuts.count == 1)
    // The client may fetch the clipboard long after the keystroke.
    await service.finishPendingClipboardRestore()
    #expect(pasteboard.restoreCount == 0)
    #expect(pasteboard.plainText == "remote text")
}

@Suite("Clipboard at quit")
struct ClipboardAtQuitTests {
    @Test("Quitting right after a paste still puts the person's clipboard back")
    func quitRestoresTheClipboard() async throws {
        let terminal = AppContext(bundleIdentifier: "com.apple.Terminal", appName: "Terminal")
        let copied = FakePasteboard.Item(representations: ["public.utf8-plain-text": Data("what I copied".utf8)])
        let pasteboard = FakePasteboard(items: [copied])
        let accessibility = FakeAccessibilityClient(focusedBundle: terminal.bundleIdentifier)
        let keys = FakeKeyPoster()
        let service = makeProductionInsertionService(
            clipboard: pasteboard, keys: keys,
            activator: FakeApplicationActivator(frontmost: terminal.bundleIdentifier, running: [terminal.bundleIdentifier]),
            accessibility: accessibility
        )
        let harness = try makeProductionCoordinator(
            recognizedText: "git status", insertionService: service, accessibility: accessibility
        )
        let session = try await harness.coordinator.startPressToTalk(appContext: terminal, options: SessionStartOptions())
        let result = try await harness.coordinator.stopPressToTalk(sessionID: session)
        try #require(result.pasteAttempted == true)

        // Steno exits as soon as the coordinator has shut down.
        await harness.coordinator.shutdown()
        #expect(pasteboard.items == [copied], "left on the clipboard: \(pasteboard.plainText ?? "nothing")")
    }
}
#endif
