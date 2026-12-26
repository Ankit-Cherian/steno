import StenoKit
import SwiftUI

/// A dictation row that is one button: hover tints it, keyboard focus rings only this row.
struct GroveRowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 12
    /// The row is the one open beside the list: a neutral fill, no bold and no accent.
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        Rendered(configuration: configuration, cornerRadius: cornerRadius, isSelected: isSelected)
    }

    private struct Rendered: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let isSelected: Bool
        @Environment(\.groveTheme) private var theme
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(isSelected ? theme.rowSelectionColor : (configuration.isPressed ? theme.rowPressed : theme.ink.opacity(isHovered ? 0.04 : 0)).color)
                )
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onHover { isHovered = $0 }
        }
    }
}

/// The line under a dictation: the app's icon, "Mail · 10:24 AM", and any exception as a coloured
/// word. "Inserted" is the normal case and is not said.
struct GroveEntryMeta: View {
    let entry: TranscriptEntry
    var size: CGFloat = 11
    var iconSize: CGFloat = 12
    /// Names the day before the time for a dictation that is not from today: a list groups by
    /// day, but a reader beside it does not.
    var showsDay = false
    /// Said in place of the time.
    var when: String?
    @Environment(\.groveTheme) private var theme
    @Environment(\.currentDay) private var currentDay

    var body: some View {
        let chips = GroveRules.chips(for: entry).filter { $0.tone != .ok }
        let time = when ?? Self.whenText(entry, showsDay: showsDay, now: currentDay ?? Date())
        // In a narrow list with large text, "Copied" stands for "Copied · App changed".
        if chips.contains(where: { Self.tightText($0) != $0.text }) {
            ViewThatFits(in: .horizontal) {
                line(time, chips.map { ($0, $0.text) })
                line(time, chips.map { ($0, Self.tightText($0)) })
            }
        } else {
            line(time, chips.map { ($0, $0.text) })
        }
    }

    private static func tightText(_ chip: GroveEntryChip) -> String {
        chip.text == DictationDelivery.unconfirmed.title ? "Unconfirmed" : chip.shortText
    }

    private func line(_ time: String, _ chips: [(chip: GroveEntryChip, text: String)]) -> some View {
        HStack(spacing: 5) {
            GroveAppIcon(bundleID: entry.appBundleID, size: iconSize)
            // Only the app's name gives way in a narrow row: the time and the exceptions are what
            // tell dictations apart, and the reader beside the list names the app in full.
            HStack(spacing: 0) {
                Text(AppNames.name(for: entry))
                    .lineLimit(1)
                    // The room it needs before an exception is shortened: a few letters.
                    .frame(idealWidth: 28, alignment: .leading)
                Text(" · \(time)")
                    .fixedSize()
                    .monospacedDigit()
                // The same " · " joins every part, so an exception sits as close as the time does.
                ForEach(chips, id: \.chip.id) { chip, text in
                    Text(" · \(text)")
                        .groveFont(size, chip.tone == .caution ? .medium : .regular)
                        .foregroundStyle(chip.tone == .caution ? theme.cautionColor : theme.ink3Color)
                        .fixedSize()
                }
            }
            .groveFont(size)
            .foregroundStyle(theme.ink3Color)
        }
    }
}

extension GroveEntryMeta {
    /// "10:24 AM", or "Yesterday, 5:40 PM", "Oct 5, 10:24 AM" and, from another year, "Dec 31, 2025,
    /// 11:58 PM" when `showsDay`. A Mac set to 24-hour time says "17:40".
    static func whenText(_ entry: TranscriptEntry, showsDay: Bool, now: Date = Date(), calendar: Calendar = .current,
                         locale: Locale = .autoupdatingCurrent) -> String {
        let time = ClockTime.string(entry.createdAt, locale: locale, timeZone: calendar.timeZone)
        guard showsDay, !calendar.isDate(entry.createdAt, inSameDayAs: now) else { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(entry.createdAt, inSameDayAs: yesterday) {
            return "Yesterday, \(time)"
        }
        var day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if calendar.component(.year, from: entry.createdAt) != calendar.component(.year, from: now) { day = day.year() }
        day.locale = locale
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        return "\(entry.createdAt.formatted(day)), \(time)"
    }
}

/// A dictation in a list: the words first, then the meta line. No rule between rows. Today
/// shows it with two lines and opens History; History's list marks the open one, and "Around
/// then" shows it with one line.
struct GroveEarlierRow: View {
    let entry: TranscriptEntry
    var lines = 2
    var isSelected = false
    /// The list has the keyboard: the selected row shows the ring.
    var showsFocus = false
    /// Whether Tab stops on the row. A list with its own arrow keys takes Tab once instead.
    var isTabStop = true
    var hint = "Opens it in History"
    var onOpen: () -> Void = {}
    @Environment(\.groveTheme) private var theme

