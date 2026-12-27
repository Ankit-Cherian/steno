import AppKit
import Foundation
import Testing
@testable import Steno
import StenoKit

@MainActor
final class CountingHotkeyService: HotkeyService {
    var onPressToTalkStart: (() -> Void)?
    var onPressToTalkStop: (() -> Void)?
    var onToggleHandsFree: (() -> Void)?
    var onRegistrationStatusChanged: ((HotkeyRegistrationStatus) -> Void)?
    var onPasteLastShortcutStatusChanged: ((HotkeyRegistrationStatus) -> Void)?
    var isOptionPressToTalkEnabled = true
    var globalToggleKeyCode: UInt16?
    private(set) var startCount = 0

    func start() { startCount += 1 }
    func stop() {}
}

@MainActor
private final class PermissionFixture {
    let notifications = NotificationCenter()
    let hotkey = CountingHotkeyService()
    var permissions = PermissionStatusSnapshot(microphone: .granted, accessibility: .granted, inputMonitoring: .granted)
    private(set) var controller: DictationController!
    private var permissionReads = 0

    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StenoPermissionTests-\(UUID().uuidString)", isDirectory: true)
        let clipboard = MemoryClipboardService()
        controller = DictationController(
            hotkey: hotkey,
            clipboardService: clipboard,
            overlay: WaveformOverlayPresenter(observeAccessibilityChanges: false),
            mediaInterruption: IsolatedTestMediaService(),
            preferencesStore: AppPreferencesStore(storageURL: directory.appendingPathComponent("preferences.json")),
            runtimeRebuildOverride: { nil },
            historyStore: HistoryStore(storageURL: directory.appendingPathComponent("history.json")),
            usageAnalyticsStore: UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage.json")),
            legacyHistoryURL: directory.appendingPathComponent("legacy.json"),
            systemIntegrationsEnabled: false,
            applicationNotificationCenter: notifications,
            permissionStatusReader: { [unowned self] in
                self.permissionReads += 1
                return self.permissions
            }
        )
    }

    func becomeActive() async {
        let reads = permissionReads
        notifications.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        // The observer hops to the main actor in a task, and reads and applies them there in one step.
        #expect(await eventuallyOnMain { self.permissionReads > reads })
    }
}

@MainActor
@Suite("Permission refresh")
struct PermissionRefreshTests {
    @Test("Returning to Steno after a change in System Settings shows the new status")
    func activationRefreshesStatus() async {
        let fixture = PermissionFixture()
        defer { fixture.controller.teardown() }
        let controller = fixture.controller!
        controller.refreshPermissionStatuses()
        #expect(controller.accessibilityPermissionStatus == .granted)

        fixture.permissions.accessibility = .denied
        await fixture.becomeActive()
        #expect(controller.accessibilityPermissionStatus == .denied)

        fixture.permissions = .init(microphone: .denied, accessibility: .granted, inputMonitoring: .granted)
        await fixture.becomeActive()
        #expect(controller.microphonePermissionStatus == .denied)
        #expect(controller.accessibilityPermissionStatus == .granted)
    }

    @Test("Activation reinstalls the hotkey monitor only when shortcut access changed")
    func activationReinstallsHotkeysOnlyOnChange() async {
        let fixture = PermissionFixture()
        defer { fixture.controller.teardown() }
        fixture.controller.refreshPermissionStatuses()
        let starts = fixture.hotkey.startCount

        await fixture.becomeActive()
        #expect(fixture.hotkey.startCount == starts, "nothing changed")

        fixture.permissions.inputMonitoring = .denied
        await fixture.becomeActive()
        #expect(fixture.hotkey.startCount == starts + 1)
    }

    @Test("A failed Paste Last Dictation shortcut retries on activation until it recovers")
    func activationRetriesFailedPasteShortcut() async {
        let fixture = PermissionFixture()
        defer { fixture.controller.teardown() }
        fixture.controller.refreshPermissionStatuses()
        fixture.hotkey.onPasteLastShortcutStatusChanged?(.unavailable(reason: "Shortcut unavailable"))
        let starts = fixture.hotkey.startCount
        await fixture.becomeActive()
        #expect(fixture.hotkey.startCount == starts + 1)
        fixture.hotkey.onPasteLastShortcutStatusChanged?(.registered)
        await fixture.becomeActive()
        #expect(fixture.hotkey.startCount == starts + 1)
        #expect(fixture.controller.pasteLastShortcutMessage.isEmpty)
    }

    @Test("Activation retries a hotkey registration that failed")
    func activationRetriesFailedRegistration() async {
        let fixture = PermissionFixture()
        defer { fixture.controller.teardown() }
        fixture.controller.refreshPermissionStatuses()
        fixture.hotkey.onRegistrationStatusChanged?(.unavailable(reason: "Accessibility permission required for global hotkey."))
        let starts = fixture.hotkey.startCount

        await fixture.becomeActive()
        #expect(fixture.hotkey.startCount == starts + 1)
    }

