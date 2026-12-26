import AppKit
import StenoKit
import SwiftUI

/// What the day line shares with the card under it and the list below: which dictation the card
/// shows, where it hangs, and whether it has to stay.
@MainActor
final class GroveDayLineState: ObservableObject {
    /// The dictation on the card, while one is pointed at or reached with the arrow keys.
    @Published fileprivate(set) var cardID: UUID?
    let cardPlace = GroveDayLineCardPlace()
    fileprivate weak var view: GroveDayLineView?

    /// How tall the page is, so the card ends inside it.
    @Published var pageHeight: CGFloat = 0

    /// Fix a Word is waiting for a word on the card.
    @Published var cardPicksWord = false

    /// The pointer is on the card.
    var isCardHovered = false {
        didSet { if isCardHovered != oldValue { view?.cardHoverChanged() } }
    }

    /// A word is being fixed on the card, so it stays wherever the pointer goes. Afterwards it
    /// stays until the pointer has been on it or moves along the line, for Undo.
    var isCardHeld = false {
        didSet { if isCardHeld { view?.cardHoverChanged() } }
    }

    /// The dictation the pointer or the arrow keys are on.
    var pointedID: UUID? { view?.pointedID }

    func closeCard() { view?.leave() }

    /// The card goes, unless a correction is being written on it: that may be what is spoken.
    func recordingBegan() {
        if cardPicksWord || !isCardHeld { closeCard() }
    }

    /// Lights a list row's bars while the pointer is on the row.
    func light(_ id: UUID, _ isOn: Bool) { view?.light(id, isOn) }

}

/// Where the card hangs. Apart from the state, since it moves every frame while the line spreads
/// and only the card's position follows it.
@MainActor
final class GroveDayLineCardPlace: ObservableObject {
    /// The middle of the dictation's bar, from the line's leading edge.
    @Published fileprivate(set) var x: CGFloat = 0
    @Published fileprivate(set) var lineWidth: CGFloat = 0

    /// Narrow enough to read, and never wider than the stage the line is on.
    var width: CGFloat { min(622, lineWidth + 2 * GroveDayLine.inset) }
    /// The card's leading edge: centered under the bar, inside the stage.
    var start: CGFloat { max(-GroveDayLine.inset, min(lineWidth + GroveDayLine.inset - width, x - width / 2)) }
    /// Where the card points up at the bar, from its leading edge.
    var tip: CGFloat { max(20, min(width - 20, x - start)) }
}

/// The day as one line of bars, a dictation to a group: longer ones are wider and taller. The
/// bars say how long each dictation is, not how it sounded.
struct GroveDayLine: NSViewRepresentable {
    struct Look: Equatable {
        var bar: NSColor
        var lit: NSColor
        var text: NSColor
        var textSize: CGFloat
        /// How strongly the quiet stretches are drawn.
        var quiet: CGFloat
        var reduceMotion: Bool
    }

    static let height: CGFloat = 184
    /// Between the line's ends and the edges of the stage it is on.
    static let inset: CGFloat = 12

    /// Today's dictations, newest first, as the list has them.
    let entries: [TranscriptEntry]
    /// The one open in the list.
    let openID: UUID?
    let state: GroveDayLineState
    let look: Look
    /// Whether a new dictation grows in. During a recording it is simply there: the recording comes first.
    let grows: Bool
    /// Opens a dictation in the list. True when it was opened from the keyboard.
    let onOpen: (UUID, Bool) -> Void
    let onCopy: (UUID) -> Void
    /// What else can be done with a dictation, for VoiceOver's actions menu.
    let actions: (TranscriptEntry) -> [TranscriptAccessibilityAction]

    func makeNSView(context: Context) -> GroveDayLineView {
        let view = GroveDayLineView()
        state.view = view
        return view
    }

    func updateNSView(_ view: GroveDayLineView, context: Context) {
        view.isDisabled = !context.environment.isEnabled
        view.update(self)
    }