    var body: some View {
        let app = AppNames.name(for: entry)
        let time = ClockTime.string(entry.createdAt)
        let chips = GroveRules.chips(for: entry)
        let preview = GrovePreviewText.make(entry.displayText)
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                Text(preview.isEmpty ? "No speech detected" : preview)
                    .groveFont(13)
                    .lineSpacing(2)
                    .lineLimit(lines)
                    .foregroundStyle(theme.inkColor)
                    .groveTextDirection(rightToLeft: GrovePreviewText.isRightToLeft(preview))
                GroveEntryMeta(entry: entry)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .modifier(RowStyle(isSelected: isSelected, isTabStop: isTabStop))
        .groveFocusRing(isSelected && showsFocus, cornerRadius: 8)
        .accessibilityElement(children: .ignore)
        // The preview, not the whole dictation: a row is passed through, and the reader has the rest.
        .accessibilityLabel("\(preview.isEmpty ? "No speech detected" : preview), \(app), \(time)"
                            + (chips.isEmpty ? "" : ", " + chips.map(\.text).joined(separator: ", ")))
        .accessibilityHint(hint)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        // The row is one combined element, which hides the button inside it, so it carries the
        // button's action itself. Without it VoiceOver's press does nothing.
        .accessibilityAction { onOpen() }
    }
}

/// A Tab stop with its own ring, or, in a list that draws the ring itself, no stop at all.
private struct RowStyle: ViewModifier {
    let isSelected: Bool
    let isTabStop: Bool

    func body(content: Content) -> some View {
        let look = GroveRowButtonStyle(cornerRadius: 8, isSelected: isSelected)
        if isTabStop {
            content.buttonStyle(GroveFocusedButtonStyle(look: look, cornerRadius: 8))
        } else {
            content.buttonStyle(look).focusable(false)
        }
    }
}

/// A row is redrawn only when something it shows changes, which is much less often than its
/// list is. The action is not compared: it only ever acts on the same dictation.
extension GroveEarlierRow: @preconcurrency Equatable {
    static func == (a: GroveEarlierRow, b: GroveEarlierRow) -> Bool {
        let x = a.entry, y = b.entry
        return a.lines == b.lines && a.isSelected == b.isSelected && a.showsFocus == b.showsFocus && a.hint == b.hint
            && a.isTabStop == b.isTabStop
            && x.id == y.id && x.createdAt == y.createdAt && x.appBundleID == y.appBundleID
            && x.delivery == y.delivery
            && x.cleanText == y.cleanText && x.rawText == y.rawText
            && x.record?.appName == y.record?.appName && x.record?.copyReason == y.record?.copyReason
            && (x.fixes ?? []).isEmpty == (y.fixes ?? []).isEmpty
    }
}

/// A borderless text action: secondary ink, a soft fill on hover.
struct GroveTextButtonStyle: ButtonStyle {
    var size: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        Rendered(configuration: configuration, size: size)
    }

    private struct Rendered: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        @Environment(\.groveTheme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityShowButtonShapes) private var showShapes
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            configuration.label
                .groveFont(size)
                .foregroundStyle(isHovered ? theme.inkColor : theme.ink2Color)
                .padding(.horizontal, 8)
                .frame(minHeight: size * 2)
                .background(shape.fill(theme.ink.opacity(configuration.isPressed ? 0.1 : isHovered || showShapes ? 0.06 : 0).color))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { isHovered = $0 }
        }
    }
}

extension PrimitiveButtonStyle where Self == GroveFocusedButtonStyle<GroveTextButtonStyle> {
    static var groveText: Self { groveText(size: 13) }
    static func groveText(size: CGFloat) -> Self { GroveFocusedButtonStyle(look: GroveTextButtonStyle(size: size), cornerRadius: 6) }
}

/// Dictation text sizes: large for a sentence or two, smaller as it grows.
enum GroveHero {
    static func size(for text: String) -> CGFloat {
        text.count <= 140 ? 22 : text.count <= 500 ? 17 : 15
    }

