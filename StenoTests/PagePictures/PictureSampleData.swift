import AppKit
import StenoKit
@testable import Steno

/// The made-up day, apps and usage in the README's pictures. Nothing here comes from anyone's
/// History, and every app is invented, so no picture shows another company's name or icon.
@MainActor
enum PictureSampleData {
    enum App: String, CaseIterable {
        case letters = "Letters", notebook = "Notebook", documents = "Documents", chat = "Team Chat"

        /// The app's name is the last part of its identifier, which is what Steno shows for an app
        /// it can't find.
        var bundleID: String { "com.example.\(rawValue)" }

        fileprivate var colors: (UInt32, UInt32) {
            switch self {
            case .letters: (0x5B8DEF, 0x2F5FC4)
            case .notebook: (0xF2B84B, 0xD98A1F)
            case .documents: (0x8A7BE0, 0x5A49B8)
            case .chat: (0x4DB6A0, 0x23806D)
            }
        }
    }

    /// Thursday, December 17, 2026, 2:41 in the afternoon, on every Mac that draws this.
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 14, minute: 41)) ?? Date()

    static let spoken = "Let’s move the planning meeting to Friday at ten. I’d like the first half for the budget and the second half for questions, so please keep your update to five minutes."
    /// Enough of it to fill two lines of captions.
    static let spokenSoFar = "Let’s move the planning meeting to Friday at ten. I’d like the first half for the budget"

    // MARK: Dictations

    private struct Line {
        let hour: Int, minute: Int
        let app: App
        let text: String
        var raw: String?
        var status = InsertionStatus.inserted
    }

    /// The day in order, so the line on Today has a morning, a lunch break and an afternoon.
    private static let day: [Line] = [
        Line(hour: 8, minute: 12, app: .letters, text: "Good morning, Dana. The revised floor plan is attached. The only change is the kitchen window, which moves twenty inches to the left."),
        Line(hour: 8, minute: 15, app: .letters, text: "Thanks, that works for me."),
        Line(hour: 8, minute: 31, app: .notebook, text: "Ask the printer whether they can hold the proof until Monday."),
        Line(hour: 8, minute: 34, app: .notebook, text: "Order more of the gray envelopes, the ones without a window."),
        Line(hour: 9, minute: 2, app: .documents, text: "The reading room opened in the spring of 1931, after two years of delays and one flood. The architect wanted daylight on every desk, so the windows run the full height of the north wall. Visitors still remark on how quiet it is. The thick cork floor does most of that work, and it has only been replaced once."),
        Line(hour: 9, minute: 6, app: .documents, text: "The second section should cover the restoration. Start with the ceiling, because that is where the leak was found, and explain why the plaster had to come down before anyone could see how far the damage went."),
        Line(hour: 9, minute: 11, app: .documents, text: "Add a short caption under each photograph with the year and the name of the photographer."),
        Line(hour: 9, minute: 20, app: .chat, text: "Running five minutes late. Please start without me."),
        Line(hour: 9, minute: 52, app: .chat, text: "The new sign looks great. Could we try it with a little more space above the name?"),
        Line(hour: 10, minute: 4, app: .letters, text: "Hi Marcus, yes, Tuesday afternoon is fine. I will bring the paint samples and the measurements for the hallway. If it rains, let’s meet inside by the front desk.",
             raw: "hi Marcus, yes, Tuesday afternoon is fine. I will bring the paint samples and the measurements for the hallway. If it rains, let’s meet inside by the front desk."),
        Line(hour: 10, minute: 7, app: .letters, text: "See you then."),
        Line(hour: 10, minute: 26, app: .notebook, text: "Three things for the budget: the lighting quote, the second coat of varnish, and whether we rent the scaffolding for one week or two."),
        Line(hour: 10, minute: 48, app: .documents, text: "Visitors enter through the garden gate, cross the courtyard, and find the reading room on their left. Guided tours leave from the courtyard at eleven and at three.", status: .copiedOnly),
        Line(hour: 11, minute: 15, app: .chat, text: "Does anyone have the key to the map cabinet?"),
        Line(hour: 11, minute: 18, app: .chat, text: "Found it, thank you."),
        Line(hour: 11, minute: 40, app: .letters, text: "Dear Ms. Okafor, thank you for the photographs. The one from the opening day is wonderful, and we would like to print it across a full page. Could you tell us how you would like to be credited?"),
        Line(hour: 13, minute: 5, app: .notebook, text: "Call the framer about the glass.", status: .failed),
        Line(hour: 13, minute: 22, app: .documents, text: "For the closing paragraph, return to the windows. On a clear winter afternoon the light reaches the far wall at about three o’clock, and for twenty minutes nobody needs a lamp. That is the picture I want people to leave with."),
        Line(hour: 13, minute: 27, app: .documents, text: "Move the paragraph about the cork floor to the end of the first section."),
        Line(hour: 13, minute: 58, app: .chat, text: "The proofs are back. Pages four and nine need another look."),
        Line(hour: 14, minute: 16, app: .notebook, text: "Remember to send Dana the list of plants for the courtyard: lavender, rosemary, and two olive trees in pots."),
        Line(hour: 14, minute: 33, app: .letters, text: "The tour on Saturday is full, but we have six places left on Sunday morning. Shall I hold two of them for you and your sister?",
             raw: "the tour on Saturday is full but we have six places left on Sunday morning. Shall I hold two of them for you and your sister"),
    ]

    private static let earlier: [(daysAgo: Int, Line)] = [
        (1, Line(hour: 16, minute: 47, app: .letters, text: "Thank you for the quick reply. I have passed your notes to the designer, and we should have a new draft by the end of the week.")),
        (1, Line(hour: 15, minute: 20, app: .notebook, text: "Measure the shelf above the door before ordering the brackets.")),
        (1, Line(hour: 11, minute: 2, app: .documents, text: "The garden was planted in 1934, and the two oldest trees are still standing beside the gate.")),
        (2, Line(hour: 17, minute: 5, app: .chat, text: "I will lock up tonight.")),
        (2, Line(hour: 10, minute: 36, app: .letters, text: "Could we move the delivery to the side entrance? The front steps are being repaired until Friday.")),
    ]

    private nonisolated static let pace = 135.0

    private static func entry(_ line: Line, daysAgo: Int, index: Int) -> TranscriptEntry {
        let calendar = Calendar.current
        let date = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        let at = calendar.date(bySettingHour: line.hour, minute: line.minute, second: 0, of: date) ?? date
        let seconds = max(2, Double(line.text.split(separator: " ").count) / pace * 60)
        let raw = line.raw ?? line.text
        var changes: [CleanupChangeRecord] = []
        if raw.last != line.text.last { changes.append(CleanupChangeRecord(kind: "added", before: nil, after: String(line.text.suffix(1)))) }
        return TranscriptEntry(
            id: UUID(uuidString: String(format: "6E0C2A40-0000-4000-A%03X-%012X", daysAgo, index)) ?? UUID(),
            createdAt: at, appBundleID: line.app.bundleID, rawText: raw, cleanText: line.text,
            durationMS: Int(seconds * 1_000), audioURL: nil, insertionStatus: line.status,
            record: DictationRecord(
                copyReason: line.status == .copiedOnly ? "appChanged" : nil,
                recordingMS: Int(seconds * 1_000), transcriptionMS: 1_520, cleanupMS: 20, insertionMS: 60,
                microphoneName: "MacBook Pro Microphone", modelName: "Small",
                insertionMethod: line.status == .inserted ? "accessibility" : nil, appName: line.app.rawValue, cleanupChanges: changes))
    }

    /// Newest first, as the app keeps them.
    static let entries: [TranscriptEntry] = day.enumerated().map { entry($1, daysAgo: 0, index: $0) }.reversed()
        + earlier.enumerated().map { entry($1.1, daysAgo: $1.daysAgo, index: $0) }

    static var today: ArraySlice<TranscriptEntry> { entries.prefix(day.count) }

    // MARK: Usage

    /// Six months of days that pick up over the autumn. Today's words are the ones on Today.
    static let usage: UsageAnalyticsSnapshot = {
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: now)
        func event(_ date: Date, _ bundleID: String, _ count: Int) -> UsageEvent {
            UsageEvent(id: UUID(), createdAt: date, appBundleID: bundleID, rawWordCount: count, finalWordCount: count,
                       durationMS: Int(Double(count) / pace * 60_000), durationQuality: .captureExact,
                       cleanupChanges: UsageCleanupBreakdown(punctuationChanges: 1), cleanupQuality: .exact, insertionStatus: .inserted)
        }
        var events = PictureSampleData.today.map { event($0.createdAt, $0.appBundleID, $0.wordCount) }
        for daysAgo in 1..<182 {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: midnight) else { continue }
            // The same uneven days every time.
            let uneven = Double((daysAgo * 7_919 + 31) % 101) / 100
            let weekend = calendar.isDateInWeekend(day)
            if weekend ? uneven < 0.62 : daysAgo > 23 && uneven < 0.09 { continue }
            let total = (weekend ? 160 : 420) + uneven * (weekend ? 260 : 900) * (1 - Double(daysAgo) / 300)
            for (index, share) in [0.41, 0.29, 0.18, 0.12].enumerated() {
                let app = [App.letters, .documents, .notebook, .chat][index]
                events.append(event(day.addingTimeInterval(Double(9 + index * 2) * 3_600), app.bundleID, Int(total * share)))
            }
        }
        let start = calendar.date(byAdding: .day, value: -200, to: midnight) ?? midnight
        return UsageAnalyticsCalculator.snapshot(events: events, coverage: [UsageCoverageInterval(start: start, end: nil)], now: now, calendar: calendar)
    }()

    // MARK: Icons

    /// Folders that carry the invented apps' icons, since the app asks the system for an icon by file.
    private static let iconFolder = FileManager.default.temporaryDirectory.appendingPathComponent("StenoPictureApps-\(ProcessInfo.processInfo.processIdentifier)")

    static func iconFile(for bundleID: String) -> URL? {
        guard let app = App.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        let url = iconFolder.appendingPathComponent(app.rawValue, isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.setIcon(icon(for: app), forFile: url.path)
        }
        return url
    }

    static func removeIcons() { try? FileManager.default.removeItem(at: iconFolder) }

    /// A plain mark on a colored tile.
    static func icon(for app: App) -> NSImage {
        let side: CGFloat = 512
        let image = NSImage(size: NSSize(width: side, height: side))
        let rep = PictureCanvas.bitmap(CGSize(width: side, height: side), scale: 1)
        PictureCanvas.draw(on: rep) { context in
            let tile = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 26, dy: 26)
            context.addPath(CGPath(roundedRect: tile, cornerWidth: 104, cornerHeight: 104, transform: nil))
            context.clip()
            PictureCanvas.gradient(context, [app.colors.0, app.colors.1], in: tile)
            context.setFillColor(.white)
            func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat = 30) {
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: 14, cornerHeight: 14, transform: nil))
                context.fillPath()
            }
            switch app {
            case .letters:
                context.addPath(CGPath(roundedRect: CGRect(x: 118, y: 160, width: 276, height: 192), cornerWidth: 26, cornerHeight: 26, transform: nil))
                context.fillPath()
                context.setStrokeColor(PictureCanvas.color(app.colors.1))
                context.setLineWidth(22)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.addLines(between: [CGPoint(x: 142, y: 326), CGPoint(x: 256, y: 238), CGPoint(x: 370, y: 326)])
                context.strokePath()
            case .notebook:
                for (index, width) in [230, 230, 150].enumerated() { bar(166, 310 - CGFloat(index) * 74, CGFloat(width)) }
                for index in 0..<3 { bar(112, 310 - CGFloat(index) * 74, 30) }
            case .documents:
                for (index, width) in [180, 270, 270, 210].enumerated() { bar(121, 340 - CGFloat(index) * 66, CGFloat(width)) }
            case .chat:
                context.addPath(CGPath(roundedRect: CGRect(x: 116, y: 190, width: 280, height: 176), cornerWidth: 62, cornerHeight: 62, transform: nil))
                context.addLines(between: [CGPoint(x: 172, y: 210), CGPoint(x: 160, y: 132), CGPoint(x: 252, y: 200)])
                context.fillPath()
            }
        }
        image.addRepresentation(rep)
        return image
    }

    // MARK: Controllers

    static func controller(dark: Bool, color: StenoColor = .forest) -> DictationController {
        let controller = IsolatedAppPreview.makeController(populated: false)
        controller.preferences.appearance.mode = dark ? .dark : .light
        controller.preferences.appearance.color = color
        controller.preferences.hotkeys.optionPressToTalkEnabled = true
        controller.preferences.hotkeys.handsFreeGlobalKeyCode = 79
        controller.preferences.dictation.showLiveTranscriptWhileRecording = true
        controller.preferences.recording.pasteLastShortcut = PasteLastShortcutChoices.candidates.first?.preferenceValue
        controller.recentEntries = entries
        controller.lastTranscript = entries[0].cleanText
        controller.usageAnalyticsSnapshot = usage
        return controller
    }
}
