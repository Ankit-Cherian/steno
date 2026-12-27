import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// The window with recordings waiting to be tried again. Pictures go to
/// `STENO_UI_RENDER_OUTPUT/grove`, named `kept-<look>`.
@Suite("Kept recordings in the window")
@MainActor
struct KeptRecordingRenderingTests {
    static let recordings = [(1_800_000, 0), (754_000, 41), (12_000, 95), (61_000, 130)].map { length, minutesAgo in
        KeptRecordingSummary(id: SessionID(), startedAt: Date(timeIntervalSince1970: 1_760_000_000 - Double(minutesAgo) * 60), durationMS: length)
    }

    struct Look: CustomTestStringConvertible {
        var color: StenoColor
        var variant: GroveRenderHarness.Variant
        var count = 1
        var tab = StenoTab.today
        var large = false
        var recording = false
        var testDescription: String { "\(color.rawValue)-\(variant.rawValue)-\(count)" + (tab == .today ? "" : "-\(tab)") + (large ? "-large-text-small-window" : "") + (recording ? "-while-recording" : "") }
    }

    nonisolated static let looks = [
        Look(color: .forest, variant: .light), Look(color: .forest, variant: .dark),
        Look(color: .plum, variant: .light, count: 4), Look(color: .plum, variant: .dark, count: 4),
        Look(color: .forest, variant: .light, count: 2, tab: .history),
        Look(color: .forest, variant: .light, recording: true), Look(color: .plum, variant: .dark, recording: true),
        Look(color: .forest, variant: .light, large: true), Look(color: .plum, variant: .dark, large: true),
    ]

    @Test("Every look draws", arguments: looks)
    func window(look: Look) async throws {
        let controller = GroveRenderHarness.sampleController(look.variant)
        controller.preferences.appearance.color = look.color
        controller.stageIsolatedPreviewKeptRecordings(Array(Self.recordings.prefix(look.count)))
        if look.recording { controller.stageIsolatedPreviewLifecycle(.recordingHandsFree) }
        try await GroveRenderHarness.write(
            ContentView(initialTab: look.tab), controller: controller, variant: look.variant,
            size: look.large ? GroveRenderHarness.minimumSize : GroveRenderHarness.windowSize,
            textSize: look.large ? .xxxLarge : .large, name: "kept-\(look.testDescription)")
    }

    /// Four recordings make Today long enough to scroll, and a bar that is always shown then takes room
    /// from the page. With one, the page fits. A floating bar takes no room either.
    @Test("The strips' edges line up with the page's, whether or not a scroll bar takes room", arguments: [4, 1])
    func edges(count: Int) async throws {
        let controller = GroveRenderHarness.sampleController(.dark)
        controller.stageIsolatedPreviewKeptRecordings(Array(Self.recordings.prefix(count)))
        let size = GroveRenderHarness.windowSize
        let data = try await GroveRenderHarness.render(ContentView(initialTab: .today), controller: controller, variant: .dark, size: size)
        try data.write(to: GroveRenderHarness.outputDirectory.appendingPathComponent("strips-page-\(count == 4 ? "scrolls" : "fits").png"))
        let picture = try #require(NSBitmapImageRep(data: data))
        let scale = CGFloat(picture.pixelsWide) / size.width
        /// Where the first shape on a line begins and the last one ends, leaving out the bar itself.
        func span(atY y: CGFloat) throws -> ClosedRange<CGFloat> {
            func light(_ x: Int) -> CGFloat {
                picture.colorAt(x: x, y: Int(y * scale))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
            }
            let ground = light(Int(10 * scale)), columns = Int(16 * scale)..<Int((size.width - 20) * scale)
            let first = try #require(columns.first { abs(light($0) - ground) > 0.06 })
            let last = try #require(columns.last { abs(light($0) - ground) > 0.06 })
            return CGFloat(first) / scale...CGFloat(last) / scale
        }
        // The middle of the first strip, and of the Dictate plate under the last. Three strips show at most.
        let strip = try span(atY: 93), plate = try span(atY: count == 4 ? 295 : 170)
        #expect(abs(strip.lowerBound - plate.lowerBound) <= 1.5, "\(strip) and \(plate)")
        #expect(abs(strip.upperBound - plate.upperBound) <= 1.5, "\(strip) and \(plate)")
    }

    /// The same rule with a bar of a fixed width beside the page, so it doesn't depend on how this Mac shows scroll bars.
    @Test("The strips leave out the width that a scroll bar takes from the page")
    func besideAScrollBar() async throws {
        final class Seen { var width: CGFloat = 0 }
        let seen = Seen(), bar: CGFloat = 15, size = NSSize(width: 700, height: 300)
        let strips = Color.clear.frame(height: 20).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { seen.width = $0 }
        let page = HStack(spacing: 0) {
            Color.clear.groveColumn(.resolve(scheme: .light, increaseContrast: false), fillsHeight: true)
            Color.clear.frame(width: bar)
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: page.modifier(GroveStripsAbovePage(strips: strips)))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(await eventuallyOnMain { seen.width == size.width - bar }, "The strips are \(seen.width) wide")
    }
}