    /// Long dictations stop after this many lines until "Show all" is chosen.
    static func lineLimit(for text: String) -> Int? {
        text.count > 500 ? 12 : nil
    }
}

/// A dictation in Today's list: when, its first words on one line, and what happened if it
/// needs saying. A click opens it in place.
struct GroveTodayRow: View {
    let entry: TranscriptEntry
    var onHover: (Bool) -> Void = { _ in }
    var onOpen: () -> Void = {}
    @Environment(\.groveTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Every row is this tall, before the text size: the list's places are worked out from it.
    static let height: CGFloat = 36

    /// "9:30": the part of the day is on the line, and the list runs in order.
    static func timeText(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }

    var body: some View {
        let preview = GrovePreviewText.make(entry.displayText, limit: 240)
        let chips = GroveRules.chips(for: entry)
        Button(action: onOpen) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(Self.timeText(entry.createdAt))
                    .groveFont(14)
                    .monospacedDigit()
                    .foregroundStyle(theme.ink2Color)
                    .frame(width: 64, alignment: .leading)
                Text(preview.isEmpty ? "No speech detected" : preview)
                    .groveFont(15)
                    .lineLimit(1)
                    .foregroundStyle(preview.isEmpty ? theme.ink2Color : theme.inkColor)
                    .groveTextDirection(rightToLeft: GrovePreviewText.isRightToLeft(preview))
                ForEach(chips) { chip in
                    Text(chip.shortText)
                        .groveFont(14, chip.tone == .caution ? .medium : .regular)
                        .foregroundStyle(chip.tone == .caution ? theme.cautionColor : theme.ink2Color)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.height * GroveScale.factor(for: dynamicTypeSize))
        }
        .buttonStyle(GroveRowButtonStyle(cornerRadius: 9))
        // The list takes Tab once and the arrows move in it, so a row is no stop of its own.
        .focusable(false)
        .onHover(perform: onHover)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(GroveDayLine.spoken(entry))
        .accessibilityHint("Opens it here")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
    }
}

/// Redrawn only when something it shows changes. The actions only ever act on the same dictation.
extension GroveTodayRow: @preconcurrency Equatable {
    static func == (a: GroveTodayRow, b: GroveTodayRow) -> Bool {
        let x = a.entry, y = b.entry
        return x.id == y.id && x.createdAt == y.createdAt && x.cleanText == y.cleanText && x.rawText == y.rawText
            && GroveRules.chips(for: x) == GroveRules.chips(for: y)
    }
}

/// Every dictation from today, newest first, with one open in place. Only the rows near the ones
/// on screen are built. It compares the list it is given, so a change that leaves the day as it
/// was walks no rows.
struct GroveTodayList: View {
    let entries: [TranscriptEntry]
    let openID: UUID?
    let showsFocus: Bool
    let state: GroveDayLineState
    @ObservedObject var scroller: GroveTodayScroller
    @Binding var picksWord: Bool
    var initialFix: FixWordState?
    let actions: GroveTodayActions
    let accessibilityActions: (TranscriptEntry) -> [TranscriptAccessibilityAction]
    /// Told when a word of the open dictation is being fixed, and when that is over.
    let onEditing: (UUID, Bool) -> Void
    let onOpen: (UUID) -> Void
    @Environment(\.groveTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let height = GroveTodayRow.height * GroveScale.factor(for: dynamicTypeSize)
        let openIndex = entries.firstIndex { $0.id == openID } ?? 0
        VStack(alignment: .leading, spacing: 0) {
            rows(0..<openIndex, height: height)
            if entries.indices.contains(openIndex) {
                open(entries[openIndex])
                    .id(entries[openIndex].id)
                    .background(GeometryReader { proxy in
                        Color.clear
                            .onAppear { scroller.openHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { scroller.openHeight = $0 }
                    })
            }
            rows(min(openIndex + 1, entries.count)..<entries.count, height: height)
        }
        .padding(.horizontal, -10)
        .background(GroveTodayListPlace(scroller: scroller, openIndex: openIndex, rowHeight: height))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Today’s dictations, \(entries.count.formatted())")
        // VoiceOver goes from row to row without scrolling the page, so with it on they are all there.
        .onReceive(NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled)) { scroller.buildsEveryRow = $0 }
    }

