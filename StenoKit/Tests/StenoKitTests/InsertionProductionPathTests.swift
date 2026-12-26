#if os(macOS)
import Foundation
import Testing
@testable import StenoKit

@Test("The transport factory keeps the configured order and always ends with clipboard recovery")
func insertionFactoryKeepsConfiguredOrder() {
    let system = makeFakeInsertionSystem(
        keys: FakeKeyPoster(),
        activator: FakeApplicationActivator(),
        accessibility: FakeAccessibilityClient()
    )
    let clipboard = MemoryClipboardService()

    let defaults = MacInsertionTransportFactory.makeTransports(
        orderedMethods: defaultInsertionOrder,
        clipboard: clipboard,
        system: system
    )
    #expect(defaults.map(\.method) == [.direct, .accessibility, .clipboardPaste])

    let withoutClipboard = MacInsertionTransportFactory.makeTransports(
        orderedMethods: [.accessibility, .none, .direct],
        clipboard: clipboard,
        system: system
    )
    #expect(withoutClipboard.map(\.method) == [.accessibility, .direct, .clipboardPaste])
}

@Test("Default settings type into the target app when it is frontmost")
func productionPathTypesIntoFrontmostTarget() async {
    let keys = FakeKeyPoster()
    let clipboard = MemoryClipboardService()
    let service = makeProductionInsertionService(
        clipboard: clipboard,
        keys: keys,
        activator: FakeApplicationActivator(),
        accessibility: FakeAccessibilityClient()
    )

    let result = await service.insert(text: "hello there", target: productionPathContext)

    #expect(result.status == .inserted)
    #expect(result.method == .direct)
    #expect(keys.typedText == ["hello there"])
    #expect(await clipboard.latestValue == "")
}

@Test("The target app is brought forward only when it does not already have the keyboard", arguments: [
    (false, false), (true, false), (false, true),
])
func activationOnlyWhenNeeded(otherAppInFront: Bool, stenoHasKeyboard: Bool) async {
    let keys = FakeKeyPoster()
    let activator = FakeApplicationActivator()
    if otherAppInFront { activator.switchToOtherApp("com.apple.Notes", targetRefusesActivation: false) }
    activator.stenoHasKeyboard = stenoHasKeyboard
    let service = makeProductionInsertionService(
        clipboard: MemoryClipboardService(), keys: keys, activator: activator, accessibility: FakeAccessibilityClient())

    let result = await service.insert(text: "hello there", target: productionPathContext)

    #expect(result.status == .inserted)
    #expect(keys.typedText == ["hello there"])
    let needed = otherAppInFront || stenoHasKeyboard
    #expect(activator.activationRequests == (needed ? [productionPathBundleID] : []))
}

@Test("Switching apps just after the target was seen in front copies the text instead of typing it")
func switchingAppsAtTheLastInstantTypesNothing() async {
    let keys = FakeKeyPoster()
    let clipboard = MemoryClipboardService()
    let activator = FakeApplicationActivator()
    let accessibility = FakeAccessibilityClient()
    let insertionGuard = InsertionTargetGuard(
        startCapture: EditorTargetHandle.capture(target: productionPathContext, client: accessibility),
        lookup: { EditorTargetHandle.capture(target: $0, client: accessibility) }
    )
    var system = makeFakeInsertionSystem(keys: keys, activator: activator, accessibility: accessibility)
    system.hasKeyboard = { bundleID in
        let wasInFront = activator.frontmostBundleIdentifier() == bundleID
        activator.switchToOtherApp("com.apple.Notes", targetRefusesActivation: true)
        accessibility.focusOtherApp("com.apple.Notes")
        return wasInFront
    }
    let service = InsertionService(transports: MacInsertionTransportFactory.makeTransports(
        orderedMethods: defaultInsertionOrder, clipboard: clipboard, system: system))

    let result = await service.insert(
        text: "meant for the editor", target: productionPathContext, editorTarget: nil, insertionGuard: insertionGuard,
        clipboardRecoveryText: "meant for the editor", commitAuthorization: InsertionCommitAuthorization())

    #expect(result.status == .copiedOnly)
    #expect(keys.events.isEmpty)
    #expect(accessibility.writes.isEmpty)
    #expect(await clipboard.latestValue == "meant for the editor")
}

