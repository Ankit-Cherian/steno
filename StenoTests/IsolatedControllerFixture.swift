import AppKit
import Foundation
import Testing
@testable import Steno
import StenoKit

/// Mutable input shared by a test and the controller's main-actor callback.
@MainActor
final class TestInput<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// The simulated editor and its private files live as long as the controller.
private final class TestEditor: Sendable {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StenoControllerTests-\(UUID().uuidString)", isDirectory: true)

    func context() -> AppContext {
        AppContext(bundleIdentifier: "com.example.steno-test-editor", appName: "Test Editor", inputFieldDescription: "Fixture document")
    }

    deinit {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do { try FileManager.default.removeItem(at: directory) }
        catch { Issue.record("Failed to remove test editor files: \(error)") }
    }
}

/// Supplies test-owned storage and explicit system boundaries while exercising the real controller.
@MainActor
func makeTestDictationController(
    hotkey: any HotkeyService,
    overlay: WaveformOverlayPresenter = WaveformOverlayPresenter(observeAccessibilityChanges: false),
    mediaInterruption: MediaInterruptionService = IsolatedTestMediaService(),
    preferencesStore: AppPreferencesStore? = nil,
    coordinator: (any DictationSessionCoordinating)? = nil,
    runtimeRebuildOverride: (@MainActor () async -> (any DictationSessionCoordinating)?)? = nil,
    overlayDismissDelay: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(2)) },
    overlayDismissAction: (@MainActor @Sendable () -> Void)? = nil,
    historyStore: HistoryStore? = nil,
    usageAnalyticsStore: (any UsageAnalyticsStoreServicing)? = nil,
    legacyHistoryURL: URL? = nil,
    testDirectory: URL? = nil,
    workspaceNotificationCenter: NotificationCenter? = nil,
    inputLevelMeter: InputLevelMeter? = nil,
    captureService: MacAudioCaptureService? = nil,
    makeMicrophoneTester: (@MainActor (@escaping @MainActor () -> Bool) -> any MicrophoneTesting)? = nil,
    audioInputDevices: (@MainActor () -> [AudioInputDevice])? = nil,
    clipboardService: MemoryClipboardService = MemoryClipboardService(),
    isOptionHeld: (@MainActor () -> Bool)? = nil,
    permissionStatusReader: (@MainActor () -> PermissionStatusSnapshot)? = nil,
    audioComponentWarmup: (@Sendable () async -> Duration)? = nil
) -> DictationController {
    RealPointer.ignore()
    let editor = TestEditor()
    let directory = testDirectory ?? editor.directory
    let storage = StenoStorageRoot(
        dataDirectory: directory, temporaryDirectory: directory,
        legacyDataDirectory: directory.appendingPathComponent("Legacy"), migratesLegacyDirectory: false,
        modelsDirectory: directory.appendingPathComponent("WhisperModels")
    )
    return DictationController(
        hotkey: hotkey,
        clipboardService: clipboardService,
        overlay: overlay,
        mediaInterruption: mediaInterruption,
        preferencesStore: preferencesStore,
        coordinator: coordinator,
        runtimeRebuildOverride: runtimeRebuildOverride ?? { nil },
        overlayDismissDelay: overlayDismissDelay,
        overlayDismissAction: overlayDismissAction,
        historyStore: historyStore,
        usageAnalyticsStore: usageAnalyticsStore,
        legacyHistoryURL: legacyHistoryURL,
        systemIntegrationsEnabled: false,
        appContextProvider: { editor.context() },
        targetDisplayPointProvider: { CGPoint(x: 400, y: 300) },
        workspaceNotificationCenter: workspaceNotificationCenter,
        permissionStatusReader: permissionStatusReader ?? { .current() },
        isOptionHeld: isOptionHeld,
        inputLevelMeter: inputLevelMeter,
        captureService: captureService,
        makeMicrophoneTester: makeMicrophoneTester,
        audioInputDevices: audioInputDevices,
        audioComponentWarmup: audioComponentWarmup,
        launchConfiguration: LaunchConfiguration(storage: storage, managesLaunchAtLogin: false)
    )
}

@MainActor
final class IsolatedTestMediaService: MediaInterruptionService {
    func beginInterruption() async -> MediaInterruptionToken? { nil }
    func endInterruption(token: MediaInterruptionToken) async {}
}

/// Confirms presses, as `MacHotkeyMonitor` does.
@MainActor
final class ConfirmingHotkey: HotkeyService {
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

    func start() { onRegistrationStatusChanged?(.registered) }
    func stop() {}
}
