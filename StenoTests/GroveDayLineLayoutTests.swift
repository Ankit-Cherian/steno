import Foundation
import StenoKit
import Testing
@testable import Steno

/// Where the day line puts each dictation: every one has a place, bars never overlap, and height
/// and spacing say something true on any day.
@Suite("Day line layout")
@MainActor
struct GroveDayLineLayoutTests {
    nonisolated private static let widths: [CGFloat] = [872, 1_032]

    private static func day(_ count: Int) -> [GroveDayLineEntry] {
        WindowSampleData.mixedDay(count: count).reversed().map(GroveDayLineEntry.init)
    }

    private static func entry(_ minute: Double, words: Int, split: Bool = false, from start: Date = Date(timeIntervalSinceReferenceDate: 0)) -> GroveDayLineEntry {
        GroveDayLineEntry(id: UUID(), time: start.addingTimeInterval(minute * 60), words: words,
                          text: Array(repeating: "word", count: words).joined(separator: " "), isSplit: split)
    }

    @Test("Every dictation has a place, in order, inside the line", arguments: [0, 1, 4, 21, 33, 60, 100, 300, 600, 1_000], widths)
    func everyDictationHasAPlace(count: Int, width: CGFloat) {
        let entries = Self.day(count), layout = GroveDayLineLayout(entries: entries, width: width)
        #expect(layout.items.count == count)
        #expect(layout.places.flatMap { Array($0) } == Array(0..<count), "every dictation is drawn once")
        #expect(layout.items.allSatisfy { $0.start >= 16 && $0.end <= width - 50 && $0.height > 0 && $0.height <= 1.0001 })
        #expect(zip(layout.items, layout.items.dropFirst()).allSatisfy { $0.end <= $1.start + 0.001 }, "two dictations overlap")
        for (index, item) in layout.items.enumerated() {
            #expect(layout.place(of: index).contains(index))
            #expect(layout.nearest(to: item.middle) == index)
        }
        // Side by side, bars keep a gap between them.
        let bars = layout.places.map { layout.items[$0.lowerBound].start...layout.items[$0.upperBound].end }
        for (a, b) in zip(bars, bars.dropFirst()) {
            let apart: CGFloat = (b.lowerBound + b.upperBound - a.lowerBound - a.upperBound) / 2
            #expect(apart > layout.barWidth, "two bars touch")
        }
    }

