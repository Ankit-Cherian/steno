import AppKit
import SwiftUI
import Testing
@testable import Steno
@testable import StenoKit

@Suite("Times of dictations")
@MainActor
struct ClockTimeTests {
    private static let afternoon = Date(timeIntervalSince1970: 1_791_210_780) // 14:33 UTC

    private static func time(_ date: Date, in locale: Locale) -> String {
        ClockTime.string(date, locale: locale, timeZone: .gmt).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    @Test("A time follows a 12-hour or a 24-hour clock")
    func bothClocks() {
        #expect(Self.time(Self.afternoon, in: Locale(identifier: "en_US")) == "2:33 PM")
        #expect(Self.time(Self.afternoon, in: Locale(identifier: "en_GB")) == "14:33")
        // The clock chosen in System Settings wins over the region's own.
        #expect(Self.time(Self.afternoon, in: Locale(identifier: "en_US@hours=h23")) == "14:33")
        #expect(Self.time(Self.afternoon, in: Locale(identifier: "en_GB@hours=h12")).lowercased() == "2:33 pm")
        #expect(Self.time(Date(timeIntervalSince1970: 0), in: Locale(identifier: "en_US")) == "12:00 AM")
        #expect(Self.time(Date(timeIntervalSince1970: 0), in: Locale(identifier: "en_GB")) == "00:00")
    }

    @Test("History and the menu bar panel write a time as Today's line does")
    func sameAsToday() {
        #expect(ClockTime.string(Self.afternoon) == GroveDayLine.timeText(Self.afternoon))
        #expect(GroveEntryMeta.whenText(Self.entry(), showsDay: false) == GroveDayLine.timeText(Self.afternoon))
    }

    @Test("A thousand times are quick to write")
    func manyRows() {
        _ = ClockTime.string(Self.afternoon)
        let start = ContinuousClock.now
        for minute in 0..<1_000 { _ = ClockTime.string(Self.afternoon.addingTimeInterval(Double(minute) * 60)) }
        let taken = ContinuousClock.now - start
        #expect(taken < .milliseconds(200))
    }

    @Test("The longest time and any result fit under a dictation in History's list, at every text size",
          arguments: ["10:58\u{202F}PM", "22:58"])
    func fitsHistoryRow(time: String) {
        // The list, less the room beside its rows and inside them.
        let room = GroveMetrics.historyListWidth - 2 * (GroveMetrics.panelInset - 10) - 2 * 10
        let unconfirmed = Self.entry(.failed, outcome: "unconfirmed")
        #expect(unconfirmed.delivery == .unconfirmed)
        let reasons = ["secureField", "fieldChanged", "appChanged", "appNotResponding", "accessibilityOff", "noTextField", "clipboardChanged"]
        for entry in [Self.entry(), Self.entry(.failed), unconfirmed] + reasons.map({ Self.entry(.copiedOnly, reason: $0) }) {
            for size in DynamicTypeSize.allCases where size >= .large {
                let line = NSHostingController(rootView: GroveEntryMeta(entry: entry, when: time).environment(\.dynamicTypeSize, size))
                let width = line.sizeThatFits(in: CGSize(width: room, height: 100)).width
                #expect(width <= room, "\(GroveRules.chips(for: entry).map(\.text)) at \(size) is \(width) wide, in \(room)")
            }
        }
    }

    @Test("A result is written in full where there is room")
    func fullResultWithRoom() {
        let entry = Self.entry(.copiedOnly, reason: "appChanged", fixed: false)
        let line = NSHostingController(rootView: GroveEntryMeta(entry: entry, when: "10:58\u{202F}PM"))
        let narrow = line.sizeThatFits(in: CGSize(width: 180, height: 100)).width
        // Only the app's name gives way here.
        let row = line.sizeThatFits(in: CGSize(width: 264, height: 100)).width
        #expect(narrow <= 180 && row > 220, "\(narrow), \(row)")
    }

    private static func entry(_ status: InsertionStatus = .inserted, reason: String? = nil, outcome: String? = nil,
                              fixed: Bool = true) -> TranscriptEntry {
        TranscriptEntry(createdAt: afternoon, appBundleID: "com.example.letters", rawText: "a", cleanText: "a", durationMS: 1, audioURL: nil,
                        insertionStatus: status, record: DictationRecord(outcome: outcome, copyReason: reason),
                        fixes: fixed ? [WordFix(original: "a", replacement: "b", occurrence: 0, appliesToFuture: false, date: afternoon)] : nil)
    }
}
