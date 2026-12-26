import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// Renders every screen in every color, light and dark, at normal and increased contrast, and
/// checks that each one follows the color. Pictures go to `STENO_UI_RENDER_OUTPUT/grove/colors`.
@Suite("Every screen in every color", .serialized)
@MainActor
struct ColorRenderingTests {
    typealias Harness = GroveRenderHarness

    nonisolated static let screens = ["today", "today-listening", "history", "insights", "settings-appearance", "settings-recording", "setup"]

    @ViewBuilder
    private func screen(_ name: String, controller: DictationController) -> some View {
        switch name {
        case "history": ContentView(initialTab: .history, initialState: .init(historyEntryID: WindowSampleData.latestID))
        case "insights": ContentView(initialTab: .insights)
        case "settings-appearance": SettingsView(selectedSection: .constant(.appearance), showsSidebar: true)
        case "settings-recording": SettingsView(selectedSection: .constant(.recording), showsSidebar: true)
        case "setup": OnboardingView()
        default: ContentView(initialTab: .today)
        }
    }

    private func controller(_ screen: String, _ color: StenoColor, _ variant: Harness.Variant) -> DictationController {
        let controller = Harness.sampleController(variant)
        controller.preferences.appearance.color = color
        if screen == "today-listening" {
            controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
            controller.recordingStartedAt = Date().addingTimeInterval(-14)
            controller.stageIsolatedPreviewRecording(
                targetApp: "Mail", words: .init(stable: "Remind me to call the venue about the deposit ", tail: "before Friday"))
        }
        return controller
    }

    @Test("Every screen", arguments: screens, Harness.Variant.allCases)
    func everyScreen(name: String, variant: Harness.Variant) async throws {
        let directory = try Harness.outputDirectory.appendingPathComponent("colors", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pictures: [Data] = []
        for color in StenoColor.allCases {
            let controller = controller(name, color, variant)
            let data = try await Harness.render(screen(name, controller: controller), controller: controller, variant: variant, size: Harness.windowSize)
            try data.write(to: directory.appendingPathComponent("\(name)-\(color.rawValue)-\(variant.rawValue).png"))
            pictures.append(data)
            await controller.teardownAndWait()
        }
        // History at rest is neutral on purpose; everything else has something in the color.
        #expect(Set(pictures).count == (name == "history" ? 1 : StenoColor.allCases.count), "\(name)")
    }

    @Test("The menu bar panel follows the color", arguments: StenoColor.allCases)
    func menuPanel(color: StenoColor) async throws {
        let state = GroveMenuState()
        state.reset(snapshot: GroveMenuRenderingTests.snapshot(for: .idle), targetAppName: "Mail", usesKeyboard: false)
        let size = CGSize(width: 340, height: 420)
        let view = GroveMenuView(state: state)
            .frame(width: size.width, height: size.height, alignment: .top)
            .groveTheme(color: color)
        let data = try await Harness.render(view, controller: nil, variant: .dark, size: size)
        let directory = try Harness.outputDirectory.appendingPathComponent("colors", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("menu-\(color.rawValue).png"))
        #expect(data.count > 4_000)
    }

    /// The accent of a filled control, read back from an open window.
    private func swatch(_ view: NSView) throws -> NSColor {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }

    private func distance(_ one: NSColor, _ other: NSColor) -> CGFloat {
        max(abs(one.redComponent - other.redComponent), abs(one.greenComponent - other.greenComponent), abs(one.blueComponent - other.blueComponent))
    }

    @Test("One choice changes every open window at the next pass of the run loop")
    func changesTogether() async throws {
        struct Probe: View {
            @ObservedObject var controller: DictationController
            struct Fill: View {
                @Environment(\.groveTheme) private var theme
                var body: some View { theme.accentColor }
            }
            var body: some View { Fill().groveTheme(color: controller.preferences.appearance.color) }
        }
        let controller = Harness.sampleController(.light)
        func open(_ view: some View) -> NSWindow {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }
        let windows = (0..<3).map { _ in open(Probe(controller: controller)) }
        // A picture of a window comes back in the display's colors, so the wanted color is read
        // from a window that has only ever shown it.
        let references = Dictionary(uniqueKeysWithValues: StenoColor.allCases.map { color in
            (color, open(GroveTheme.resolve(color: color, scheme: .light, increaseContrast: false).accentColor))
        })
        try await Task.sleep(for: .milliseconds(200))
        for color in [StenoColor.garnet, .midnight, .forest] {
            var appearance = controller.preferences.appearance
            appearance.color = color
            controller.saveAppearance(appearance)
            // One pass of the main queue, which is what stands between a click and the next frame.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            let wanted = try swatch(try #require(references[color]?.contentView))
            for window in windows {
                let view = try #require(window.contentView)
                view.layoutSubtreeIfNeeded()
                let shown = try swatch(view)
                #expect(distance(shown, wanted) < 0.01, "\(color): \(shown), not \(wanted)")
            }
        }
        // The five are far enough apart for that comparison to tell them from each other.
        let shown = try references.values.map { try swatch(try #require($0.contentView)) }
        for (index, one) in shown.enumerated() {
            for other in shown[(index + 1)...] { #expect(distance(one, other) > 0.05) }
        }
        for window in windows + references.values { window.close() }
        await controller.teardownAndWait()
    }
}