    @Test("Pointing finds the dictation drawn there, spread or not", arguments: [1, 4, 33, 300, 1_000])
    func pointingFindsTheDictation(count: Int) throws {
        let layout = GroveDayLineLayout(entries: Self.day(count), width: 1_032)
        for index in stride(from: 0, to: count, by: max(1, count / 40)) {
            let item = layout.items[index], lens = try #require(layout.lens(at: item.middle, amount: 1))
            #expect(abs(lens(item.middle) - item.middle) < 0.001, "the bar under the pointer moved")
            if count > 1 { #expect(lens(item.end) - lens(item.start) > item.end - item.start, "pointing gave it no room") }
            let drawn = layout.items.map { lens($0.start) }
            #expect(zip(drawn, drawn.dropFirst()).allSatisfy { $0 <= $1 }, "the spread changed the order")
            #expect(lens(layout.end) <= layout.end + 0.001 && lens(16) >= 8, "the spread left the line: \(lens(16))")
        }
    }

    @Test("At 300 the three longest are the three tallest, by a clear step")
    func longOnesStandOut() {
        let entries = Self.day(300), layout = GroveDayLineLayout(entries: entries, width: 1_032)
        let longest = Set(entries.indices.sorted { entries[$0].words > entries[$1].words }.prefix(3))
        let tallest = layout.items.indices.sorted { layout.items[$0].height > layout.items[$1].height }
        #expect(Set(tallest.prefix(3)) == longest)
        #expect(layout.items[tallest[2]].height > layout.items[tallest[3]].height + 0.1)
        #expect(layout.items[tallest[150]].height < 0.4, "ordinary dictations are not low")
    }

    @Test("At 1,000 a quick stretch is packed tighter than a slow one")
    func paceShows() {
        let layout = GroveDayLineLayout(entries: Self.day(1_000), width: 1_032)
        func each(_ block: Int) -> CGFloat {
            let first: Int = block * 20 + 1, last: Int = block * 20 + 18
            return (layout.items[last].end - layout.items[first].start) / 18
        }
        #expect(each(11) > each(12) * 2)
    }

    @Test("One very long dictation leaves the others readable")
    func oneLongDictation() {
        var entries = (0..<16).map { Self.entry(Double($0) * 5, words: 12) }
        entries[8] = Self.entry(40, words: 5_500)
        let layout = GroveDayLineLayout(entries: entries, width: 1_032)
        #expect(layout.items[0].height > 0.4)
        #expect(layout.items[8].end - layout.items[8].start < 400)
    }

    @Test("Only a dictation that didn't go in, or may not have, is broken", arguments: [
        (DictationDelivery.inserted, false), (.sent, false), (.pasteSent, false), (.noSpeech, false),
        (.copied, true), (.notPasted, true), (.unconfirmed, true), (.failed, true),
    ])
    func splitByDelivery(delivery: DictationDelivery, isSplit: Bool) {
        #expect(GroveDayLineEntry.isSplit(delivery) == isSplit)
    }

    @Test("No speech is one short whole bar")
    func noSpeech() {
        let layout = GroveDayLineLayout(entries: [Self.entry(0, words: 30), Self.entry(2, words: 0), Self.entry(4, words: 30)], width: 1_032)
        #expect(layout.items[1].bars.count == 1 && !layout.items[1].isSplit)
        #expect(layout.items[1].height < layout.items[0].height / 2)
    }

    @Test("On a full day one that didn't go in keeps a bar of its own")
    func splitsKeepTheirPlace() {
        let entries = (0..<1_000).map { (index: Int) -> GroveDayLineEntry in
            let words: Int = 4 + index % 40, split: Bool = index % 50 == 7
            return Self.entry(Double(index) * 0.8, words: words, split: split)
        }
        let layout = GroveDayLineLayout(entries: entries, width: 1_032)
        #expect(entries.indices.allSatisfy { !entries[$0].isSplit || layout.place(of: $0) == $0...$0 })
        // When there are too many for that, they share like the rest, and still fit.
        let splits = (0..<1_000).map { (index: Int) -> GroveDayLineEntry in
            let split: Bool = index % 5 == 0
            return Self.entry(Double(index) * 0.8, words: 9, split: split)
        }
        let many = GroveDayLineLayout(entries: splits, width: 1_032)
        #expect(many.end <= 1_032 - 50)
    }

    @Test("Everything in one hour, everything at one moment, and just after midnight")
    func unusualDays() throws {
        for entries in [(0..<44).map { Self.entry(Double($0) * 1.24, words: 9) },
                        (0..<500).map { _ in Self.entry(0, words: 9) },
                        [Self.entry(4, words: 9), Self.entry(6, words: 11), Self.entry(31, words: 14), Self.entry(49, words: 1)]] {
            let layout = GroveDayLineLayout(entries: entries, width: 872)
            #expect(layout.items.count == entries.count && layout.end <= 872 - 50)
            #expect(layout.items.allSatisfy { $0.start.isFinite && $0.end > $0.start })
        }
    }

    // MARK: Times

    @Test("Times name each run and round times, the first and the longest breaks before the rest")
    func times() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-24T09:02:00-05:00"))
        // 9:02 to 9:32 without a break, then one at 12:00 and one at 12:20.
        let entries = (0..<16).map { Self.entry(Double($0) * 2, words: 5, from: start) }
            + [Self.entry(178, words: 5, from: start), Self.entry(198, words: 5, from: start)]
        let marks = GroveDayLineLayout(entries: entries, width: 1_032).timeMarks(timeZone: zone)
        let minutes = marks.map { Int($0.date.timeIntervalSince(start) / 60) }
        #expect(minutes == [0, 178, 198, 13, 28], "\(minutes)")
    }

    @Test("Round times stay round across a change to or from daylight saving time", arguments: ["2026-03-08T00:58:00-05:00", "2026-11-01T00:28:00-04:00"])
    func daylightSaving(first: String) throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try #require(ISO8601DateFormatter().date(from: first))
        let entries = (0..<40).map { Self.entry(Double($0) * 5, words: 5, from: start) }
        let layout = GroveDayLineLayout(entries: entries, width: 1_032)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let round = layout.timeMarks(timeZone: zone).dropFirst()
        #expect(round.count >= 2 && round.allSatisfy { calendar.component(.minute, from: $0.date) == 0 })
        #expect(Set(round.map(\.date)).count == round.count)
    }
}
