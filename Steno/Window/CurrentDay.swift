import AppKit
import SwiftUI

/// Redraws a page that names days when the day changes: at midnight, after the clock is set, and
/// in another time zone. The page reads the date itself; `day` only has to be read in its body.
private struct CurrentDayObserver: ViewModifier {
    @Binding var day: Date
    let clock: () -> Date

    func body(content: Content) -> some View {
        content
            .environment(\.currentDay, day)
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in update() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: RunLoop.main)) { _ in update() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: RunLoop.main)) { _ in update() }
    }

    private func update() {
        let now = CurrentDay.start(of: clock())
        if day != now { day = now }
    }
}

enum CurrentDay {
    static func start(of date: Date) -> Date { Calendar.current.startOfDay(for: date) }
}

extension EnvironmentValues {
    /// The day it is, for a row that names another one.
    @Entry var currentDay: Date?
}

extension View {
    func followsCurrentDay(_ day: Binding<Date>, clock: @escaping () -> Date) -> some View {
        modifier(CurrentDayObserver(day: day, clock: clock))
    }
}
