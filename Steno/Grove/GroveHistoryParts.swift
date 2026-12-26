import AppKit
import StenoKit
import SwiftUI

// MARK: - Search

/// The search field on top of History's list: a quiet well in ink at 5%, a magnifier and the
/// word "Search". The magnifier opens the filter and the rest of History's actions, as the
/// magnifier of a macOS search field does; a filter that is on is named at the field's edge so
/// the list is never filtered without saying so.
struct GroveSearchField: View {
    @Binding var text: String
    @Binding var filter: HistoryFilter
    var prompt = "Search dictations"
    var focus: FocusState<Bool>.Binding
    var onDeleteAll: () -> Void = {}
    @Environment(\.groveTheme) private var theme
    /// Which options menu has the keyboard focus, so its label draws the ring.
    @State private var focusedMenu: String?

    var body: some View {
        HStack(spacing: 6) {
            magnifierMenu
            field
            if !text.isEmpty { clearButton }
            if filter != .all { filterMenu }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.quietFieldColor))
        .groveFocusRing(focus.wrappedValue, cornerRadius: 8)
    }

    private var magnifierMenu: some View {
        optionsMenu(identifier: "history.more") {
            // The size, box and place the borderless menu drew it in, so nothing moves.
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(theme.ink3Color)
                .frame(width: 22, height: 19)
                .offset(x: -0.5)
        }
        .padding(.horizontal, -4)
    }

    private var filterMenu: some View {
        optionsMenu(identifier: "history.filter") {
            // As the borderless menu drew it: 13 pt in the tint, 3.5 pt in from its edges.
            Text(filter.menuTitle)
                .groveFont(13)
                .foregroundStyle(theme.ink3Color)
                .lineLimit(1)
                .padding(.horizontal, 3.5)
                .frame(height: 20)
        }
    }

    private var field: some View {
        TextField("Search", text: $text)
            .textFieldStyle(.plain)
            .groveFont(13)
            .foregroundStyle(theme.inkColor)
            .focused(focus)
            .accessibilityLabel(prompt)
    }

    private var clearButton: some View {
        Button { text = "" } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(theme.ink3Color)
                // A 24 pt target around the 12 pt mark; the outer padding gives the room back.
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.groveQuiet(cornerRadius: 12))
        .padding(.horizontal, -6)
        .help("Clear search")
        .accessibilityLabel("Clear search")
    }

    /// SwiftUI draws the label; a clear pull-down laid over it takes the click, at least 24 pt each
    /// way, without moving anything drawn. A SwiftUI borderless menu sizes its button to the glyph
    /// whatever the label's frame, which left a target 15 pt tall.
    private func optionsMenu<Content: View>(identifier: String, @ViewBuilder label: () -> Content) -> some View {
        label()
            .fixedSize()
            .accessibilityHidden(true)
            .groveFocusRing(focusedMenu == identifier, cornerRadius: 6)
            .overlay {
                GroveHistoryOptionsMenu(filter: filter, onSelect: { filter = $0 }, onDeleteAll: onDeleteAll) { focused in
                    if focused { focusedMenu = identifier } else if focusedMenu == identifier { focusedMenu = nil }
                }
                .frame(minWidth: 24, minHeight: 24)
                .help("Filter dictations or delete History")
                .accessibilityIdentifier(identifier)
            }
    }
}

/// The filters and Delete All History, as a clear pull-down over the magnifier or the filter's
/// name. AppKit gives it the keyboard focus only from the keyboard, and it says so, so the words
/// under it can draw the ring.
private struct GroveHistoryOptionsMenu: NSViewRepresentable {
    let filter: HistoryFilter
    let onSelect: (HistoryFilter) -> Void
    let onDeleteAll: () -> Void
    let onFocusChange: (Bool) -> Void

    final class Coordinator: NSObject {
        var onSelect: (HistoryFilter) -> Void = { _ in }
        var onDeleteAll: () -> Void = {}

        @objc func choose(_ item: NSMenuItem) {
            if let filter = (item.representedObject as? String).flatMap(HistoryFilter.init(rawValue:)) { onSelect(filter) }
        }

        @objc func deleteAll(_ item: NSMenuItem) { onDeleteAll() }
    }

    /// Reads to VoiceOver as History options with the filter that is on.
    final class PullDown: NSPopUpButton {
        override class var cellClass: AnyClass? {
            get { Cell.self }
            set {}
        }