    static func dismantleNSView(_ view: GroveDayLineView, coordinator: ()) { view.stop() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GroveDayLineView, context: Context) -> CGSize? {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: Self.height)
    }

    /// What VoiceOver reads for a dictation: when, how long, what happened if it needs saying,
    /// and its first words.
    static func spoken(_ entry: TranscriptEntry) -> String {
        let facts = [timeText(entry.createdAt), InsightsFormatting.count(entry.wordCount, "word")] + GroveRules.chips(for: entry).map(\.text)
        let words: [Substring] = entry.displayText.prefix(400).split { $0.isWhitespace }
        return facts.joined(separator: ", ") + ". " + (words.isEmpty ? "No speech detected" : words.prefix(24).joined(separator: " "))
    }

    /// "9:30 PM", or "21:30" where that is how the time is written.
    static func timeText(_ date: Date) -> String { date.formatted(.dateTime.hour().minute()) }
}

final class GroveDayLineView: NSView {
    private var model: GroveDayLine?
    /// Oldest first, as the line runs.
    private var entries: [TranscriptEntry] = []
    private var marks: [GroveDayLineEntry] = []
    private(set) var layoutAtRest = GroveDayLineLayout(entries: [], width: 0)
    private var timeMarks: [(x: CGFloat, text: String)] = []
    /// The layout as drawn: the one at rest, or on its way there after a dictation arrives.
    private(set) var shown = GroveDayLineLayout(entries: [], width: 0)

    /// The dictation the pointer or the keys are on, by its place in the day.
    private(set) var pointed: Int?
    /// How far the line is spread around the pointer, and how far it is going to be.
    private(set) var spread: CGFloat = 0
    private var spreadGoal: CGFloat = 0
    private var spreadCenter: CGFloat = 0
    /// On a light day the open dictation is spread a little until something else is pointed at.
    private var openCenter: CGFloat?

    private var pointer: CGPoint?
    /// The pointer is on its way to the card, so the bars under its path are not pointed at.
    private var isCrossing = false
    /// The arrow keys moved last, so the pointer resting on the line does not take over.
    private var usesKeys = false
    /// After a click the card stays away until the pointer moves to another dictation.
    private var mutedID: UUID?
    private var clickX: CGFloat?
    private var isPressed = false
    private var showsFocus = false
    private var cardTask: Task<Void, Never>?

    private var arrival: (from: [ClosedRange<CGFloat>], end: CGFloat, newID: UUID, start: TimeInterval)?
    /// The newest dictation is on its way in.
    var isGrowing: Bool { arrival != nil }
    private var stopFrames: (() -> Void)?
    private var lastFrame: TimeInterval = 0
    private let quill = BrandMarkView(frame: .zero)
    private let canvas = Canvas()

    /// What the line is painted in: a layer of its own, painted only when asked. The line moves on
    /// every frame while the stage changes height, and AppKit would paint a view again each time.
    private final class Canvas: CALayer {
        var paint: @MainActor (CGContext) -> Void = { _ in }

        override func action(forKey event: String) -> CAAction? { nil }

        override func draw(in context: CGContext) {
            // Core Animation paints on the main thread, where the line is changed.
            nonisolated(unsafe) let canvas = self, context = context
            MainActor.assumeIsolated {
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                canvas.paint(context)
            }
        }
    }
    /// The times as written, kept so moving the line lays out no text.
    private var writtenTimes: [String: (string: NSAttributedString, size: CGSize)] = [:]
    private var tracking: NSTrackingArea?

