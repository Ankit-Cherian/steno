import AppKit
import StenoKit
import SwiftUI

/// What can be done with a dictation on Today.
struct GroveTodayActions {
    var copy: (TranscriptEntry) -> Void
    var howItWasWritten: (TranscriptEntry) -> Void
    var showInHistory: (TranscriptEntry) -> Void
}

/// One dictation in full: where it went, its words, and everything that can be done with it.
/// The open row of Today's list and the card under the day line are both this.
struct GroveTodayDetail: View {
    let entry: TranscriptEntry
    /// The card names the time and scrolls a long dictation; the list has a column for the time
    /// and cuts it at the hero's line limit.
    var isCard = false
    @Binding var picksWord: Bool
    var initialFix: FixWordState?
    let actions: GroveTodayActions
    var accessibilityActions: [TranscriptAccessibilityAction] = []
    var onEditing: (Bool) -> Void = { _ in }
    @Environment(\.groveTheme) private var theme
    @State private var showsAllWords = false
    /// The lines the words take without the limit.
    @State private var wrappedLines = 0
    @State private var showsBefore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroveEntryMeta(entry: entry, size: 14, iconSize: 16, when: facts)
                .accessibilityElement(children: .combine)
                .padding(.bottom, 6)
            if isCard {
                // With both on the card each scrolls on its own, so the second is never out of sight.
                content
                if showsBefore {
                    GroveFittingScroll(maximum: 172) { before }
                }
            } else {
                content
                if showsBefore { before }
            }
            GroveFlowLayout(spacing: 4, lineSpacing: 2) {
                if entry.hasWords {
                    Button("Copy") { actions.copy(entry) }
                        .accessibilityIdentifier(isCard ? "today.card.copy" : "today.copy")
                    Button("Fix a Word") { picksWord.toggle() }
                }
                Button("How It Was Written") { actions.howItWasWritten(entry) }
                    .help("Open the steps and timings in History")
                Button("Before Cleanup") { showsBefore.toggle() }
                    .accessibilityAddTraits(showsBefore ? .isSelected : [])
                    .accessibilityHint(showsBefore ? "Hides the words before cleanup" : "Shows the words before cleanup")
                Button("Show in History") { actions.showInHistory(entry) }
            }
            .buttonStyle(.groveText(size: 14))
            .padding(.leading, -8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "9:30 · 4 words", with "Inserted" on the card: the line can't say it.
    private var facts: String {
        let words = InsightsFormatting.count(entry.wordCount, "word")
        guard isCard else { return words }
        let result = GroveRules.chips(for: entry).isEmpty && entry.delivery != .noSpeech ? " · \(GroveRules.result(for: entry).text)" : ""
        return "\(GroveTodayRow.timeText(entry.createdAt)) · \(words)\(result)"
    }

    @ViewBuilder
    private var content: some View {
        let lineLimit = isCard ? nil : GroveHero.lineLimit(for: entry.displayText)
        let isCut = lineLimit.map { wrappedLines > $0 } ?? false
        VStack(alignment: .leading, spacing: 0) {
            FixableTranscriptEntry(
                entry: entry, picksWord: $picksWord, accessibilityActions: accessibilityActions, initialFix: initialFix,
                fontSize: isCard ? 16 : GroveHero.size(for: entry.displayText),
                wordsHeight: isCard ? 172 : nil, onEditing: onEditing)
                .environment(\.groveFlowLineLimit, showsAllWords ? nil : lineLimit)
                .onPreferenceChange(GroveFlowLinesKey.self) { wrappedLines = $0 }
                .padding(.bottom, 6)
            if isCut {
                Button(showsAllWords ? "Show Fewer Words" : "Show All \(entry.wordCount.formatted()) Words") { showsAllWords.toggle() }
                    .buttonStyle(.groveText(size: 14))
                    .padding(.leading, -8)
            }
            if let advice = entry.delivery.recoveryAdvice {
                Text(advice)
                    .groveFont(14)
                    .foregroundStyle(theme.ink2Color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
        }
    }

    private var before: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Before cleanup")
                .groveFont(14, .semibold)
                .foregroundStyle(theme.inkColor)
                .accessibilityAddTraits(.isHeader)
            BeforeCleanupWords(before: entry.rawText, after: entry.cleanText,
                               concealsCopy: entry.concealedCopy == true, legendSize: 14)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// Its content at its own height, scrolling past `maximum` or when there is less room than that.
struct GroveFittingScroll<Content: View>: View {
    let maximum: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 24

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { height = proxy.size.height }
                        .onChange(of: proxy.size.height) { height = $0 }
                })
        }
        .frame(minHeight: 24, maxHeight: max(24, min(maximum, height)))
    }
}