    /// The rows of `all` near the screen, with the room the others take kept above and below.
    @ViewBuilder
    private func rows(_ all: Range<Int>, height: CGFloat) -> some View {
        let built = scroller.rows.clamped(to: all)
        Color.clear.frame(height: CGFloat(built.lowerBound - all.lowerBound) * height)
        ForEach(entries[built]) { entry in
            GroveTodayRow(entry: entry, onHover: { state.light(entry.id, $0) }, onOpen: { onOpen(entry.id) })
                .equatable()
                .contextMenu { menu(for: entry) }
        }
        Color.clear.frame(height: CGFloat(all.upperBound - built.upperBound) * height)
    }

    private func open(_ entry: TranscriptEntry) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(GroveTodayRow.timeText(entry.createdAt))
                .groveFont(15, .semibold)
                .monospacedDigit()
                .foregroundStyle(theme.inkColor)
                .frame(width: 64, alignment: .leading)
            GroveTodayDetail(entry: entry, picksWord: $picksWord,
                             initialFix: initialFix?.entryID == entry.id ? initialFix : nil,
                             actions: actions, accessibilityActions: accessibilityActions(entry),
                             onEditing: { onEditing(entry.id, $0) })
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .groveFocusRing(showsFocus, cornerRadius: 9)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open dictation")
        .zIndex(1)
    }

    @ViewBuilder
    private func menu(for entry: TranscriptEntry) -> some View {
        if entry.hasWords {
            Button("Copy") { actions.copy(entry) }
        }
        Button("How It Was Written") { actions.howItWasWritten(entry) }
        Divider()
        Button("Show in History") { actions.showInHistory(entry) }
    }
}

extension GroveTodayList: @preconcurrency Equatable {
    static func == (a: Self, b: Self) -> Bool {
        a.entries.sharesBuffer(with: b.entries) && a.openID == b.openID && a.showsFocus == b.showsFocus && a.picksWord == b.picksWord
    }
}

/// Today in the Grove window: the stage with the day as a line, and under it every dictation
/// from today.
struct GroveTodayView: View {
    @EnvironmentObject private var controller: DictationController
    @Environment(\.groveTheme) private var theme
    @Environment(\.groveFeedback) private var feedback
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var flow: GroveTodayFlow
    var onOpenHistory: (UUID?, Bool) -> Void = { _, _ in }
    /// Starts with Fix a word open on the latest dictation, for render tests.
    var initialFix: FixWordState?
    /// Starts as if the current recording began from this window, for render tests.
    var initialStartedHere = false

    /// Today's list, kept until the dictations or the hold change: the body runs about four
    /// times a second while recording, and sorting a thousand dictations by day each time is
    /// most of what it did.
    @State private var rowsMemo = GroveTodayRowsMemo()
    @State private var haloSource = GroveHaloSource()
    @State private var levelToken: UUID?
    /// The dictation chosen on the line or in the list. The newest is open until one is.
    @State private var chosenID: UUID?
    /// The open dictation is waiting for a word to fix.
    @State private var picksWord = false
    /// The dictation in the list with a word being fixed. It stays open until that is done.
    @State private var fixingID: UUID?
    @State private var line = GroveDayLineState()
    @StateObject private var listKeys = GroveKeyFocus()
    @State private var scroller = GroveTodayScroller()
    /// The day drawn, so midnight redraws the page.
    @State private var day: Date
    /// The time now. Replaceable in tests.
    private let clock: () -> Date

    init(flow: GroveTodayFlow = GroveTodayFlow(), onOpenHistory: @escaping (UUID?, Bool) -> Void = { _, _ in },
         initialFix: FixWordState? = nil, initialStartedHere: Bool = false, clock: @escaping () -> Date = { Date() }) {
        self.clock = clock
        _day = State(initialValue: CurrentDay.start(of: clock()))
        _flow = StateObject(wrappedValue: flow)
        self.onOpenHistory = onOpenHistory
        self.initialFix = initialFix
        self.initialStartedHere = initialStartedHere
    }

