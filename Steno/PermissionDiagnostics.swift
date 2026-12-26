import AppKit
import AVFoundation
import ApplicationServices
import Foundation

enum StenoPermission: Hashable, CaseIterable {
    case microphone, accessibility, inputMonitoring

    var title: String {
        switch self {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        }
    }

    var symbolName: String {
        switch self {
        case .microphone: "mic"
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard"
        }
    }

    var reason: String {
        switch self {
        case .microphone: "To hear you while you dictate."
        case .accessibility: "To insert your words where you’re typing. Nearby text is used only if you turn on continuation."
        case .inputMonitoring: "To recognize shortcuts in any app. Steno matches key codes for hands-free, Paste Last Dictation and Escape, without reading typed text."
        }
    }

    @MainActor
    func status(in controller: DictationController) -> PermissionDiagnostics.AccessStatus {
        switch self {
        case .microphone: controller.microphonePermissionStatus
        case .accessibility: controller.accessibilityPermissionStatus
        case .inputMonitoring: controller.inputMonitoringPermissionStatus
        }
    }

    @MainActor
    func request(using controller: DictationController) {
        switch self {
        case .microphone: controller.requestMicrophonePermission()
        case .accessibility: controller.requestAccessibilityPermission()
        case .inputMonitoring: controller.requestInputMonitoringPermission()
        }
    }

    @MainActor
    func openSettings(using controller: DictationController) {
        switch self {
        case .microphone: controller.openMicrophoneSettings()
        case .accessibility: controller.openAccessibilitySettings()
        case .inputMonitoring: controller.openInputMonitoringSettings()
        }
    }
}

struct PermissionStatusSnapshot: Equatable {
    var microphone: PermissionDiagnostics.AccessStatus
    var accessibility: PermissionDiagnostics.AccessStatus
    var inputMonitoring: PermissionDiagnostics.AccessStatus

    @MainActor
    static func current() -> PermissionStatusSnapshot {
        .init(
            microphone: PermissionDiagnostics.microphoneStatus(),
            accessibility: PermissionDiagnostics.accessibilityStatus(),
            inputMonitoring: PermissionDiagnostics.inputMonitoringStatus()
        )
    }
}

struct PermissionDiagnostics {
    enum AccessStatus: String {
        case granted = "Granted"
        case denied = "Denied"
        case unknown = "Unknown"
    }

    static func microphoneStatus() -> AccessStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .unknown
        @unknown default:
            return .unknown
        }
    }

    static func accessibilityStatus() -> AccessStatus {
        AXIsProcessTrusted() ? .granted : .denied
    }

    static func inputMonitoringStatus() -> AccessStatus {
        CGPreflightListenEventAccess() ? .granted : .denied
    }

    static func requestMicrophonePermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    static func requestAccessibilityPermission() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func requestInputMonitoringPermission() -> Bool {
        if CGPreflightListenEventAccess() {
            return true
        }
        _ = CGRequestListenEventAccess()
        // The request call may return before user action. Check preflight later.
        return false
    }

    /// The System Settings list that grants each permission.
    enum PrivacyPane: CaseIterable {
        case microphone
        case accessibility
        case inputMonitoring

        var settingsURL: URL {
            let anchor = switch self {
            case .microphone: "Privacy_Microphone"
            case .accessibility: "Privacy_Accessibility"
            case .inputMonitoring: "Privacy_ListenEvent"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    static func openAccessibilitySettings() {
        openPrivacyPane(.accessibility)
    }

    static func openMicrophoneSettings() {
        openPrivacyPane(.microphone)
    }

    static func openInputMonitoringSettings() {
        openPrivacyPane(.inputMonitoring)
    }

    static func openPrivacyPane(_ pane: PrivacyPane) {
        if !NSWorkspace.shared.open(pane.settingsURL) {
            openPrivacySecuritySettings()
        }
    }

    static func revealCurrentAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func currentAppBundlePath() -> String {
        Bundle.main.bundleURL.path
    }

    private static func openPrivacySecuritySettings() {
        openSettingsURL("x-apple.systempreferences:com.apple.settings.PrivacySecurity")
    }

    private static func openSettingsURL(_ value: String) {
        guard let url = URL(string: value) else { return }
        NSWorkspace.shared.open(url)
    }
}
