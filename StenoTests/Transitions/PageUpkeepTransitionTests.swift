import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// What a page keeps up to date by itself while it stays open: the day, the calendar's keyboard
/// place, the text size and the level bars.
@Suite("Page upkeep", .serialized)
@MainActor
struct PageUpkeepTransitionTests {
    typealias F = TransitionFixtures

    @MainActor
    final class Clock { var now = Date() }

    private func midnight(_ clock: Clock) {
        clock.now = clock.now.addingTimeInterval(24 * 60 * 60)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    }

    private func title(_ date: Date) -> String { date.formatted(.dateTime.weekday(.wide).month(.wide).day()) }

    @Test("At midnight Today shows the new date and moves the old day's dictations out")
    func todayRollsOver() async throws {
        let clock = Clock()
        let latest = F.entry("Send the notes.")
        let controller = F.sampleController([latest, F.entry("Call the printer.", minutesAgo: 5)])
        let host = TransitionHost(controller: controller) {
            GroveRenderHarness.window(.today, controller: controller) { GroveTodayView(clock: { clock.now }) }
        }
        defer { host.close() }
        try #require(await host.settle { host.node(named: self.title(clock.now)) != nil }, "\(host.names())")
        #expect(host.node(named: "Open dictation") != nil)
        midnight(clock)
        #expect(await host.settle { host.node(named: self.title(clock.now)) != nil }, "\(host.names())")
        #expect(host.node(named: "Open dictation") == nil)
        #expect(host.nodes().contains { $0.text.hasPrefix("Nothing dictated yet today") }, "\(host.names())")
    }

    @Test("At midnight History's Today becomes Yesterday")
    func historyRollsOver() async throws {
        let clock = Clock()
        let controller = F.sampleController([F.entry("Send the notes.")])
        let host = TransitionHost(controller: controller) {
            GroveRenderHarness.window(.history, controller: controller) { GroveHistoryView(clock: { clock.now }) }
        }
        defer { host.close() }
        let headings = { host.nodes().filter { $0.role == "AXHeading" }.map(\.text) }
        try #require(await host.settle { headings().contains("Today") }, "\(headings())")
        midnight(clock)
        #expect(await host.settle { headings().contains("Yesterday") && !headings().contains("Today") }, "\(headings())")
    }