    var body: some View {
        let today = today
        let openID = openEntry(in: today)?.id
        VStack(spacing: 0) {
            stage(today, openID: openID)
                .padding(.horizontal, GroveMetrics.todayMargin)
                .padding(.top, 2)
                // The card hangs over the list.
                .zIndex(1)
            if case .problem(let problem) = flow.phase {
                GroveProblemNote(problem: problem, onAction: { perform(problem) }, onDismiss: { flow.dismissProblem() })
                    .padding(.horizontal, GroveMetrics.todayMargin)
                    .padding(.top, 12)
                    .transition(.opacity)
            }
            page(today, openID: openID)
        }
        .animation(phaseAnimation, value: flow.phase)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme.pageGroundColor)
        .background(GeometryReader { page in
            Color.clear
                .onAppear { line.pageHeight = page.size.height }
                .onChange(of: page.size.height) { line.pageHeight = $0 }
        })
        .coordinateSpace(name: GroveDayLineCard.page)
        .followsCurrentDay($day, clock: clock)
        .dictationCommands(commandActions(for: openID))
        .onAppear {
            if levelToken == nil {
                let halo = haloSource
                levelToken = controller.inputLevels.add { level in
                    halo.send(level)
                }
            }
            pushLifecycle()
        }
        .onDisappear {
            if let levelToken { controller.inputLevels.remove(levelToken) }
            levelToken = nil
        }
        .onChange(of: controller.recordingLifecycleState) { state in
            pushLifecycle()
        }
        .onChange(of: controller.recentEntries.first?.id) { _ in
            guard let latest = controller.recentEntries.first else { return }
            flow.latestEntry(latest, appName: AppNames.name(for: latest))
        }
        .onChange(of: today.first?.id) { _ in
            // A correction being written stays where it is: this may be the word spoken into it.
            if let fixingID, today.contains(where: { $0.id == fixingID }) { return }
            // The newest is what someone comes to Today for, so a new one opens at the top.
            chosenID = nil
            picksWord = false
            scroller.request(.top)
        }
        .onChange(of: flow.phase.isRecordingOrFinishing) { isUp in
            guard isUp else { return }
            picksWord = false
            line.recordingBegan()
        }
        .onChange(of: controller.canUndoDiscard) { flow.canUndoDiscardChanged($0) }
    }

    /// Only leaving the stage's recording state moves: the live words fold away. Starting a
    /// dictation and the plate's own changes (listening, transcribing, the result) are instant,
    /// as the island is: they answer a key press many times a day.
    private var phaseAnimation: Animation? { Self.animation(arrivingAt: flow.phase, reduceMotion: reduceMotion) }

    /// The plate folds with a 0.35 s spring and no bounce; under Reduce Motion it is a 150 ms
    /// cross-fade.
    static func animation(arrivingAt phase: GroveTodayPhase, reduceMotion: Bool) -> Animation? {
        guard !phase.isRecordingOrFinishing else { return nil }
        return reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 1)
    }

    // MARK: Today's dictations

    /// Every dictation from today, newest first, less any that arrived while the stage is up.
    private var today: [TranscriptEntry] {
        rowsMemo.rows(controller.recentEntries, holding: flow.isHoldingNewEntries, baseline: flow.baselineLatestID, day: day).today
    }

    private func openEntry(in today: [TranscriptEntry]) -> TranscriptEntry? {
        today.first { $0.id == chosenID } ?? today.first
    }

    private func open(_ id: UUID, scrolls: Bool) {
        line.closeCard()
        picksWord = false
        guard id != openEntry(in: today)?.id || scrolls else { return }
        fixingID = nil
        let list = today
        if !scrolls, let from = list.firstIndex(where: { $0.id == openEntry(in: list)?.id }), let to = list.firstIndex(where: { $0.id == id }) {
            scroller.keepPlace(opening: to, closing: from)
        }
        chosenID = id
        if scrolls { scroller.request(id == list.first?.id ? .top : .open) }
    }

    private func move(_ direction: GroveMove) {
        let list = today
        guard let current = openEntry(in: list), let index = list.firstIndex(where: { $0.id == current.id }) else { return }
        switch direction {
        case .up where index > 0: open(list[index - 1].id, scrolls: true)
        case .down where index < list.count - 1: open(list[index + 1].id, scrolls: true)
        default: break
        }
    }

    // MARK: Commands

    /// ⌘E and ⌘I act on the dictation pointed at on the line, or on the open one. The keys can
    /// keep the actions of an earlier draw, so each finds its dictation when it runs.
    private func commandActions(for openID: UUID?) -> DictationCommandActions {
        guard openID != nil, !flow.phase.isRecordingOrFinishing else { return DictationCommandActions() }
        return DictationCommandActions(
            fixWord: {
                if line.cardID != nil { line.cardPicksWord = true } else { picksWord = openEntry(in: today)?.hasWords == true }
            },
            howItWasWritten: {
                if let id = line.pointedID ?? openEntry(in: today)?.id { onOpenHistory(id, true) }
            })
    }

    private var actions: GroveTodayActions {
        GroveTodayActions(copy: copy, howItWasWritten: { onOpenHistory($0.id, true) }, showInHistory: { onOpenHistory($0.id, false) })
    }

    private func copy(_ entry: TranscriptEntry) {
        controller.pasteEntry(entry) { copied in
            if copied { feedback?.post("Copied to the clipboard", systemImage: "doc.on.doc") }
        }
    }

    /// The same actions for VoiceOver, on the line and on the open dictation.
    private func accessibilityActions(for entry: TranscriptEntry) -> [TranscriptAccessibilityAction] {
        var made: [TranscriptAccessibilityAction] = []
        if entry.hasWords {
            made.append(TranscriptAccessibilityAction(name: "Copy") { copy(entry) })
            made.append(TranscriptAccessibilityAction(name: "Fix a Word", perform: {
                open(entry.id, scrolls: true)
                picksWord = true
            }, startsFixWord: true))
        }
        made.append(TranscriptAccessibilityAction(name: "How It Was Written") { onOpenHistory(entry.id, true) })
        made.append(TranscriptAccessibilityAction(name: "Show in History") { onOpenHistory(entry.id, false) })
        return made
    }

    private func pushLifecycle() {
        flow.lifecycle(controller.recordingLifecycleState,
                       latestID: controller.recentEntries.first?.id,
                       canUndoDiscard: controller.canUndoDiscard,
                       hint: .from(status: controller.status))
    }

    // MARK: Stage

    private var status: TodayStatus {
        TodayStatus.derive(lifecycle: controller.recordingLifecycleState,
                           microphone: controller.microphonePermissionStatus,
                           recordingStartedAt: controller.recordingStartedAt,
                           startedHere: startedHere)
    }

    /// Dictate, or the recording, over the day's line. The line is not part of the Dictate
    /// button: clicking it opens a dictation and never the microphone.
    private func stage(_ today: [TranscriptEntry], openID: UUID?) -> some View {
        VStack(spacing: 6) {
            if flow.phase.isRecordingOrFinishing {
                plate
                    .transition(.opacity)
            } else {
                GroveTodayHeader(
                    status: status, shortcuts: controller.dictationShortcuts,
                    microphoneName: TodayMicrophone.current(for: controller)?.name,
                    onStart: { controller.startDictationFromWindow() },
                    onOpenMicrophoneSettings: { controller.openMicrophoneSettings() })
                    .transition(.opacity)
            }
            GroveDayLine(
                entries: today, openID: openID, state: line, look: lineLook, grows: !flow.phase.isRecordingOrFinishing,
                onOpen: { id, fromKeyboard in
                    open(id, scrolls: true)
                    if fromKeyboard { listKeys.request() }
                },
                onCopy: { id in if let entry = self.today.first(where: { $0.id == id }) { copy(entry) } },
                actions: accessibilityActions)
                .frame(height: GroveDayLine.height)
                .overlay(alignment: .topLeading) {
                    GroveDayLineCard(state: line, entries: today, actions: actions)
                }
                .padding(.horizontal, GroveDayLine.inset)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .forestGlass(cornerRadius: 20)
    }

    private var lineLook: GroveDayLine.Look {
        GroveDayLine.Look(bar: theme.mint.nsColor, lit: theme.cream.nsColor, text: theme.subtext.nsColor,
                          textSize: 13 * GroveScale.factor(for: dynamicTypeSize),
                          quiet: theme.increaseContrast ? 0.7 : 0.34, reduceMotion: reduceMotion)
    }

    private var plate: some View {
        GroveLivePlateWords(feed: controller.liveWordsFeed, listening: flow.phase == .listening) { words in
            GroveRecordingPlate(
                mode: plateMode,
                targetApp: controller.recordingTargetAppName,
                startedHere: startedHere,
                stableWords: words.stable,
                tailWords: words.tail,
                haloSource: haloSource,
                onStop: { controller.stopRecording() },
                onDiscard: { controller.cancelActiveRecording() },
                onCancel: { controller.cancelActiveRecording() })
        }
    }

    private var plateMode: GroveRecordingPlate.Mode {
        switch flow.phase {
        case .listening: .listening(startedAt: controller.recordingStartedAt)
        case .settled(let outcome): .settled(outcome)
        default: .transcribing
        }
    }

    /// Whether the recording in progress began from the window, so its words are copied.
    private var startedHere: Bool { initialStartedHere || controller.dictationStartedInWindow }

    private func perform(_ problem: GroveProblem) {
        switch problem.action {
        case .copy:
            if let id = problem.entryID, let entry = controller.recentEntries.first(where: { $0.id == id }) {
                copy(entry)
            }
        case .undoDiscard: controller.undoDiscard()
        case .none: break
        }
        flow.noteActed()
    }

    // MARK: Page

    /// The date and the day's totals, then its dictations.
    private func page(_ today: [TranscriptEntry], openID: UUID?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                heading(today)
                if today.isEmpty {
                    Text(controller.recentEntries.isEmpty ? "Nothing dictated yet. Each dictation is saved in History on this Mac."
                         : "Nothing dictated yet today. Earlier dictations are in History.")
                        .groveFont(15)
                        .foregroundStyle(theme.ink2Color)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    GroveTodayList(
                        entries: today, openID: openID, showsFocus: listKeys.isFocused, state: line, scroller: scroller,
                        picksWord: $picksWord,
                        initialFix: initialFix, actions: actions, accessibilityActions: accessibilityActions,
                        onEditing: { id, isFixing in
                            fixingID = isFixing ? id : nil
                            if isFixing { chosenID = id }
                        },
                        onOpen: { id in
                            open(id, scrolls: false)
                            listKeys.request()
                        })
                        .equatable()
                        .background(GroveKeyHandling(
                            focus: listKeys, onMove: move,
                            onCopy: { if let entry = openEntry(in: self.today) { copy(entry) } }))
                }
            }
            .frame(maxWidth: 904, alignment: .topLeading)
            .padding(.horizontal, GroveMetrics.todayMargin)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
    }

    /// The totals are the list's own, so they follow a delete. They count words as Insights does.
    private func heading(_ today: [TranscriptEntry]) -> some View {
        let words = rowsMemo.todayWords
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .groveFont(16, .semibold)
                    .foregroundStyle(theme.inkColor)
                    .accessibilityAddTraits(.isHeader)
                if !today.isEmpty {
                    Text("\(InsightsFormatting.count(today.count, "dictation")) · \(InsightsFormatting.count(words, "word"))")
                        .groveFont(14)
                        .monospacedDigit()
                        .foregroundStyle(theme.ink2Color)
                }
                Spacer(minLength: 8)
                // Nothing to show before the first dictation.
                if !controller.recentEntries.isEmpty {
                    Button("Show in History") { onOpenHistory(nil, false) }
                        .buttonStyle(.groveText(size: 14))
                        .padding(.trailing, -8)
                }
            }
            if TodayEntries.olderAreMissing(shown: today.count, saved: controller.recentEntries.count,
                                            counted: controller.usageAnalyticsSnapshot.sessions(on: day)) {
                Text("Showing your newest \(today.count.formatted()) dictations.")
                    .groveFont(14)
                    .foregroundStyle(theme.ink2Color)
            }
        }
    }
}

