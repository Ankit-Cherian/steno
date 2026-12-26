import AppKit
import SwiftUI
import Testing
@testable import Steno
@testable import StenoKit

/// Draws the pictures in README.md and docs/guide.md from the app's own views and made-up sample
/// data. `scripts/draw-page-pictures.sh` runs this and writes them at full size. In an ordinary
/// test run each one is drawn small and nothing is written, so a change that breaks a picture shows.
@Suite("Pictures for the GitHub page", .serialized)
@MainActor
struct PagePictureTests {
    private let folder = ProcessInfo.processInfo.environment["STENO_PAGE_PICTURES"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    init() {
        guard folder != nil else { return }
        // Only in a run of its own, since every suite shares this lookup.
        GroveAppIcons.findApplication = { PictureSampleData.iconFile(for: $0) }
    }

    private var modes: [Bool] { folder == nil ? [false] : [false, true] }

    private func save(_ picture: NSBitmapImageRep, _ name: String, dark: Bool? = nil) throws {
        let name = name + (dark.map { $0 ? "-dark" : "-light" } ?? "")
        #expect(!Self.isBlank(picture), "\(name) drew nothing")
        guard let folder else { return }
        try #require(PictureCanvas.png(picture)).write(to: folder.appendingPathComponent(name + ".png"))
    }

    /// Whether every pixel looked at has the same color.
    static func isBlank(_ picture: NSBitmapImageRep) -> Bool {
        var colors = Set<[Int]>()
        for y in stride(from: 0, to: picture.pixelsHigh, by: max(1, picture.pixelsHigh / 60)) {
            for x in stride(from: 0, to: picture.pixelsWide, by: max(1, picture.pixelsWide / 60)) {
                var pixel = [0, 0, 0, 0]
                picture.getPixel(&pixel, atX: x, y: y)
                colors.insert(pixel)
            }
        }
        return colors.count < 4
    }

    @Test func sampleDataIsMadeUp() {
        #expect(!PictureSampleData.entries.isEmpty)
        #expect(PictureSampleData.entries.allSatisfy { $0.appBundleID.hasPrefix("com.example.") })
    }

    /// A desktop with Today open and the overlay above it, in the middle of a dictation.
    @Test func mainPicture() async throws {
        for dark in modes {
            try save(try await PictureScreens.desktop(dark: dark, scale: folder == nil ? 1 : 3), "main", dark: dark)
        }
    }

    @Test func windows() async throws {
        let scale: CGFloat = folder == nil ? 1 : 4
        let windows: [(name: String, window: PictureScreens.Window, height: CGFloat)] = [
            ("today", .today, 680), ("history", .history, 680), ("insights", .insights, 680),
            ("settings", .settings(.appearance), 560),
        ]
        for dark in modes {
            for item in windows {
                let size = CGSize(width: 960, height: item.height)
                let picture = try await PictureScreens.window(item.window, size: size, dark: dark, scale: scale)
                try save(PictureCanvas.compose(size, scale: scale) { $0.window(picture, at: .zero, dark: dark, lifted: false) }, item.name, dark: dark)
            }
        }
    }

    /// The overlay at its full width, at its narrowest and minimized, over a desktop.
    @Test func overlay() async throws {
        let scale: CGFloat = folder == nil ? 1 : 4
        let canvas = CGSize(width: 960, height: 370)
        let full = try await PictureScreens.overlay(saying: PictureSampleData.spoken, scale: scale)
        let small = try await PictureScreens.overlay(saying: PictureSampleData.spoken, size: OverlaySize(width: 0), scale: scale)
        let mini = try await PictureScreens.overlay(saying: PictureSampleData.spoken, size: OverlaySize(isMini: true), scale: scale)
        for dark in modes {
            try save(PictureCanvas.compose(canvas, scale: scale) { page in
                page.desktop(dark: dark, radius: 18)
                let gap: CGFloat = 36
                let top = ((canvas.height - full.body.height - gap - small.body.height) / 2).rounded()
                page.overlay(full, at: CGPoint(x: ((canvas.width - full.body.width) / 2).rounded(), y: top))
                // The smaller two side by side, their tops in line.
                let left = ((canvas.width - small.body.width - gap - mini.body.width) / 2).rounded()
                page.overlay(small, at: CGPoint(x: left, y: top + full.body.height + gap))
                page.overlay(mini, at: CGPoint(x: left + small.body.width + gap, y: top + full.body.height + gap))
            }, "overlay", dark: dark)
        }
    }

    @Test func captions() async throws {
        let scale: CGFloat = folder == nil ? 1 : 4
        let canvas = CGSize(width: 960, height: 260)
        let captions = try await PictureScreens.captions(saying: PictureSampleData.spokenSoFar, scale: scale)
        for dark in modes {
            try save(PictureCanvas.compose(canvas, scale: scale) { page in
                page.desktop(dark: dark, radius: 18)
                page.place(captions, at: CGPoint(x: ((canvas.width - captions.size.width) / 2).rounded(), y: ((canvas.height - captions.size.height) / 2).rounded()))
            }, "captions", dark: dark)
        }
    }

    /// One Today window in five strips, each in one of the colors.
    @Test func colors() async throws {
        let scale: CGFloat = folder == nil ? 1 : 4
        let size = CGSize(width: 960, height: 640), names: CGFloat = 48
        let strip = size.width / CGFloat(StenoColor.allCases.count)
        for dark in modes {
            var windows: [NSBitmapImageRep] = []
            for color in StenoColor.allCases {
                windows.append(try await PictureScreens.window(.todayListening, size: size, dark: dark, color: color, scale: scale))
            }
            let labels = try await PictureCanvas.picture(of: HStack(spacing: 0) {
                ForEach(StenoColor.allCases, id: \.self) { Text($0.rawValue.capitalized).frame(width: strip) }
            }.font(.system(size: 17, weight: .medium)), size: CGSize(width: size.width, height: names), dark: dark, scale: scale)
            try save(PictureCanvas.compose(CGSize(width: size.width, height: size.height + names), scale: scale) { page in
                for (index, window) in windows.enumerated() {
                    page.context.saveGState()
                    page.context.clip(to: page.flipped(CGRect(x: CGFloat(index) * strip, y: 0, width: strip, height: size.height)))
                    page.window(window, at: .zero, dark: dark, lifted: false)
                    page.context.restoreGState()
                }
                page.place(labels, at: CGPoint(x: 0, y: size.height))
            }, "colors", dark: dark)
        }
    }

    @Test func menuBar() async throws {
        let scale: CGFloat = folder == nil ? 1 : 6
        let panel = try await PictureScreens.menuPanel(scale: scale)
        let canvas = CGSize(width: 640, height: panel.size.height + 58)
        for dark in modes {
            let bar = try await PictureCanvas.picture(of: PictureScreens.MenuBar(isPressed: true), size: CGSize(width: canvas.width, height: 28), dark: dark, scale: scale)
            try save(PictureCanvas.compose(canvas, scale: scale) { page in
                page.desktop(dark: dark, radius: 18)
                page.menuBar(bar, dark: dark)
                page.window(panel, at: CGPoint(x: canvas.width - panel.size.width - 24, y: 34), dark: true, radius: 14)
            }, "menu-bar", dark: dark)
        }
    }

    /// What GitHub and other sites show beside a link to the page: 1280 × 640 pixels.
    @Test func sharePicture() async throws {
        let scale: CGFloat = folder == nil ? 1 : 2
        let canvas = CGSize(width: 640, height: 320)
        let overlay = try await PictureScreens.overlay(saying: PictureSampleData.spoken, scale: scale)
        let title = try await PictureCanvas.picture(of: PictureScreens.ShareTitle(), size: CGSize(width: canvas.width, height: 164), dark: false, scale: scale)
        try save(PictureCanvas.compose(canvas, scale: scale) { page in
            page.desktop(dark: false)
            page.place(title, at: CGPoint(x: 0, y: 14))
            page.overlay(overlay, at: CGPoint(x: ((canvas.width - overlay.body.width) / 2).rounded(), y: 182))
        }, "share")
    }
}