/// The dictation pointed at, in full, hanging under its bar.
struct GroveDayLineCard: View {
    @ObservedObject var state: GroveDayLineState
    let entries: [TranscriptEntry]
    let actions: GroveTodayActions

    /// Between the line and the card.
    private static let gap: CGFloat = 6
    /// The coordinate space of the page the card has to stay on.
    static let page = "today.page"

    var body: some View {
        if let id = state.cardID, let entry = entries.first(where: { $0.id == id }) {
            // The room is read as the card is laid out: the window and the stage above can change
            // under it. The actions take theirs first, and the words scroll in what is left.
            GeometryReader { line in
                card(entry)
                    .frame(height: max(0, state.pageHeight - line.frame(in: .named(Self.page)).maxY - 2 * Self.gap), alignment: .top)
                    .offset(y: line.size.height + Self.gap)
            }
        }
    }

    private func card(_ entry: TranscriptEntry) -> some View {
        GroveTodayDetail(
            entry: entry, isCard: true,
            picksWord: $state.cardPicksWord, actions: actions,
            onEditing: { state.isCardHeld = $0 })
            .id(entry.id)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .modifier(GroveDayLineCardFrame(place: state.cardPlace))
            .onHover { state.isCardHovered = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Dictation at \(GroveDayLine.timeText(entry.createdAt))")
    }
}

/// The card's ground, size and place. It alone follows the bar while the line spreads.
private struct GroveDayLineCardFrame: ViewModifier {
    @ObservedObject var place: GroveDayLineCardPlace
    @Environment(\.groveTheme) private var theme

    func body(content: Content) -> some View {
        let shape = GroveCardWithTip(tip: place.tip)
        content
            .frame(width: place.width, alignment: .leading)
            .background(
                shape.fill(theme.isDark ? theme.raisedColor : .white)
                    .background(
                        shape.shadow(color: .black.opacity(theme.isDark ? 0.55 : 0.24), radius: 16, y: 10)
                            // The shadow falls on the list only: on the line it would dim the times.
                            .mask(VStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 28)
                                Color.black
                            }
                            .padding(.horizontal, -60).padding(.bottom, -60))))
            .overlay(shape.stroke(theme.ringColor, lineWidth: 1).allowsHitTesting(false))
            .contentShape(Rectangle())
            .offset(x: place.start)
    }
}

/// A rounded card with a small point on its top edge.
private struct GroveCardWithTip: Shape {
    let tip: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius: CGFloat = 14
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: tip - 8, y: rect.minY))
        path.addLine(to: CGPoint(x: tip, y: rect.minY - 8))
        path.addLine(to: CGPoint(x: tip + 8, y: rect.minY))
        for corner in [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY)] {
            let next = corner.x == rect.maxX ? (corner.y == rect.minY ? CGPoint(x: rect.maxX, y: rect.maxY) : CGPoint(x: rect.minX, y: rect.maxY))
                : (corner.y == rect.maxY ? CGPoint(x: rect.minX, y: rect.minY) : CGPoint(x: rect.maxX, y: rect.minY))
            path.addArc(tangent1End: corner, tangent2End: next, radius: radius)
        }
        path.closeSubpath()
        return path
    }
}