/// Knows where each of today's dictations is in the page, from the height of a row: which rows to
/// build, where to scroll for one, and how to keep a clicked row still while the one that was open
/// above it closes.
@MainActor
final class GroveTodayScroller: ObservableObject {
    enum Target { case top, open }

    /// The rows to build: those on screen and a few more each way, in steps, so scrolling a row
    /// changes nothing.
    @Published private(set) var rows = 0..<20
    /// For VoiceOver, which can only go to a row that is built.
    var buildsEveryRow = false {
        didSet { if buildsEveryRow != oldValue { update() } }
    }
    /// How tall the open dictation was last drawn.
    var openHeight = GroveTodayRow.height
    fileprivate var openIndex = 0
    fileprivate var rowHeight = GroveTodayRow.height
    fileprivate weak var list: NSView?

    /// Small, so building the next rows fits in one frame.
    private static let step = 4

    /// After the page has drawn what was just opened.
    func request(_ target: Target) {
        Task { @MainActor in
            guard let list, let scroll = list.enclosingScrollView, let page = scroll.documentView else { return }
            page.layoutSubtreeIfNeeded()
            let top = page.convert(list.bounds, from: list).minY
            self.scroll(scroll, to: target == .top ? 0 : top + CGFloat(openIndex) * rowHeight)
        }
    }

