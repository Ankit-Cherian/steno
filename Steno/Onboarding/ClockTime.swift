import Foundation

/// The time of a dictation, written the way the Mac's clock is set: "2:33 PM" or "14:33".
enum ClockTime {
    /// Made once. Formatting with it reuses the system's formatter, so a list can ask for a time in
    /// every row.
    private static let style = Date.FormatStyle.dateTime.hour().minute()

    static func string(_ date: Date) -> String { date.formatted(style) }

    /// The same for a given region and time zone.
    static func string(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        var style = Self.style
        style.locale = locale
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// As wide as any time gets, for a column of them.
    static var widest: String { string(Date(timeIntervalSince1970: 82_680), locale: .autoupdatingCurrent, timeZone: .gmt) }
}
