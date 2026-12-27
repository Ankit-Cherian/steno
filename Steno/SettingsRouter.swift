import AppKit
import SwiftUI

/// Opens the Settings window from anywhere in the app, including AppKit callers such as the menu bar.
///
/// Settings is a `Window` scene so it can be opened from code on macOS 13. The scene's
/// `OpenWindowAction` is captured once from a view at launch and stored here.
@MainActor
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    static let windowID = sceneID("settings", keepsPlace: keepsWindowPlaces)
    /// The main window's scene ID, so the menu bar can reopen it after it was closed.
    static let mainWindowID = sceneID("main", keepsPlace: keepsWindowPlaces)

    /// Whether windows open where they were left. The test host and previews share Steno's saved
    /// settings, and must not move its windows.
    static let keepsWindowPlaces: Bool = {
        #if DEBUG
        !(IsolatedAppPreview.isTestHost || IsolatedAppPreview.isRequested || PipelineBenchmark.isRequested)
        #else
        true
        #endif
    }()

    /// SwiftUI saves a window's place under its scene ID and applies it before the app has the
    /// window, so a copy that must not have Steno's place needs another ID.
    static func sceneID(_ name: String, keepsPlace: Bool) -> String { keepsPlace ? name : "\(name)-copy" }

    /// The section the next opening should show. The Settings window clears it after reading.
    @Published var requestedSection: SettingsSection?

    private var openWindow: OpenWindowAction?

    func install(_ action: OpenWindowAction) {
        openWindow = action
    }

    func open(_ section: SettingsSection? = nil) {
        if let section {
            requestedSection = section
        }
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: Self.windowID)
    }

    #if DEBUG
    /// Opens Settings without bringing the app forward, for the performance tour.
    func openWithoutActivating(_ section: SettingsSection) {
        requestedSection = section
        openWindow?(id: Self.windowID)
    }

    /// Opens the main window without bringing the app forward, for the same reason.
    func openMainWindowWithoutActivating() { openWindow?(id: Self.mainWindowID) }
    #endif

    /// Brings the main window forward, opening it again if it was closed.
    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: Self.isMainWindow) {
            Self.bringForward(window)
        } else {
            openWindow?(id: Self.mainWindowID)
        }
    }

    /// Ordering a window front leaves it in the Dock when it is minimized.
    static func bringForward(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    private static func isMainWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.canBecomeMain else { return false }
        return window.identifier?.rawValue.hasPrefix(windowID) != true
    }
}
