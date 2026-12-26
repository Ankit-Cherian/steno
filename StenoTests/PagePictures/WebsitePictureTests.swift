import AppKit
import SwiftUI
import Testing
@testable import Steno
@testable import StenoKit

/// Draws a second set of the pictures for use on other pages: each window, the menu bar panel and
/// the overlay alone, on nothing and without a shadow, exactly as drawn.
/// `scripts/draw-page-pictures.sh --website` runs this and writes them. In an ordinary test run a
/// few are drawn small and nothing is written.
@Suite("Pictures for the website", .serialized)
@MainActor
struct WebsitePictureTests {
    private let folder = ProcessInfo.processInfo.environment["STENO_WEBSITE_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    init() {
        guard folder != nil else { return }
        // Only in a run of its own, since every suite shares this lookup.
        GroveAppIcons.findApplication = { PictureSampleData.iconFile(for: $0) }
    }

    private var modes: [Bool] { folder == nil ? [false] : [false, true] }
    private var colors: [StenoColor] { folder == nil ? [.forest] : StenoColor.allCases }

    /// Writes a picture, and a line about it for the list beside the pictures.
    private func save(_ picture: NSBitmapImageRep, _ name: String, _ note: String) throws {
        #expect(!PagePictureTests.isBlank(picture), "\(name) drew nothing")
        guard let folder else { return }
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
        let list = folder.appendingPathComponent("pictures.tsv")
        let before = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
        try (before + "\(name).png\t\(note)\n").write(to: list, atomically: true, encoding: .utf8)
    }

    @Test func windows() async throws {
        let scale: CGFloat = folder == nil ? 1 : 4
        let windows: [(name: String, note: String, window: PictureScreens.Window, height: CGFloat, inEveryColor: Bool)] = [
            ("today", "Today, ready", .today, 680, true),
            ("today-listening", "Today during a dictation", .todayListening, 680, true),
            ("history", "History", .history, 680, false),
            ("insights", "Insights", .insights, 680, false),
            ("settings-recording", "Settings, Recording", .settings(.recording), 680, false),
            ("settings-appearance", "Settings, Appearance", .settings(.appearance), 560, false),
        ]
        for item in windows {
            for color in item.inEveryColor ? colors : [.forest] {
                for dark in modes {
                    let size = CGSize(width: 960, height: item.height)
                    let picture = try await PictureScreens.window(item.window, size: size, dark: dark, color: color, scale: scale)
                    let page = PictureCanvas.compose(size, scale: scale) { $0.window(picture, at: .zero, dark: dark, lifted: false) }
                    try save(page, [item.name, item.inEveryColor ? color.rawValue : nil, dark ? "dark" : "light"].compactMap { $0 }.joined(separator: "-"),
                             item.note + (item.inEveryColor ? ", \(color.rawValue.capitalized)" : "") + (dark ? ", dark" : ", light"))
                }
            }
        }
    }

    /// The menu bar panel, the overlay and captions look the same in light and dark.
    @Test func menuBarPanel() async throws {
        let scale: CGFloat = folder == nil ? 1 : 8
        let panel = try await PictureScreens.menuPanel(scale: scale)
        try save(PictureCanvas.compose(panel.size, scale: scale) { $0.window(panel, at: .zero, dark: true, lifted: false, radius: 14) },
                 "menu-bar-panel", "Menu bar panel, the same in light and dark")
    }

    @Test func overlay() async throws {
        let scale: CGFloat = folder == nil ? 1 : 8
        let long = PictureSampleData.spoken + " If you can’t make it, send me two lines before noon and I’ll read them out. We’ll finish by eleven so everyone can catch the early train, and Dana will send the notes on Monday."
        let states: [(name: String, note: String, seconds: Int, text: String, size: OverlaySize)] = [
            ("one-line", "The overlay with one line of words", 3, "Let’s move the planning meeting", OverlaySize()),
            ("full", "The overlay full of words", 24, long, OverlaySize()),
            ("small", "The overlay at its narrowest, with three lines", 14, PictureSampleData.spoken, OverlaySize(width: 0)),
            ("mini", "The overlay minimized, which is also how it looks without words", 14, PictureSampleData.spoken, OverlaySize(isMini: true)),
        ]
        for item in states {
            for color in colors {
                let overlay = try await PictureScreens.overlay(.listening(handsFree: true, elapsedSeconds: item.seconds), saying: item.text, size: item.size, color: color, scale: scale)
                try save(overlay.alone(scale: scale), "pill-\(item.name)-\(color.rawValue)", "\(item.note), \(color.rawValue.capitalized)")
            }
        }
        // Gray whatever the color is.
        let problem = try await PictureScreens.overlay(.result(.transcriptionFailed(recordingKept: true), showsWords: true), scale: scale)
        try save(problem.alone(scale: scale), "pill-problem", "The overlay with a problem, the same in every color")
    }

    @Test func captions() async throws {
        let captions = try await PictureScreens.captions(saying: PictureSampleData.spokenSoFar, scale: folder == nil ? 1 : 4)
        try save(captions, "captions", "Captions, the same in light and dark")
    }

    @Test func desktop() async throws {
        for dark in modes {
            try save(try await PictureScreens.desktop(dark: dark, scale: folder == nil ? 1 : 3), "desktop-\(dark ? "dark" : "light")",
                     "The finished desktop scene" + (dark ? ", dark" : ", light"))
        }
    }
}
