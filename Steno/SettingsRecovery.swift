import Foundation

/// An error message paired with the Settings page that can fix it.
struct ErrorRecoveryTarget: Equatable {
    let message: String
    let section: SettingsSection
}

/// Chooses the page that can resolve the problem in the main window.
enum SettingsRecovery {
    struct Context {
        var microphone: PermissionDiagnostics.AccessStatus
        var accessibility: PermissionDiagnostics.AccessStatus
        var lastError: String
        var lastErrorTarget: ErrorRecoveryTarget?
        var hotkeyMessage: String
    }

    static func section(for context: Context) -> SettingsSection {
        if context.microphone != .granted {
            return .permissions
        }
        if !context.lastError.isEmpty,
           let target = context.lastErrorTarget,
           target.message == context.lastError {
            // Inserting text needs Accessibility; without it that is the fix.
            if target.section == .output, context.accessibility != .granted {
                return .permissions
            }
            return target.section
        }
        // Check Again retries registration here even when access already appears granted.
        return context.accessibility != .granted || !context.hotkeyMessage.isEmpty ? .permissions : .recording
    }
}