    @Test("At midnight Insights counts the new day, and the new month")
    func insightsRollsOver() async throws {
        let clock = Clock()
        clock.now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 21))!
        let words = "one two three four five"
        var entry = F.entry(words)
        entry.createdAt = clock.now.addingTimeInterval(-3_600)
        try await withDictation(entries: [entry]) { session, _ in
            let host = TransitionHost(controller: session.controller) {
                GroveRenderHarness.window(.insights, controller: session.controller) { GroveInsightsView(clock: { clock.now }) }
            }
            defer { host.close() }
            let headings = { host.nodes().filter { $0.role == "AXHeading" }.map(\.text) }
            let lastDay = { InsightsTransitionTests.cells(host).last.flatMap(InsightsTransitionTests.date(of:)) }
            try #require(await host.settle { headings().contains("December 1 to 31") }, "\(headings())")
            midnight(clock)
            #expect(await host.settle(timeout: .seconds(20)) { headings().contains("All time") }, "\(headings())")
            #expect(host.nodes().contains { $0.text.hasPrefix("5 words in all") }, "\(host.names())")
            #expect(lastDay() == Calendar.current.startOfDay(for: clock.now), "the calendar ends on \(String(describing: lastDay()))")
        }
    }

    @Test("After the Mac sleeps through midnight, Insights counts the day it wakes on", arguments: [1, 3])
    func insightsCatchesUpAfterSleep(days: Int) async throws {
        let clock = Clock()
        clock.now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 22))!
        var entry = F.entry("one two three four five")
        entry.createdAt = clock.now.addingTimeInterval(-3_600)
        try await withDictation(entries: [entry]) { session, _ in
            let host = TransitionHost(controller: session.controller) {
                GroveRenderHarness.window(.insights, controller: session.controller) { GroveInsightsView(clock: { clock.now }) }
            }
            defer { host.close() }
            let snapshot = { session.controller.usageAnalyticsSnapshot }
            let headings = { host.nodes().filter { $0.role == "AXHeading" }.map(\.text) }
            try #require(await host.settle { headings().contains("November 1 to 10") }, "\(headings())")
            #expect(snapshot().currentStreak == 1)
            // macOS posts this once on waking, however many midnights passed.
            clock.now = Calendar.current.date(byAdding: .day, value: days, to: clock.now)!
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            #expect(await host.settle(timeout: .seconds(20)) { headings().contains("November 1 to \(10 + days)") }, "\(headings())")
            #expect(snapshot().dailyUsage.last?.date == Calendar.current.startOfDay(for: clock.now))
            // The streak lasts until a whole day has gone by without a dictation.
            #expect(snapshot().currentStreak == (days == 1 ? 1 : 0))
        }
    }

    @Test("In another time zone Insights moves each dictation to the day it had there")
    func insightsFollowsTheTimeZone() async throws {
        let clock = Clock()
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        var losAngeles = newYork
        losAngeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        clock.now = newYork.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12))!
        var entry = F.entry("one two three four five")
        // 1 AM on the 10th in New York is 10 PM on the 9th in Los Angeles.
        entry.createdAt = newYork.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 1))!
        try await withDictation(entries: [entry]) { session, _ in
            var calendar = newYork
            let host = TransitionHost(controller: session.controller) {
                GroveRenderHarness.window(.insights, controller: session.controller) {
                    GroveInsightsView(clock: { clock.now }, calendar: { calendar })
                }
            }
            defer { host.close() }
            let dictationDay = { session.controller.usageAnalyticsSnapshot.dailyUsage.first { $0.sessionCount > 0 }?.date }
            try #require(await host.settle { dictationDay() == newYork.startOfDay(for: clock.now) })
            calendar = losAngeles
            NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
            let ninth = losAngeles.date(from: DateComponents(year: 2026, month: 11, day: 9))
            #expect(await host.settle(timeout: .seconds(20)) { dictationDay() == ninth }, "\(String(describing: dictationDay()))")
            #expect(session.controller.usageAnalyticsSnapshot.dailyUsage.last?.date == losAngeles.startOfDay(for: clock.now))
        }
    }

    @Test("The calendar shows which day the arrow keys will move from as soon as it has the keyboard")
    func calendarShowsItsPlace() async throws {
        let host = InsightsTransitionTests.host(F.sampleController())
        defer { host.close() }
        await host.settle { !InsightsTransitionTests.cells(host).isEmpty }
        let selected = { InsightsTransitionTests.cells(host).filter { $0.isAccessibilitySelected() }.compactMap(InsightsTransitionTests.date(of:)) }
        #expect(selected().isEmpty)
        let keys = try #require(host.views(GroveKeyView.self).first)
        host.window.makeFirstResponder(keys)
        #expect(await host.settle { selected().count == 1 }, "the calendar has the keyboard and shows no place")
        let start = try #require(selected().first)
        #expect(await host.settle { InsightsTransitionTests.chosenLine(host, for: start) != nil })
        await host.key(126)
        let before = try #require(Calendar.current.date(byAdding: .day, value: -1, to: start))
        #expect(await host.settle { InsightsTransitionTests.chosenLine(host, for: before) != nil })
    }

    @Test("Past either end the calendar stops at its first or last day")
    func calendarClamps() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = (0..<10).reversed().map { UsageCalendarDay(date: calendar.date(byAdding: .day, value: -$0, to: today)!, sessionCount: 1, wordCount: 1, durationMS: 1,
            estimatedDurationSessionCount: 0, unavailableDurationSessionCount: 0, isTracked: true, isActive: true, isInCurrentStreak: false) }
        func day(_ offset: Int) -> Date? {
            GroveDayGrid.day(nearest: calendar.date(byAdding: .day, value: offset, to: today)!, in: days, calendar: calendar)?.date
        }
        #expect(day(4) == today)
        #expect(day(-20) == days.first?.date)
        #expect(day(-3) == calendar.date(byAdding: .day, value: -3, to: today))
    }

    @Test("Pill buttons and keycaps grow with the text size")
    func pillsFollowTheTextSize() async throws {
        let knobs = TransitionKnobs()
        let host = TransitionHost(size: CGSize(width: 400, height: 200), controller: nil, knobs: knobs) {
            VStack {
                Button("Test Microphone") {}.buttonStyle(.grove())
                GroveKeycap("F18")
            }
        }
        defer { host.close() }
        let width = { (name: String) in host.node(named: name)?.screenFrame.width ?? 0 }
        try #require(await host.settle { width("Test Microphone") > 0 && width("F18") > 0 }, "\(host.names())")
        let button = width("Test Microphone"), keycap = width("F18")
        knobs.textSize = .xxxLarge
        #expect(await host.settle { width("Test Microphone") > button * 1.15 && width("F18") > keycap + 3 },
                "\(button) → \(width("Test Microphone")), \(keycap) → \(width("F18"))")
    }

    @Test("Under Reduce Motion the level bars keep their shape and show the level by how solid they are, at most ten times a second")
    func levelBarsHoldStill() {
        let bars = Steno.GroveBarsView(count: 5)
        bars.frame = CGRect(x: 0, y: 0, width: 24, height: 18)
        var now = 10.0
        bars.clock = { now }
        bars.layout()
        bars.setLevel(0.1)
        let quiet = bars.drawnHeights
        bars.setLevel(0.7)
        #expect(bars.drawnHeights != quiet && bars.drawnOpacity == 1)

        bars.reduceMotion = true
        bars.setLevel(0)
        let still = bars.drawnHeights, silent = bars.drawnOpacity
        bars.setLevel(0.7)
        #expect(bars.drawnOpacity == silent, "redrawn within a tenth of a second")
        now += 0.2
        bars.setLevel(0.7)
        #expect(bars.drawnHeights == still)
        #expect(bars.drawnOpacity > silent)
        bars.reduceMotion = false
        #expect(bars.drawnOpacity == 1)
    }

    @Test("The open dictation's focus ring in History is whole, sides included")
    func historyRingIsWhole() async throws {
        let entry = F.entry("Send the notes.")
        let controller = F.sampleController([entry, F.entry("Call the printer.", minutesAgo: 5)])
        let host = TransitionHost(controller: controller) {
            GroveRenderHarness.window(.history, controller: controller) { GroveHistoryView(initialSelectedEntryID: entry.id) }
        }
        defer { host.close() }
        try #require(await host.settle { host.node(identifier: "history.row.\(entry.id.uuidString)") != nil })
        let row = try #require(host.node(identifier: "history.row.\(entry.id.uuidString)"))
        let frame = host.hostingRect(fromScreen: row.screenFrame)
        let side = CGRect(x: frame.minX - 2, y: frame.midY - 4, width: 2, height: 8)
        let before = try #require(host.bitmap(of: side))
        host.window.makeKey()
        host.window.makeFirstResponder(try #require(host.views(GroveKeyView.self).first))
        #expect(await host.settle { host.bitmap(of: side).map { TransitionHost.difference(before, $0) > 0.02 } ?? false },
                "the ring's left side is not drawn")
    }

    @Test("Apps that are not installed are looked up once, not for every row drawn")
    func missingIconsAreRemembered() {
        let find = GroveAppIcons.findApplication
        defer { GroveAppIcons.findApplication = find }
        let bundleID = "com.example.missing-\(UUID().uuidString)"
        var lookups = 0
        GroveAppIcons.findApplication = { if $0 == bundleID { lookups += 1 }; return nil }
        for _ in 0..<5 { #expect(GroveAppIcons.image(for: bundleID) == nil) }
        #expect(lookups == 1)
    }

    @Test("A word that is no longer in the dictation closes Fix a Word and says why")
    func wordGone() async throws {
        let entry = F.entry("Send the notes to Dana.")
        let controller = F.sampleController([entry])
        let fix = FixWordState(entryID: entry.id, range: NSRange(location: 0, length: 5), word: "Bryan", replacement: "Brian")
        let host = TransitionHost(controller: controller) {
            GroveRenderHarness.window(.history, controller: controller) {
                GroveHistoryView(initialSelectedEntryID: entry.id, initialFix: fix)
            }
        }
        defer { host.close() }
        try #require(await host.settle { host.node(named: "Fix") != nil }, "\(host.names())")
        try await host.press("Fix")
        let reason = try #require(WordFixError.wordNotFound.errorDescription)
        #expect(await host.settle { host.nodes().contains { $0.text.contains(reason) } }, "\(host.names())")
        #expect(controller.recentEntries.first?.cleanText == entry.cleanText)
    }
}