    @Test("Each Open Settings link names its own Privacy & Security list")
    func privacyPaneLinks() {
        #expect(PermissionDiagnostics.PrivacyPane.microphone.settingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        #expect(PermissionDiagnostics.PrivacyPane.accessibility.settingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(PermissionDiagnostics.PrivacyPane.inputMonitoring.settingsURL.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }
}

@Suite("Review settings routing")
struct SettingsRecoveryRoutingTests {
    private func context(
        microphone: PermissionDiagnostics.AccessStatus = .granted,
        accessibility: PermissionDiagnostics.AccessStatus = .granted,
        lastError: String = "",
        target: ErrorRecoveryTarget? = nil,
        hotkeyMessage: String = ""
    ) -> SettingsRecovery.Context {
        .init(
            microphone: microphone,
            accessibility: accessibility,
            lastError: lastError,
            lastErrorTarget: target,
            hotkeyMessage: hotkeyMessage
        )
    }

    @Test("A missing microphone permission opens Permissions")
    func microphoneOpensPermissions() {
        #expect(SettingsRecovery.section(for: context(microphone: .denied, lastError: "x")) == .permissions)
    }

    @Test("A failed shortcut registration opens Permissions, where Check Again retries it")
    func shortcutRetry() {
        #expect(SettingsRecovery.section(for: context(accessibility: .denied, hotkeyMessage: "Hands-free key unavailable.")) == .permissions)
        #expect(SettingsRecovery.section(for: context(hotkeyMessage: "Hands-free key unavailable.")) == .permissions)
    }

    @Test("A model failure opens Speech model")
    func modelErrorOpensSpeechModel() {
        let message = "Couldn't download Medium."
        let target = ErrorRecoveryTarget(message: message, section: .engine)
        #expect(SettingsRecovery.section(for: context(lastError: message, target: target)) == .engine)
    }

    @Test("An insertion problem opens Text output, or Permissions while Accessibility is missing")
    func insertionErrorOpensTextOutput() {
        let message = "The editor closed before insertion."
        let target = ErrorRecoveryTarget(message: message, section: .output)
        #expect(SettingsRecovery.section(for: context(lastError: message, target: target)) == .output)
        #expect(SettingsRecovery.section(for: context(accessibility: .denied, lastError: message, target: target)) == .permissions)
    }

    @Test("A target recorded for an earlier error isn't used for a newer one")
    func staleTargetIsIgnored() {
        let target = ErrorRecoveryTarget(message: "Couldn't download Medium.", section: .engine)
        #expect(SettingsRecovery.section(for: context(lastError: "Insertion failed", target: target)) == .recording)
        #expect(SettingsRecovery.section(for: context(accessibility: .denied, lastError: "Insertion failed", target: target)) == .permissions)
    }
}

@MainActor
@Test("A failed model download sends Review settings to Speech model")
func modelDownloadFailureRoutesToSpeechModel() async throws {
    let fixture = try ModelSetupFixture(failure: URLError(.timedOut))
    defer { fixture.tearDown() }
    let controller = fixture.controller!
    controller.microphonePermissionStatus = .granted
    controller.accessibilityPermissionStatus = .granted
    controller.inputMonitoringPermissionStatus = .granted

    controller.downloadWhisperModel(.mediumEn)
    #expect(await fixture.waitForDownloadToFinish())

    #expect(controller.lastError == controller.modelDownloadMessage)
    #expect(controller.recoverySection == .engine)
}

@MainActor
@Suite("Microphone message after the fix", .serialized)
struct MicrophoneMessageTests {
    private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
        await eventuallyOnMain(condition)
    }

    @Test("Turning the microphone back on takes away the message that it is off")
    func microphoneMessageEndsWithTheFix() async throws {
        let access = TestInput(PermissionDiagnostics.AccessStatus.denied)
        let controller = makeTestDictationController(
            hotkey: ConfirmingHotkey(), coordinator: DictationOutcomeCoordinator(),
            permissionStatusReader: {
                PermissionStatusSnapshot(microphone: access.value, accessibility: .granted, inputMonitoring: .granted)
            }
        )
        controller.microphoneAccessProvider = { access.value }
        controller.pressToTalkStart()
        controller.pressToTalkConfirmed()
        let refused = await eventually { controller.lastError.contains("Microphone access is off") }
        controller.pressToTalkStop()

        // The person turns it on in System Settings and comes back to Steno.
        access.value = .granted
        controller.refreshPermissionStatuses(reinstallHotkeysOnlyIfChanged: true)
        let granted = await eventually { controller.microphonePermissionStatus == .granted }
        try? await Task.sleep(for: .milliseconds(100))
        let message = controller.lastError
        await controller.teardownAndWait()
        try #require(refused && granted)
        #expect(message.isEmpty, "still says: \(message)")
    }

    @Test("A denied microphone is named by one strip, on Today and elsewhere")
    func namedOnce() {
        let context = RecoveryStrips.Context(
            status: WindowStatusInputs(microphone: .denied), lastError: DictationController.microphoneAccessOffError
        )
        #expect(RecoveryStrips.strips(for: context, onToday: false).map(\.kind) == [.microphoneOff])
        #expect(RecoveryStrips.strips(for: context, onToday: true).isEmpty)
        var other = context
        other.lastError = "The model could not be loaded."
        #expect(RecoveryStrips.strips(for: other, onToday: true).map(\.kind) == [.attention])
    }
}
