import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// The Insights page as it is drawn from a usage file: the sentence, the facts, the apps and the
/// color of every day, in light and dark. The expected values were worked out apart from Steno's code.
@Suite("Insights as drawn", .serialized)
@MainActor
struct InsightsDrawnPageTests {
    struct Dictation: Sendable {
        let daysAgo: Int, words: Int, ms: Int, app: String
        init(_ daysAgo: Int, _ words: Int, _ ms: Int, _ app: String) { (self.daysAgo, self.words, self.ms, self.app) = (daysAgo, words, ms, app) }
    }

    struct Page: Sendable, CustomTestStringConvertible {
        let name: String
        let dictations: [Dictation]
        let range: String, opening: String, followUp: String
        let busiest: (day: DateComponents, words: String)
        let apps: [String]
        /// The color step of each day with dictations, by how many days ago it was.
        let steps: [Int: Int]
        /// What VoiceOver reads after the date for some days.
        let days: [Int: String]
        var testDescription: String { name }
    }

    private nonisolated static let mail = "com.apple.mail", notes = "com.apple.Notes", edit = "com.apple.TextEdit"
    private nonisolated static let heard = "All of it was heard and written on this Mac."

    nonisolated static let pages = [
        Page(name: "six months",
             dictations: [.init(0, 320, 120_000, mail), .init(0, 159, 61_000, notes), .init(1, 800, 320_000, mail), .init(2, 1_600, 640_000, mail),
                          .init(3, 400, 160_000, edit), .init(24, 1_200, 500_000, notes), .init(60, 90, 40_000, notes)],
             range: "December 1 to 24", opening: "3,279 words so far this month, about 1 hour of typing saved.",
             followUp: "You speak at 149 words a minute overall, and you’ve dictated 4 days in a row. \(heard)",
             busiest: (DateComponents(month: 12, day: 22), "1,600 words"),
             apps: ["Mail, 2,720 words, 60%", "Notes, 1,449 words, 32%", "TextEdit, 400 words, 9%"],
             steps: [0: 2, 1: 2, 2: 4, 3: 1, 24: 3, 60: 1],
             days: [0: "479 words, 3 minutes, 1 second, 2 dictations", 24: "1,200 words, 8 minutes, 20 seconds, 1 dictation", 10: "No dictations."]),
        Page(name: "nothing this month",
             dictations: [.init(30, 250, 100_000, mail), .init(31, 1_000, 400_000, notes)],
             range: "All time", opening: "1,250 words in all, about 23 minutes of typing saved.",
             followUp: "You speak at 150 words a minute. \(heard)",
             busiest: (DateComponents(month: 11, day: 23), "1,000 words"), apps: ["Notes, 1,000 words, 80%", "Mail, 250 words, 20%"],
             steps: [30: 1, 31: 4], days: [0: "No dictations.", 32: "No usage was recorded for this day."]),
        Page(name: "one dictation of one word",
             dictations: [.init(0, 1, 800, mail)],
             range: "December 1 to 24", opening: "1 word so far this month.", followUp: "You speak at 75 words a minute overall. \(heard)",
             busiest: (DateComponents(month: 12, day: 24), "1 word"), apps: ["Mail, 1 word, 100%"],
             steps: [0: 4], days: [0: "1 word, 1 second, 1 dictation", 1: "No usage was recorded for this day."]),
        Page(name: "very large totals",
             dictations: (0..<120).map { .init($0, 10_000_000, 2_000_000_000, [mail, mail, notes][$0 % 3]) } + [.init(200, 9_999_999, 2_678_400_000, edit)],
             range: "December 1 to 24", opening: "240,000,000 words so far this month, about 86,666 hours 40 minutes of typing saved.",
             followUp: "You speak at 299 words a minute overall, and you’ve dictated 120 days in a row. \(heard)",
             busiest: (DateComponents(month: 12, day: 24), "10,000,000 words"),
             apps: ["Mail, 800,000,000 words, 66%", "Notes, 400,000,000 words, 33%", "TextEdit, 9,999,999 words, <1%"],
             steps: Dictionary(uniqueKeysWithValues: (0..<120).map { ($0, 4) }),
             days: [119: "10,000,000 words, 555 hours, 33 minutes, 1 dictation", 120: "No dictations."]),
    ]

    private static let lightSteps: [UInt32] = [0xEEF5F0, 0xC4E6CF, 0x8FD0A8, 0x4FA374, 0x2A6B49]
    private static let darkSteps: [UInt32] = [0x232826, 0x1F4A33, 0x2E6E4A, 0x4C9E6F, 0x7FD3A0]