        var spokenValue: String {
            get { (cell as? Cell)?.spokenValue ?? "" }
            set { (cell as? Cell)?.spokenValue = newValue }
        }
        var onFocusChange: (Bool) -> Void = { _ in }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocusChange(true) }
            return became
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { onFocusChange(false) }
            return resigned
        }
        override func accessibilityValue() -> Any? { spokenValue }
        override func accessibilityLabel() -> String? { "History options" }
    }

    final class Cell: NSPopUpButtonCell {
        var spokenValue = ""
        override func accessibilityValue() -> Any? { spokenValue }
        override func accessibilityLabel() -> String? { "History options" }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PullDown {
        let button = PullDown(frame: .zero, pullsDown: true)
        button.isBordered = false
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        // Drawn clear: the label under it is SwiftUI's. A clear view still takes the click.
        button.alphaValue = 0
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            button.setContentHuggingPriority(.defaultLow, for: axis)
            button.setContentCompressionResistancePriority(.defaultLow, for: axis)
        }
        configure(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ button: PullDown, context: Context) {
        configure(button, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PullDown, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    private func configure(_ button: PullDown, coordinator: Coordinator) {
        coordinator.onSelect = onSelect
        coordinator.onDeleteAll = onDeleteAll
        let menu = NSMenu()
        // A pull-down's first item is its title, never chosen.
        menu.addItem(NSMenuItem(title: "", action: nil, keyEquivalent: ""))
        for item in HistoryFilter.allCases {
            let menuItem = NSMenuItem(title: item.menuTitle, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
            menuItem.target = coordinator
            menuItem.representedObject = item.rawValue
            menuItem.state = item == filter ? .on : .off
            menu.addItem(menuItem)
        }
        menu.addItem(.separator())
        let deleteAll = NSMenuItem(title: "Delete All History…", action: #selector(Coordinator.deleteAll(_:)), keyEquivalent: "")
        deleteAll.target = coordinator
        menu.addItem(deleteAll)
        button.menu = menu
        button.spokenValue = filter.menuTitle
        button.onFocusChange = onFocusChange
    }
}

// MARK: - How it was written

/// One sentence on how long it took after you let go, then the steps that took the time as small
/// columns. No bar: the numbers are the whole story.
struct GroveHowItWasWritten: View {
    let model: WhatHappenedSummary
    @Environment(\.groveTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How it was written")
                .groveFont(12, .semibold)
                .foregroundStyle(theme.ink3Color)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            if let after = model.afterRelease {
                (Text("\(model.verb) ").foregroundColor(theme.ink2Color)
                    + Text(after).fontWeight(.medium).foregroundColor(theme.inkColor)
                    + Text(" after you stopped, all on this Mac.").foregroundColor(theme.ink2Color))
                    .groveFont(13)
                    .padding(.bottom, 10)
            }
            GroveFlowLayout(spacing: 22, lineSpacing: 12, alignsTops: true) {
                ForEach(model.steps) { step in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.name)
                            .groveFont(11)
                            .foregroundStyle(theme.ink3Color)
                        Text(step.time)
                            .groveFont(13, .medium)
                            .monospacedDigit()
                            .foregroundStyle(theme.inkColor)
                        if !step.detail.isEmpty {
                            GroveCappedWidth(maxWidth: 170) {
                                Text(step.detail)
                                    .groveFont(11)
                                    .foregroundStyle(theme.ink3Color)
                                    .lineLimit(2)
                            }
                            .help(step.detail)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(step.name), \(step.time)" + (step.detail.isEmpty ? "" : ", \(step.detail)"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("How it was written")
    }
}

/// Its content at its own width up to `maxWidth`, and wrapped to that width beyond it. A flow
/// layout asks for ideal sizes, which would otherwise keep a long detail on one cut-off line.
struct GroveCappedWidth: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified).width
        let width = min(ideal, maxWidth, proposal.width ?? .infinity)
        return content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// For dictations saved before step details were kept.
struct GroveHowItWasWrittenUnavailable: View {
    @Environment(\.groveTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How it was written")
                .groveFont(12, .semibold)
                .foregroundStyle(theme.ink3Color)
                .accessibilityAddTraits(.isHeader)
            Text("Steno didn’t record the steps for this older dictation.")
                .groveFont(13)
                .foregroundStyle(theme.ink2Color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
