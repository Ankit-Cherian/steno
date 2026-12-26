import SwiftUI

struct PermissionsSettingsSection: View {
    @EnvironmentObject private var controller: DictationController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPageHeader(section: .permissions, intro: "Steno checks access when you return from System Settings.")
            SettingsCard {
                ForEach(StenoPermission.allCases, id: \.self) { permission in
                    permissionRow(permission)
                }
            }
            HStack(spacing: 12) {
                Text("Dictation needs only Microphone. Shortcuts and inserting need the others.")
                    .settingsFont(.body)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Check Again") {
                    controller.refreshPermissionStatuses()
                }
                .settingsButton(.secondary)
            }
            .modifier(SecondaryInk())
            .padding(.top, 14)
        }
        .onAppear {
            controller.refreshPermissionStatuses(reinstallHotkeysOnlyIfChanged: true)
        }
    }

    private func permissionRow(_ permission: StenoPermission) -> some View {
        let status = permission.status(in: controller)
        let label = switch status {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .unknown: "Not asked yet"
        }
        return SettingsRow(label: permission.title, help: permission.reason) {
            HStack(spacing: 10) {
                SettingsStatusLabel(text: label, tone: status == .granted ? .ok : status == .denied ? .caution : .quiet)
                switch status {
                case .granted:
                    EmptyView()
                case .denied:
                    Button("Open System Settings") { permission.openSettings(using: controller) }
                        .settingsButton(.secondary)
                case .unknown:
                    Button("Allow…") { permission.request(using: controller) }
                        .settingsButton(.primary)
                }
            }
        }
        .accessibilityLabel("\(permission.title), \(label.lowercased())")
    }
}

private struct SecondaryInk: ViewModifier {
    @Environment(\.quillTheme) private var theme
    func body(content: Content) -> some View { content.foregroundStyle(theme.ink2) }
}