@Test("Default settings copy instead of typing when the target app can't be brought to the front")
func productionPathCopiesWhenTargetAppIsNotFrontmost() async {
    let keys = FakeKeyPoster()
    let clipboard = MemoryClipboardService()
    let activator = FakeApplicationActivator()
    let accessibility = FakeAccessibilityClient()
    // The user switched to Notes during transcription, and macOS declines to
    // bring the original app back.
    activator.switchToOtherApp("com.apple.Notes", targetRefusesActivation: true)
    accessibility.focusOtherApp("com.apple.Notes")
    let service = makeProductionInsertionService(
        clipboard: clipboard,
        keys: keys,
        activator: activator,
        accessibility: accessibility
    )

    let result = await service.insert(text: "meant for the editor", target: productionPathContext)

    #expect(result.status == .copiedOnly)
    #expect(result.method == .clipboardPaste)
    #expect(keys.events.isEmpty)
    #expect(accessibility.writes.isEmpty)
    #expect(await clipboard.latestValue == "meant for the editor")
}

@Test("Default settings copy instead of typing when the target app has quit")
func productionPathCopiesWhenTargetAppQuit() async {
    let keys = FakeKeyPoster()
    let clipboard = MemoryClipboardService()
    let activator = FakeApplicationActivator(frontmost: "com.apple.Notes", running: ["com.apple.Notes"])
    let accessibility = FakeAccessibilityClient(focusedBundle: "com.apple.Notes")
    let service = makeProductionInsertionService(
        clipboard: clipboard,
        keys: keys,
        activator: activator,
        accessibility: accessibility
    )

    let result = await service.insert(text: "meant for the editor", target: productionPathContext)

    #expect(result.status == .copiedOnly)
    #expect(keys.events.isEmpty)
    #expect(accessibility.writes.isEmpty)
    #expect(await clipboard.latestValue == "meant for the editor")
}
#endif

#if os(macOS)
@Test("Remote-desktop targets paste through the clipboard before typing")
func remoteDesktopTargetsPasteFirst() async {
    let remote = AppContext(
        bundleIdentifier: "com.microsoft.rdc.macos",
        appName: "Microsoft Remote Desktop",
        isRemoteDesktop: true
    )
    let keys = FakeKeyPoster()
    let service = makeProductionInsertionService(
        clipboard: MemoryClipboardService(),
        keys: keys,
        activator: FakeApplicationActivator(
            frontmost: remote.bundleIdentifier,
            running: [remote.bundleIdentifier]
        ),
        accessibility: FakeAccessibilityClient(focusedBundle: remote.bundleIdentifier)
    )

    let result = await service.insert(text: "remote text", target: remote)

    #expect(result.method == .clipboardPaste)
    #expect(result.pasteAttempted == true)
    #expect(keys.typedText.isEmpty)
    #expect(keys.commandShortcuts.count == 1)
}
#endif

#if os(macOS)
@Test("A slow app's Accessibility timeout is reported as a timeout, not a target change")
func exactTargetTimeoutIsReportedAsTimeout() async throws {
    let keys = FakeKeyPoster()
    let accessibility = FakeAccessibilityClient()
    let pasteboard = FakePasteboard()
    let service = makeProductionInsertionService(
        clipboard: pasteboard,
        keys: keys,
        activator: FakeApplicationActivator(),
        accessibility: accessibility
    )
    let handle = try EditorTargetHandle.capture(
        target: productionPathContext,
        client: accessibility
    ).get()
    accessibility.failCaptures(with: .timedOut)

    let result = await service.insert(
        text: "slow app",
        target: productionPathContext,
        editorTarget: handle,
        clipboardRecoveryText: "slow app",
        commitAuthorization: InsertionCommitAuthorization()
    )

    #expect(result.status == .copiedOnly)
    #expect(keys.events.isEmpty)
    #expect(result.errorMessage?.localizedCaseInsensitiveContains("respond in time") == true)
    #expect(result.errorMessage?.localizedCaseInsensitiveContains("target changed") == false)
    #expect(pasteboard.plainText == "slow app")
}
#endif

#if os(macOS)
@Test(
    "A target another app has replaced at the front is copied as app changed, not as not responding",
    arguments: [defaultInsertionOrder, [InsertionMethod.clipboardPaste]]
)
func productionPathReportsAnotherAppInFront(order: [InsertionMethod]) async {
    let keys = FakeKeyPoster()
    let activator = FakeApplicationActivator()
    let accessibility = FakeAccessibilityClient()
    // A newly launched app took the front during the dictation, and macOS
    // declines Steno's request to bring the target back.
    activator.switchToOtherApp("com.example.JustLaunched", targetRefusesActivation: true)
    accessibility.focusOtherApp("com.example.JustLaunched")
    let service = makeProductionInsertionService(
        order: order,
        clipboard: FakePasteboard(),
        keys: keys,
        activator: activator,
        accessibility: accessibility
    )

    let result = await service.insert(text: "meant for the editor", target: productionPathContext)

    #expect(result.status == .copiedOnly)
    #expect(result.copyReason == .appChanged)
    #expect(result.errorMessage == "Another app was in front—final text copied.")
    #expect(keys.events.isEmpty)
}
#endif
