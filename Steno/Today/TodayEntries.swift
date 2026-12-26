import StenoKit
import SwiftUI

/// Which dictations Today lists.
enum TodayEntries {
    /// Every dictation from today, newest first.
    static func todays(_ entries: [TranscriptEntry], now: Date = Date(), calendar: Calendar = .current) -> [TranscriptEntry] {
        let test = isToday(now: now, calendar: calendar)
        return entries.filter { test($0.createdAt) }.newestFirst()
    }

    /// How many dictations History keeps.
    static let saved = 1_000

    /// Whether today's oldest dictations are gone from History, which keeps only its newest.
    /// `counted` is how many Insights counted today: exactly 1,000 today are all still here.
    static func olderAreMissing(shown: Int, saved: Int, counted: Int) -> Bool {
        shown > 0 && shown == saved && counted > Self.saved
    }

    /// A same-day test that asks the calendar about the day once, instead of once per dictation.
    private static func isToday(now: Date, calendar: Calendar) -> (Date) -> Bool {
        if let day = calendar.dateInterval(of: .day, for: now) {
            return { $0 >= day.start && $0 < day.end }
        }
        return { calendar.isDate($0, inSameDayAs: now) }
    }
}

extension [TranscriptEntry] {
    /// By the time each was spoken. Saved dictations are in the order they finished, and a recording
    /// that was kept and transcribed later finishes after newer ones. Equal times keep their order.
    func newestFirst() -> [TranscriptEntry] {
        guard zip(self, dropFirst()).contains(where: { $0.createdAt < $1.createdAt }) else { return self }
        return enumerated()
            .sorted { ($0.element.createdAt, $1.offset) > ($1.element.createdAt, $0.offset) }
            .map(\.element)
    }
}

extension UsageAnalyticsSnapshot {
    /// How many dictations Insights counted on `day`.
    func sessions(on day: Date, calendar: Calendar = .current) -> Int {
        dailyUsage.last { calendar.isDate($0.date, inSameDayAs: day) }?.sessionCount ?? 0
    }
}