    /// Called before `opening` opens.
    func keepPlace(opening: Int, closing: Int) {
        guard closing < opening, let scroll = list?.enclosingScrollView else { return }
        let shrinks = openHeight - rowHeight
        Task { @MainActor in
            scroll.documentView?.layoutSubtreeIfNeeded()
            self.scroll(scroll, to: scroll.contentView.bounds.minY - shrinks)
        }
    }

    private func scroll(_ scroll: NSScrollView, to y: CGFloat) {
        let clip = scroll.contentView, last = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: max(0, min(last, y))))
        scroll.reflectScrolledClipView(clip)
        update()
    }

    fileprivate func update() {
        guard let list, list.window != nil, rowHeight > 0 else { return }
        let seen = list.convert(list.enclosingScrollView?.contentView.bounds ?? list.bounds, from: list.enclosingScrollView?.contentView)
        let first = max(0, index(at: seen.minY) / Self.step - 2) * Self.step
        let last = (index(at: seen.maxY) / Self.step + 3) * Self.step
        let wanted = buildsEveryRow ? 0..<TodayEntries.saved : first..<max(first, last)
        if rows != wanted { rows = wanted }
    }

    private func index(at y: CGFloat) -> Int {
        let open = CGFloat(openIndex) * rowHeight
        let part = y <= open ? y / rowHeight : y < open + openHeight ? CGFloat(openIndex) : (y - openHeight) / rowHeight + 1
        return max(0, Int(part))
    }
}

