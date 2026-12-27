import AppKit
import SwiftUI
import Testing
@testable import Steno

/// Notes each save and lookup of its place instead of making it, so nothing reaches Steno's settings.
private final class NotingWindow: NSWindow {
    var saved: [String] = [], restored: [String] = []
    override func saveFrame(usingName name: NSWindow.FrameAutosaveName) { saved.append(name) }
    override func setFrameUsingName(_ name: NSWindow.FrameAutosaveName, force: Bool) -> Bool { restored.append(name); return false }
    override func setFrameUsingName(_ name: NSWindow.FrameAutosaveName) -> Bool { restored.append(name); return false }
}

/// A window in the Dock, or not, that only notes what is asked of it.
private final class DockedWindow: NSWindow {
    var isDocked = false
    var asked: [String] = []
    override var isMiniaturized: Bool { isDocked }
    override func deminiaturize(_ sender: Any?) { isDocked = false; asked.append("out of the Dock") }
    override func makeKeyAndOrderFront(_ sender: Any?) { asked.append("front") }
}

@Suite("Where Steno's windows open", .serialized)
@MainActor
struct WindowPlaceTests {
    @Test("Open Steno takes a minimized window out of the Dock", arguments: [true, false])
    func minimizedWindow(isMinimized: Bool) {
        let window = DockedWindow(contentRect: .zero, styleMask: [.titled, .miniaturizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isDocked = isMinimized
        SettingsRouter.bringForward(window)
        #expect(window.asked == (isMinimized ? ["out of the Dock", "front"] : ["front"]))
        window.close()
    }

    @Test("Steno's window keeps its place, and a copy with test data saves none", arguments: [true, false], ["", "main-AppWindow-1"])
    func movedWindow(keepsPlace: Bool, namedBySwiftUI: String) async throws {
        let window = NotingWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 1_200, height: 800),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.setFrameAutosaveName(""); window.contentView = nil; window.close() }
        if !namedBySwiftUI.isEmpty { window.setFrameAutosaveName(namedBySwiftUI) }
        window.contentView = NSHostingView(rootView: Color.clear.background(WindowConfigurator(savesWindowFrame: keepsPlace)))
        #expect(await eventuallyOnMain { window.titleVisibility == .hidden })

        let name = keepsPlace ? (namedBySwiftUI.isEmpty ? "StenoRedesignWindow" : namedBySwiftUI) : ""
        #expect(window.frameAutosaveName == name)
        window.saved = []
        window.setFrame(CGRect(x: -19_000, y: -19_000, width: 1_300, height: 900), display: false)
        if keepsPlace {
            _ = await eventuallyOnMain { !window.saved.isEmpty }
        } else {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(Set(window.saved) == (keepsPlace ? [name] : []))
    }

    /// The window SwiftUI made for this very process, from the same scene Steno's window is made from.
    @Test("The test app's own window has neither Steno's saved place nor one of its own")
    func hostedWindow() async throws {
        #expect(!SettingsRouter.keepsWindowPlaces)
        func appWindow() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true } }
        #expect(await eventuallyOnMain { appWindow() != nil })
        let window = try #require(appWindow())
        #expect(window.identifier?.rawValue.hasPrefix("main-copy") == true)
        #expect(await eventuallyOnMain { window.frameAutosaveName.isEmpty })

        // Only the copy's own key is read here, never Steno's.
        let key = "NSWindow Frame \(window.identifier?.rawValue ?? "")"
        let before = UserDefaults.standard.string(forKey: key)
        window.setFrame(window.frame.offsetBy(dx: 40, dy: 40), display: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(UserDefaults.standard.string(forKey: key) == before)
    }

    @Test("Steno's own windows keep the IDs their places are saved under")
    func sceneIDs() {
        #expect(SettingsRouter.sceneID("main", keepsPlace: true) == "main")
        #expect(SettingsRouter.sceneID("settings", keepsPlace: true) == "settings")
        #expect(SettingsRouter.mainWindowID == "main-copy" && SettingsRouter.windowID == "settings-copy")
    }
}