    /// A controller that reads a usage file holding `dictations`, written by the real ledger.
    static func controller(_ dictations: [Dictation], today: Date, in folder: URL) async throws -> DictationController {
        let usage = folder.appendingPathComponent("usage-analytics.json")
        let ledger = UsageAnalyticsStore(storageURL: usage)
        for one in dictations {
            let day = try #require(Calendar.current.date(byAdding: .day, value: -one.daysAgo, to: today))
            try await ledger.record(event: UsageEvent(
                id: UUID(), createdAt: Calendar.current.startOfDay(for: day).addingTimeInterval(10 * 3_600), appBundleID: one.app,
                rawWordCount: one.words, finalWordCount: one.words, durationMS: one.ms, durationQuality: .captureExact,
                cleanupChanges: .zero, cleanupQuality: .exact, insertionStatus: .inserted))
        }
        return makeTestDictationController(
            hotkey: TransitionHotkey(), historyStore: HistoryStore(storageURL: folder.appendingPathComponent("history.json")),
            usageAnalyticsStore: UsageAnalyticsStore(storageURL: usage), legacyHistoryURL: folder.appendingPathComponent("none.json"))
    }

    @Test("Every number, name and day on the page is the one in the usage file", arguments: pages, [ColorScheme.light, .dark])
    func pageMatchesTheFile(page: Page, scheme: ColorScheme) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("steno-drawn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calendar = Calendar.current
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))
        let controller = try await Self.controller(page.dictations, today: today, in: folder)
        defer { controller.teardown() }
        let knobs = TransitionKnobs()
        knobs.scheme = scheme
        let host = TransitionHost(size: CGSize(width: GroveRenderHarness.windowSize.width, height: 1_000), controller: controller, knobs: knobs) {
            GroveRenderHarness.window(.insights, controller: controller) { GroveInsightsView(clock: { today }) }
        }
        defer { host.close() }
        try #require(await host.settle { host.nodes().contains { $0.text == page.opening } }, "\(host.nodes().map(\.text))")
        await host.pump(.milliseconds(60))

        let texts = Set(host.nodes().map(\.text))
        for line in [page.range, page.followUp] + page.apps { #expect(texts.contains(line), "“\(line)” is not in \(texts)") }
        var busiest = page.busiest.day
        busiest.year = 2026
        let busiestDay = try #require(calendar.date(from: busiest)).formatted(.dateTime.weekday(.wide).month(.wide).day())
        #expect(texts.contains { $0.contains(busiestDay) && $0.contains(page.busiest.words) }, "busiest day: \(texts)")

        // Every day is there once, in order, and drawn in the color its words call for.
        let first = try #require(calendar.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        let count = try #require(calendar.dateComponents([.day], from: first, to: today).day) + 1
        let cells = InsightsTransitionTests.cells(host)
        try #require(cells.count == count)
        let image = try #require(host.bitmap()?.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(image.pixelsWide) / host.hosting.bounds.width
        let earliest = page.dictations.map(\.daysAgo).max() ?? 0
        var wrong: [String] = []
        for (index, cell) in cells.enumerated() {
            let daysAgo = count - 1 - index
            let day = try #require(calendar.date(byAdding: .day, value: index, to: first))
            let label = cell.accessibilityLabel() ?? ""
            #expect(InsightsTransitionTests.date(of: cell) == day)
            if let said = page.days[daysAgo] { #expect(label.contains(said), "\(label)") }
            let frame = host.hostingRect(fromScreen: cell.accessibilityFrame())
            // The image is in sRGB, so its numbers are read as they are.
            let drawn = image.colorAt(x: Int(frame.midX * scale), y: Int(frame.midY * scale))
            let steps = scheme == .dark ? Self.darkSteps : Self.lightSteps
            // A day before Steno kept counts has a color of its own.
            let expected = daysAgo > earliest ? (scheme == .dark ? 0x1F2221 : 0xF6F9F7) : steps[page.steps[daysAgo] ?? 0]
            let channels = [16, 8, 0].map { CGFloat((expected >> UInt32($0)) & 0xFF) / 255 }
            let actual = [drawn?.redComponent, drawn?.greenComponent, drawn?.blueComponent].map { $0 ?? -1 }
            if zip(channels, actual).contains(where: { abs($0 - $1) > 0.02 }) {
                wrong.append("\(label): \(actual.map { Int(($0 * 255).rounded()) }), not \(String(expected, radix: 16))")
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) of \(count) days in the wrong color: \(wrong.prefix(4))")
        let png = try #require(image.representation(using: .png, properties: [:]))
        try png.write(to: GroveRenderHarness.outputDirectory.appendingPathComponent(
            "insights-drawn-\(page.name.replacingOccurrences(of: " ", with: "-"))-\(scheme == .dark ? "dark" : "light").png"))
    }
}