/// Behind the list: tells the scroller where the list is and when the page scrolls.
private struct GroveTodayListPlace: NSViewRepresentable {
    let scroller: GroveTodayScroller
    let openIndex: Int
    let rowHeight: CGFloat

    func makeNSView(context: Context) -> Place { Place(scroller: scroller) }

    func updateNSView(_ view: Place, context: Context) {
        scroller.openIndex = openIndex
        scroller.rowHeight = rowHeight
        view.updateSoon()
    }

    final class Place: NSView {
        private let scroller: GroveTodayScroller
        private var isWaiting = false

        init(scroller: GroveTodayScroller) {
            self.scroller = scroller
            super.init(frame: .zero)
            scroller.list = self
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override var isFlipped: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: name, object: clip)
            }
            updateSoon()
        }

        @objc private func moved() { updateSoon() }

        /// Once the current layout is over, since the rows to build may change.
        func updateSoon() {
            guard !isWaiting else { return }
            isWaiting = true
            Task { @MainActor in
                isWaiting = false
                scroller.update()
            }
        }
    }
}

/// Today's dictations, less any that arrived while the stage is up, and their words.
/// Remembered while the dictations are the same array, the hold is the same and the day has not
/// changed.
@MainActor
final class GroveTodayRowsMemo {
    struct Lists {
        var today: [TranscriptEntry]
        var todayWords: Int
    }

    private var source: [TranscriptEntry] = []
    private var holding = false
    private var baseline: UUID?
    private var day: Date?
    private var lists = Lists(today: [], todayWords: 0)
    var todayWords: Int { lists.todayWords }

    func rows(_ entries: [TranscriptEntry], holding: Bool, baseline: UUID?, day today: Date = CurrentDay.start(of: Date())) -> Lists {
        if day == today, self.holding == holding, self.baseline == baseline, entries.sharesBuffer(with: source) { return lists }
        source = entries
        self.holding = holding
        self.baseline = baseline
        day = today
        let visible: [TranscriptEntry]
        if !holding {
            visible = entries
        } else if let baseline {
            visible = entries.firstIndex(where: { $0.id == baseline }).map { Array(entries[$0...]) } ?? entries
        } else {
            visible = []
        }
        let todays = TodayEntries.todays(visible, now: today)
        let words = todays.reduce(0) { $0 + $1.wordCount }
        lists = Lists(today: todays, todayWords: words)
        return lists
    }
}

/// Hands the recording plate the live words. It alone observes them, so an update redraws the
/// plate and not Today or the window around it. A dictation's last words stay while it is
/// transcribed and settles; each new dictation starts without them.
private struct GroveLivePlateWords<Content: View>: View {
    @ObservedObject var feed: LiveWordsFeed
    let listening: Bool
    @ViewBuilder let content: (DictationController.LiveWords) -> Content
    @State private var lastWords = Self.none

    private static var none: DictationController.LiveWords { .init(stable: "", tail: "") }

    var body: some View {
        content(feed.words ?? lastWords)
            .onAppear { lastWords = feed.words ?? (listening ? Self.none : lastWords) }
            .onChange(of: listening) { if $0 { lastWords = feed.words ?? Self.none } }
            .onChange(of: feed.words) { words in
                if let words { lastWords = words }
            }
    }
}