    static let growth: TimeInterval = 0.42
    private static let split: CGFloat = 5
    private static let quillSize: CGFloat = 44

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !entries.isEmpty }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var focusRingType: NSFocusRingType { get { .none } set {} }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        canvas.paint = { [weak self] in self?.paint(in: $0) }
        layer?.addSublayer(canvas)
        addSubview(quill)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Today, one dictation at a time")
        setAccessibilityIdentifier("today.line")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func stop() {
        cardTask?.cancel()
        stopFrames?()
        stopFrames = nil
    }

    // MARK: Input

    var state: GroveDayLineState? { model?.state }
    var pointedID: UUID? { pointed.map { entries[$0].id } }
    private var openIndex: Int? { model?.openID.flatMap(index) }
    private func index(_ id: UUID) -> Int? { entries.lastIndex { $0.id == id } }

    func update(_ new: GroveDayLine) {
        let old = model
        model = new
        if old?.look != new.look {
            writtenTimes = [:]
            quill.setColors(barbLow: new.look.lit, barbHigh: new.look.lit, shaft: new.look.bar)
        }
        let sameEntries = old.map { $0.entries.sharesBuffer(with: new.entries) } ?? false
        if !sameEntries { replaceEntries(with: new.entries, isFirst: old == nil) }
        if !new.grows, isGrowing { finishGrowth() }
        if !sameEntries || old?.openID != new.openID { describe() }
        if !sameEntries || old?.openID != new.openID || old?.look != new.look { refresh() }
    }

    private func replaceEntries(with list: [TranscriptEntry], isFirst: Bool) {
        let before = shown, beforeIDs = entries.map(\.id), pointedBefore = pointedID
        entries = list.reversed()
        let next = entries.map(GroveDayLineEntry.init)
        guard next != marks || isFirst else { return }
        marks = next
        arrange()
        pointed = pointedBefore.flatMap(index)
        if pointed == nil, pointedBefore != nil { leave() }
        // One more at the end grows in and the rest make room. Anything else is simply there.
        guard !isFirst, let last = marks.last, marks.count > beforeIDs.count, marks.dropLast().map(\.id).suffix(beforeIDs.count).elementsEqual(beforeIDs),
              model?.look.reduceMotion == false, model?.grows == true, bounds.width > 0 else { return arrival = nil }
        arrival = (before.items.map { $0.start...max($0.start, $0.end) },
                   beforeIDs.isEmpty ? 0 : before.end, last.id, ProcessInfo.processInfo.systemUptime)
    }

    private func arrange() {
        layoutAtRest = GroveDayLineLayout(entries: marks, width: bounds.width)
        timeMarks = layoutAtRest.timeMarks().map { ($0.x, GroveDayLine.timeText($0.date)) }
        shown = layoutAtRest
        openCenter = nil
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size.width != bounds.width
        super.setFrameSize(size)
        guard changed else { return }
        arrival = nil
        arrange()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    // MARK: Moving

    /// Brings the line towards where it is going: at once under Reduce Motion or when it is
    /// there, otherwise frame by frame.
    private func refresh() {
        if model?.look.reduceMotion == true || !isMoving {
            advance(by: .infinity)
        } else if stopFrames == nil {
            lastFrame = ProcessInfo.processInfo.systemUptime
            startFrames()
        }
        redraw()
    }

    private var openGoal: CGFloat? { openIndex.map { shown.items[$0].middle } }
    private var isMoving: Bool { spread != spreadGoal || arrival != nil || (openCenter != nil && openCenter != openGoal) }

    private func startFrames() {
        // An offscreen window has no display to follow.
        if #available(macOS 14.0, *), window?.screen != nil {
            let link = displayLink(target: self, selector: #selector(frameTick))
            link.add(to: .main, forMode: .common)
            stopFrames = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(frameTick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            stopFrames = { timer.invalidate() }
        }
    }

    @objc private func frameTick() {
        let now = ProcessInfo.processInfo.systemUptime
        advance(by: min(0.05, now - lastFrame))
        lastFrame = now
        // While the bars spread, the lit one stays the one under the pointer.
        if let pointer, spreadGoal == 1, !isCrossing, !usesKeys { aim(at: shown.nearest(to: atRest(pointer.x))) }
        redraw()
        if !isMoving {
            stopFrames?()
            stopFrames = nil
        }
    }

    private func advance(by time: TimeInterval) {
        let share = CGFloat(1 - exp(-time * 24))
        spread += (spreadGoal - spread) * share
        if abs(spreadGoal - spread) < 0.004 { spread = spreadGoal }
        if let arrival {
            let done = min(1, (ProcessInfo.processInfo.systemUptime - arrival.start) / Self.growth)
            shown = done >= 1 || time == .infinity ? layoutAtRest
                : layoutAtRest.moved(from: arrival.from, end: arrival.end, by: Self.eased(done))
            if done >= 1 || time == .infinity { self.arrival = nil }
        }
        if let goal = openGoal {
            let center = openCenter ?? goal
            openCenter = abs(goal - center) < 0.3 || time == .infinity ? goal : center + (goal - center) * share
        }
    }

    private func finishGrowth() {
        arrival = nil
        shown = layoutAtRest
        refresh()
    }

    private static func eased(_ part: Double) -> CGFloat { CGFloat(1 - pow(1 - part, 3)) }

    /// How much of itself a dictation shows: all, or less while it grows in.
    private func grown(_ index: Int) -> CGFloat {
        guard let arrival, marks[index].id == arrival.newID else { return 1 }
        return Self.eased(min(1, (ProcessInfo.processInfo.systemUptime - arrival.start) / Self.growth))
    }

    /// Where the points of the line are drawn, with both spreads.
    private struct Spreads {
        let pointer: GroveDayLineLayout.Lens?
        let open: GroveDayLineLayout.Lens?

        func callAsFunction(_ x: CGFloat) -> CGFloat { (pointer?(x) ?? x) + (open?(x) ?? x) - x }
    }

    private var spreads: Spreads {
        Spreads(pointer: shown.lens(at: spreadCenter, amount: spread),
                open: shown.isDense ? nil : openCenter.flatMap { shown.lens(at: $0, amount: 0.5 * (1 - spread)) })
    }

    /// The point at rest that is drawn at `x`.
    private func atRest(_ x: CGFloat) -> CGFloat {
        let drawn = spreads
        var low = GroveDayLineLayout.leading - 4, high = shown.end + 4
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if drawn(middle) < x { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    // MARK: Pointing

    /// The dictation under `x`. The spread stays put while the pointer moves inside it and
    /// follows at its edge, so a dictation is about nine points wide however full the day is.
    private func point(at x: CGFloat, isFresh: Bool) -> Int? {
        if isFresh {
            spreadCenter = atRest(x)
        } else {
            let reach = spreadGoal > 0 ? shown.lensReach : 0, away = x - spreadCenter
            if abs(away) > reach { spreadCenter += away - (away < 0 ? -reach : reach) }
        }
        spreadCenter = max(GroveDayLineLayout.leading, min(shown.end, spreadCenter))
        spreadGoal = 1
        return shown.nearest(to: atRest(x))
    }

    /// Moves to a dictation. The card opens after a moment, or follows at once when it is open.
    private func aim(at index: Int?) {
        guard let index, index != pointed else { return }
        pointed = index
        describe()
        refresh()
        let id = entries[index].id
        cardTask?.cancel()
        if state?.cardID != nil { showCard(id) } else { openCardSoon(id) }
        if mutedID != id { mutedID = nil }
    }

    private func openCardSoon(_ id: UUID) {
        guard mutedID != id else { return }
        after(0.08) { if $0.pointedID == id { $0.showCard(id) } }
    }

    private func after(_ seconds: Double, _ act: @escaping @MainActor (GroveDayLineView) -> Void) {
        cardTask?.cancel()
        cardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            act(self)
        }
    }

    func light(_ id: UUID, _ isOn: Bool) {
        guard state?.cardID == nil, !usesKeys, pointer == nil else { return }
        guard isOn else {
            if pointedID == id { leave() }
            return
        }
        guard let index = index(id), index != pointed else { return }
        pointed = index
        spreadCenter = shown.items[index].middle
        spreadGoal = 0.7
        refresh()
    }

    /// Back to rest: no card, and only the open dictation lit.
    func leave() {
        cardTask?.cancel()
        usesKeys = false
        if let state, state.cardID != nil {
            state.cardID = nil
            state.cardPicksWord = false
            state.isCardHovered = false
            state.isCardHeld = false
        }
        pointed = nil
        spreadGoal = 0
        describe()
        refresh()
    }

    private func leaveSoon() {
        guard state?.isCardHeld != true else { return }
        after(0.2) { $0.leave() }
    }

    fileprivate func cardHoverChanged() {
        guard let state, state.cardID != nil else { return }
        if state.isCardHovered || state.isCardHeld { cardTask?.cancel() } else if pointer == nil, !usesKeys { leaveSoon() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(to: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(to: convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { pointerMoved(to: convert(event.locationInWindow, from: nil)) }

    func pointerMoved(to point: CGPoint) {
        guard !entries.isEmpty, state?.isCardHeld != true else { return }
        if let clickX {
            // A click is not followed by a card until the pointer really moves.
            guard abs(point.x - clickX) >= 6 else { return }
            self.clickX = nil
        }
        let last = pointer
        pointer = point
        cardTask?.cancel()
        usesKeys = false
        isCrossing = false
        if let last, isHeading(from: last, to: point) {
            isCrossing = true
            // If it stops short, the bar under it takes over.
            if point.y <= bars.middle + bars.reach + 4 {
                after(0.26) { view in
                    view.isCrossing = false
                    if let pointer = view.pointer { view.aim(at: view.point(at: pointer.x, isFresh: false)) }
                }
            }
            return
        }
        let found = self.point(at: point.x, isFresh: spreadGoal == 0)
        if found == pointed {
            refresh()
            if state?.cardID == nil, let pointedID { openCardSoon(pointedID) }
        } else {
            aim(at: found)
        }
    }

    /// Whether the pointer is going down to the open card, even when it hangs to one side.
    private func isHeading(from last: CGPoint, to point: CGPoint) -> Bool {
        guard let card = cardSpan else { return false }
        if point.y > bars.middle + bars.reach + 4 { return true }
        let across = point.x - last.x, down = point.y - last.y
        guard down > 0, down > abs(across) * 0.28 else { return false }
        let lands = point.x + across / down * (bounds.height + 4 - point.y)
        return lands > card.lowerBound - 30 && lands < card.upperBound + 30
    }

    /// The card's edges, from the line's leading edge.
    private var cardSpan: ClosedRange<CGFloat>? {
        guard let place = state?.cardPlace, state?.cardID != nil else { return nil }
        return place.start...(place.start + place.width)
    }

    override func mouseExited(with event: NSEvent) { pointerLeft() }

    func pointerLeft() {
        pointer = nil
        clickX = nil
        isCrossing = false
        mutedID = nil
        guard !usesKeys, state?.isCardHovered != true else { return }
        leaveSoon()
    }

    override func mouseDown(with event: NSEvent) {
        guard !entries.isEmpty else { return }
        isPressed = true
        window?.makeFirstResponder(self)
        showsFocus = false
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        click(at: point)
    }

    func click(at point: CGPoint) {
        guard let index = pointed ?? self.point(at: point.x, isFresh: spreadGoal == 0) else { return }
        let id = entries[index].id
        leave()
        mutedID = id
        clickX = point.x
        pointer = nil
        model?.onOpen(id, false)
    }

    // MARK: Card

    private func showCard(_ id: UUID) {
        placeCard(index(id))
        guard let state, state.cardID != id else { return }
        state.cardPicksWord = false
        state.cardID = id
    }

    private func placeCard(_ index: Int?) {
        guard let place = state?.cardPlace, let index else { return }
        let x = middle(of: index)
        if place.x != x { place.x = x }
        if place.lineWidth != bounds.width { place.lineWidth = bounds.width }
    }

    // MARK: Keyboard

    override func becomeFirstResponder() -> Bool {
        showsFocus = true
        canvas.setNeedsDisplay()
        return true
    }

    override func resignFirstResponder() -> Bool {
        showsFocus = false
        canvas.setNeedsDisplay()
        if usesKeys, state?.isCardHeld != true { leave() }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !isDisabled, !entries.isEmpty, modifiers.isEmpty || modifiers == .option,
              handleKey(event.keyCode, option: modifiers == .option) else { return super.keyDown(with: event) }
    }

    /// Off while a dialog is up: the line may still hold the keyboard behind it.
    var isDisabled = false

    private func handleKey(_ code: UInt16, option: Bool) -> Bool {
        let from = pointed ?? openIndex ?? entries.count - 1
        switch (code, option) {
        case (123, false), (125, false): step(to: from - 1)
        case (124, false), (126, false): step(to: from + 1)
        case (123, true): step(to: runStart(before: from))
        case (124, true): step(to: runStart(after: from))
        case (115, false): step(to: 0)
        case (119, false): step(to: entries.count - 1)
        case (36, false), (76, false), (49, false): open(from)
        case (53, false):
            guard state?.cardID != nil || pointed != nil else { return false }
            leave()
        default: return false
        }
        return true
    }

    private func open(_ index: Int) {
        let id = entries[index].id
        leave()
        model?.onOpen(id, true)
    }

    private func runStart(before index: Int) -> Int {
        let run = shown.items[index].run, first = shown.runs[run].items.lowerBound
        return index > first ? first : shown.runs[max(0, run - 1)].items.lowerBound
    }

    private func runStart(after index: Int) -> Int {
        let next = shown.items[index].run + 1
        return next < shown.runs.count ? shown.runs[next].items.lowerBound : entries.count - 1
    }

    private func step(to index: Int, showsCard: Bool = true) {
        let index = max(0, min(entries.count - 1, index))
        cardTask?.cancel()
        usesKeys = showsCard
        showsFocus = showsCard
        pointed = index
        spreadCenter = shown.items[index].middle
        spreadGoal = 1
        describe()
        refresh()
        if showsCard { showCard(entries[index].id) }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    @objc func copy(_ sender: Any?) {
        if let index = pointed ?? openIndex { model?.onCopy(entries[index].id) }
    }

    // MARK: VoiceOver

    /// The line is one adjustable element: up and down move by one dictation.
    private func describe() {
        setAccessibilityElement(!entries.isEmpty)
        guard let index = pointed ?? openIndex ?? entries.indices.last else { return }
        let entry = entries[index]
        setAccessibilityMinValue(1)
        setAccessibilityMaxValue(entries.count)
        setAccessibilityValue(index + 1)
        setAccessibilityValueDescription(GroveDayLine.spoken(entry))
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let model, let index = pointed ?? openIndex ?? entries.indices.last else { return nil }
        return model.actions(entries[index]).map { action in
            NSAccessibilityCustomAction(name: action.name) { action.perform(); return true }
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard !entries.isEmpty else { return false }
        step(to: (pointed ?? openIndex ?? entries.count - 1) + 1, showsCard: false)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard !entries.isEmpty else { return false }
        step(to: (pointed ?? openIndex ?? entries.count - 1) - 1, showsCard: false)
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let index = pointed ?? openIndex ?? entries.indices.last else { return false }
        open(index)
        return true
    }

    // MARK: Drawing

    /// Where the bars are centered, and how far a full one goes each way.
    private var bars: (middle: CGFloat, reach: CGFloat) {
        let middle = (bounds.height - 30) / 2
        return (middle, middle - 8)
    }

    /// The middle of the bar a dictation is drawn in, its own or a shared one.
    private func middle(of index: Int) -> CGFloat {
        let drawn = spreads, place = shown.place(of: index)
        let start = drawn(shown.items[place.lowerBound].start), end = drawn(shown.items[place.upperBound].end)
        if place.count > 1, (end - start) / CGFloat(place.count) < GroveDayLineLayout.roomToPart { return (start + end) / 2 }
        return (drawn(shown.items[index].start) + drawn(shown.items[index].end)) / 2
    }

    private func redraw() {
        if let scale = window?.backingScaleFactor {
            quill.pixelScale = scale
            canvas.contentsScale = scale
        }
        canvas.frame = bounds
        let size = Self.quillSize, x = entries.isEmpty ? 8 : spreads(shown.end) + 8
        quill.frame = CGRect(x: x - size * 0.1, y: bars.middle + 21 - size * 0.94, width: size, height: size)
        if state?.cardID != nil { placeCard(pointed) }
        canvas.setNeedsDisplay()
    }

    private func paint(in context: CGContext) {
        guard let model, bounds.width > 0 else { return }
        let drawn = spreads
        drawQuietStretches(context, drawn)
        if entries.isEmpty {
            let string = NSAttributedString(string: "Your day will be drawn here as you speak.",
                                            attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: model.look.text])
            string.draw(at: CGPoint(x: 66, y: bars.middle - string.size().height / 2))
        } else {
            drawBars(context, drawn)
            drawTimes(context, drawn)
        }
        if showsFocus, window?.firstResponder === self {
            context.setStrokeColor(model.look.bar.cgColor)
            context.setLineWidth(2)
            context.addPath(CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 10, cornerHeight: 10, transform: nil))
            context.strokePath()
        }
    }

    /// Faint lines through the breaks, and through the part of the day not spoken yet.
    private func drawQuietStretches(_ context: CGContext, _ drawn: Spreads) {
        guard let look = model?.look, !entries.isEmpty else { return }
        context.saveGState()
        context.setStrokeColor(look.bar.withAlphaComponent(look.quiet).cgColor)
        context.setLineWidth(1.2)
        context.setLineCap(.round)
        var from: CGFloat?
        for run in shown.runs {
            let to = drawn(run.start) - 5
            if let from, to > from { context.addLines(between: [CGPoint(x: from, y: bars.middle), CGPoint(x: to, y: bars.middle)]) }
            from = drawn(run.end) + 5
        }
        let rest = drawn(shown.end) + 8 + Self.quillSize + 4
        if bounds.width - 18 > rest { context.addLines(between: [CGPoint(x: rest, y: bars.middle), CGPoint(x: bounds.width - 14, y: bars.middle)]) }
        context.strokePath()
        context.restoreGState()
    }

    private func drawBars(_ context: CGContext, _ drawn: Spreads) {
        guard let look = model?.look else { return }
        let plain = look.bar.cgColor, lit = look.lit.cgColor
        let open = openIndex, width = shown.barWidth
        // Each dictation is filled by itself: filling the whole day as one path takes far longer.
        func add(_ item: GroveDayLineLayout.Item, height: CGFloat, isSplit: Bool, from start: CGFloat, to end: CGFloat, isLit: Bool, thick: CGFloat) {
            let pitch = (end - start) / CGFloat(item.bars.count), wide = max(1.5, min(thick, pitch * 0.58))
            // Bars by the pointer stand a little taller.
            let rise = 1 + 0.07 * spread * max(0, 1 - abs((start + end) / 2 - spreadCenter) / 60)
            let path = CGMutablePath()
            for (index, share) in item.bars.enumerated() {
                addBar(to: path, x: start + (CGFloat(index) + 0.5) * pitch,
                       half: max(2, height * bars.reach * rise * share), width: wide, isSplit: isSplit)
            }
            context.setFillColor(isLit ? lit : plain)
            context.addPath(path)
            context.fillPath()
        }
        for place in shown.places {
            let first = shown.items[place.lowerBound], last = shown.items[place.upperBound]
            let start = drawn(first.start), end = drawn(last.end)
            if place.count == 1 || (end - start) / CGFloat(place.count) >= GroveDayLineLayout.roomToPart {
                for index in place {
                    let item = shown.items[index], isLit = index == open || index == pointed
                    add(item, height: item.height * grown(index), isSplit: item.isSplit, from: drawn(item.start), to: drawn(item.end),
                        isLit: isLit, thick: width + (isLit ? 1.6 : 0.6))
                }
            } else {
                let items = shown.items[place], isLit = open.map(place.contains) == true || pointed.map(place.contains) == true
                add(first, height: items.map(\.height).max() ?? 0, isSplit: items.contains(where: \.isSplit), from: start, to: end,
                    isLit: isLit, thick: width + (isLit ? 1.2 : 0))
            }
        }
    }

    /// One bar. A dictation that didn't go in is broken in the middle. On a full day the bars are
    /// low, so the break has one size and what is left of the bar never gets too small to see.
    private func addBar(to path: CGMutablePath, x: CGFloat, half: CGFloat, width: CGFloat, isSplit: Bool) {
        func piece(_ top: CGFloat, _ bottom: CGFloat, _ width: CGFloat) {
            path.addRoundedRect(in: CGRect(x: x - width / 2, y: top - width / 2, width: width, height: bottom - top + width),
                                cornerWidth: width / 2, cornerHeight: width / 2)
        }
        let middle = bars.middle
        guard isSplit else { return piece(middle - half, middle + half, width) }
        let reach = splitReach(half), gap = shown.isDense ? Self.split : max(Self.split, max(half, 11) * 0.36)
        let wide = shown.isDense ? width + 0.3 : width
        piece(middle - reach, middle - gap, wide)
        piece(middle + gap, middle + reach, wide)
    }

    private func splitReach(_ half: CGFloat) -> CGFloat { shown.isDense ? max(half, Self.split + 5) : max(half, 11) + 2 }

    /// The lit dictation's time with a stem down to it, and the times that fit beside it.
    private func drawTimes(_ context: CGContext, _ drawn: Spreads) {
        guard let look = model?.look else { return }
        let baseline = bounds.height - 12
        var taken: [ClosedRange<CGFloat>] = [], own: ClosedRange<CGFloat>?, ownText = ""
        if let index = pointed ?? openIndex {
            let item = shown.items[index], x = middle(of: index), half = item.height * bars.reach
            let foot = bars.middle + (item.isSplit ? splitReach(half) : half) * grown(index) + 6
            context.setStrokeColor(look.lit.cgColor)
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.addLines(between: [CGPoint(x: x, y: min(foot, bounds.height - 31)), CGPoint(x: x, y: bounds.height - 24)])
            context.strokePath()
            let text = GroveDayLine.timeText(entries[index].createdAt), wide = written(text, isLit: true).size.width
            let start = max(4, min(bounds.width - wide - 4, x - wide / 2))
            write(text, at: start, middle: baseline, isLit: true)
            own = start...(start + wide)
            ownText = text
        }
        // Which times are written doesn't depend on the lit one: it only hides those it would touch.
        for mark in timeMarks {
            let text = mark.text, wide = written(text, isLit: false).size.width
            let start = min(drawn(mark.x), bounds.width - wide - 4)
            guard !taken.contains(where: { start < $0.upperBound + 16 && $0.lowerBound < start + wide + 16 }) else { continue }
            taken.append(start...(start + wide))
            if let own, text == ownText || (start < own.upperBound + 12 && own.lowerBound < start + wide + 12) { continue }
            write(text, at: start, middle: baseline, isLit: false)
        }
    }

    private func written(_ text: String, isLit: Bool) -> (string: NSAttributedString, size: CGSize) {
        let key = isLit ? text + "*" : text
        if let made = writtenTimes[key] { return made }
        let font = NSFont.monospacedDigitSystemFont(ofSize: model?.look.textSize ?? 13, weight: isLit ? .semibold : .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: (isLit ? model?.look.lit : model?.look.text) ?? .labelColor])
        let made = (string, string.size())
        writtenTimes[key] = made
        return made
    }

    private func write(_ text: String, at x: CGFloat, middle: CGFloat, isLit: Bool) {
        let made = written(text, isLit: isLit)
        made.string.draw(at: CGPoint(x: x, y: middle - made.size.height / 2))
    }
}
