#if os(macOS)
import AppKit

/// Where every piece of the overlay sits in its panel, whose size never changes on one display.
/// y grows downward from the panel's top. Pure arithmetic, so placement can be checked without
/// drawing.
///
/// The pool grows down from its top edge, or up from its bottom edge in the lower half of the
/// screen. The panel has room for both, so one can turn into the other without moving anything.
struct PoolLayout: Equatable {
    /// The room the drops to the right of the pool take.
    struct Side: Equatable {
        /// The drops the recording began with, which the pool is centred with.
        var start: CGFloat = 0
        /// The most that can stand there before this shape is gone.
        var widest: CGFloat = 0
    }

    enum Part: Hashable, CaseIterable {
        case symbol, title, secondary, appIcon, detail, keycap, action
        case time, stop, discard
    }

    /// Transparent room around the shapes for their shadows, and above the feather for its lift.
    static let margins = NSEdgeInsets(top: 12, left: 24, bottom: 30, right: 24)
    /// From the menu bar or the camera down to the tip of the feather.
    static let topGap: CGFloat = 12

    var panelSize: CGSize
    var pool: CGRect
    /// The pool from the surface of the ink down. A gathered drop hangs a little under the surface.
    var body: CGRect = .zero
    var side = Side()
    var growsUp = false
    var radius: CGFloat
    /// Where the feather's nib touches the ink.
    var nib: CGPoint
    /// The live words' text, when the pool holds them.
    var words: CGRect?
    /// Where "Back to live" goes while reading back: beside the words, at the other end from the drops.
    var backToLive: CGRect?
    static let backToLiveTitle = "Back to live"
    /// The button that folds the pool and opens it again: above its right end, where only the moving
    /// surface reaches, so it covers no word and stands as high as the feather at the most.
    var fold: CGRect?
    var frames: [Part: CGRect] = [:]

    static func measure(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    // MARK: Panel

    /// Room for a full pool of words with every drop beside it, wherever the recording began and
    /// whichever way it grows.
    static func panelSize(metrics m: OverlayMetrics, display: OverlayDisplayDescriptor) -> CGSize {
        let full = m.wordsWidth + 2 * m.wordsInset.x, side = widestSide(metrics: m, measure: measure)
        // A small pool in the middle can open to either side without moving the window.
        let width = max(full + 2 * side, 2 * full - m.miniWidth + side) + margins.left + margins.right
        let tallest = wordsHeight(lines: lineCapacity(metrics: m, display: display), metrics: m)
        let height = margins.top + m.featherRise + 2 * tallest - m.poolHeight + margins.bottom
        // An even width, so the middle is a whole point.
        return CGSize(width: min(2 * (width / 2).rounded(.up), display.visibleFrame.width), height: height.rounded(.up))
    }

    /// The edges that stay still in a panel nobody has moved: the top of a pool that grows down and
    /// the bottom of one that grows up, with a full pool's room beyond each.
    static func rest(in panelSize: CGSize, metrics m: OverlayMetrics) -> (top: CGFloat, bottom: CGFloat) {
        let top = (panelSize.height + margins.top + m.featherRise - margins.bottom - m.poolHeight) / 2
        return (top, top + m.poolHeight)
    }

    /// The panel's frame on screen while the overlay is at the top centre, in AppKit's coordinates.
    static func panelFrame(size: CGSize, metrics m: OverlayMetrics, display: OverlayDisplayDescriptor) -> CGRect {
        CGRect(x: ((display.frame.midX - size.width / 2) * 2).rounded() / 2,
               y: (display.clearTop - topGap - m.featherRise + rest(in: size, metrics: m).top - size.height).rounded(),
               width: size.width, height: size.height)
    }

    /// The panel's frame on screen for a place someone chose. It stays on that display, and has room
    /// for `group` and for whatever comes after it at the same place.
    static func panelFrame(size: CGSize, metrics m: OverlayMetrics, display: OverlayDisplayDescriptor, place: OverlayPlace, holding group: CGRect) -> CGRect {
        let widest = min(m.wordsWidth + 2 * m.wordsInset.x + widestSide(metrics: m, measure: measure), size.width - margins.left - margins.right)
        // Every narrower group at this place is inside the widest one.
        let still = OverlayRoom(display).body(at: place, size: CGSize(width: widest, height: m.poolHeight), side: Side(), rise: m.featherRise)
        let all = still.union(group)
        let rest = rest(in: size, metrics: m)
        let left = (all.midX - size.width / 2).rounded()
        return CGRect(x: max(display.visibleFrame.minX, min(left, display.visibleFrame.maxX - size.width)),
                      y: place.isLow ? group.minY - (size.height - rest.bottom) : group.maxY + rest.top - size.height,
                      width: size.width, height: size.height)
    }

    /// Lines of live words the pool grows to: six, or fewer where they would cover too much of the
    /// screen or someone made it smaller, never under three.
    static func lineCapacity(metrics m: OverlayMetrics, display: OverlayDisplayDescriptor, size: OverlaySize = OverlaySize()) -> Int {
        let room = display.visibleFrame.height * 0.28 - 2 * m.wordsInset.y
        return max(OverlayMetrics.fewestLines, min(size.mostLines, Int(room / m.wordsLineHeight)))
    }

    /// The width of the words' lines in a pool of `size`, with room beside it for every drop.
    static func wordsWidth(_ size: OverlaySize, panelSize: CGSize, metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat = PoolLayout.measure) -> CGFloat {
        min(m.wordsWidth(size), panelSize.width - margins.left - margins.right - widestSide(metrics: m, measure: measure) - 2 * m.wordsInset.x)
    }

    /// The room "Back to live" takes beside the words.
    static func backToLiveWidth(metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat = PoolLayout.measure) -> CGFloat {
        measure(backToLiveTitle, m.actionFont) + 2 * m.messageGap
    }

    static func wordsHeight(lines: Int, metrics m: OverlayMetrics) -> CGFloat {
        2 * m.wordsInset.y + CGFloat(max(1, lines)) * m.wordsLineHeight
    }

    /// The lines that what stands in for the words takes in a pool this wide.
    static func titleLines(_ content: PoolContent, width: CGFloat, metrics m: OverlayMetrics) -> Int {
        content.title.map { LiveWordsLayout.lines(of: $0, width: width, font: m.messageFont) } ?? 1
    }

    // MARK: One state

    /// - Parameters:
    ///   - lines: how many lines of live words the pool holds, or nil without them.
    ///   - chosen: how large someone made the pool, which only the words follow.
    ///   - start: what the recording began with. The pool is centred with those drops and stays
    ///     there; drops that come later join on its right.
    ///   - growsUp: the bottom edge stays still instead of the top, and the drops stand beside it.
    static func make(
        _ content: PoolContent, lines: Int?, size chosen: OverlaySize = OverlaySize(), start: PoolContent? = nil, growsUp: Bool = false,
        panelSize: CGSize, metrics m: OverlayMetrics,
        measure: (String, NSFont) -> CGFloat = PoolLayout.measure
    ) -> PoolLayout {
        let room = panelSize.width - margins.left - margins.right
        var side = sideWidth(content, metrics: m, measure: measure)
        let backWidth = backToLiveWidth(metrics: m, measure: measure)
        if lines != nil { side = max(side, m.dropGap + backWidth) }
        var widest = side
        if content.shape == .voice {
            // The time joins a hold after 10 seconds and gets wider for the last minute.
            var last = content
            (last.time, last.isCountdown) = ("0:00 left", true)
            widest = max(widest, sideWidth(last, metrics: m, measure: measure))
        }
        var size: CGSize
        var frames: [Part: CGRect] = [:]
        var words: CGSize?
        switch content.shape {
        case .gathered:
            size = CGSize(width: m.gatheredSize, height: m.gatheredSize)
        case .voice:
            if let lines {
                let text = CGSize(width: wordsWidth(chosen, panelSize: panelSize, metrics: m, measure: measure), height: CGFloat(max(1, lines)) * m.wordsLineHeight)
                words = text
                size = CGSize(width: text.width + 2 * m.wordsInset.x, height: wordsHeight(lines: lines, metrics: m))
                // What stands in for the words sits on their first lines.
                let taken = CGFloat(titleLines(content, width: text.width, metrics: m)), height = taken * ceil(m.messageFont.ascender - m.messageFont.descender)
                frames[.title] = CGRect(x: m.wordsInset.x, y: m.wordsInset.y + ((taken * m.wordsLineHeight - height) / 2).rounded(),
                                        width: text.width, height: height)
            } else {
                size = CGSize(width: m.miniWidth, height: m.poolHeight)
            }
        case .message:
            (size, frames) = message(content, room: min(room, m.wordsWidth + 2 * m.wordsInset.x), metrics: m, measure: measure)
        }

        // The pool and its drops are centred together, except a gathered drop, which falls from the
        // middle.
        let centred = content.shape == .gathered ? 0 : sideWidth(start ?? content, metrics: m, measure: measure)
        let left = min((panelSize.width - size.width - centred) / 2,
                       content.shape == .gathered ? .infinity : panelSize.width - margins.right - size.width - side)
        // The gathered drop hangs from the nib, so its round part is lower than a pool's top.
        let hang = content.shape == .gathered ? m.gatheredTip : 0
        let rest = rest(in: panelSize, metrics: m)
        let top = growsUp ? rest.bottom - size.height - hang : rest.top
        let pool = CGRect(origin: CGPoint(x: left.rounded(), y: top + hang), size: size)
        for (part, frame) in frames { frames[part] = frame.offsetBy(dx: pool.minX, dy: pool.minY) }

        // × keeps its distance from the gathered drop, so the two don't read as a pair of buttons.
        var x = content.shape == .gathered ? pool.maxX + 2 * m.dropGap : pool.maxX
        // Beside the edge that stays still, so Stop never moves away from the pointer.
        let y = content.shape != .voice ? (pool.midY - m.poolHeight / 2).rounded() : growsUp ? rest.top : top
        for (part, width) in sideDrops(content, metrics: m, measure: measure) {
            frames[part] = CGRect(x: x + m.dropGap, y: y, width: width, height: m.poolHeight)
            x += m.dropGap + width
        }
        widest = max(widest, x - pool.maxX)
        let nib = content.shape == .gathered
            ? CGPoint(x: pool.midX - 1, y: top + m.nib.y)
            : CGPoint(x: pool.minX + m.nib.x, y: pool.minY + m.nib.y)
        // The gathered drop is narrower than its feather.
        if content.showsFeather { widest = max(widest, nib.x + m.featherSize - pool.maxX) }
        return PoolLayout(
            panelSize: panelSize, pool: pool, body: CGRect(x: pool.minX, y: top, width: pool.width, height: pool.maxY - top),
            side: Side(start: centred, widest: widest), growsUp: growsUp, radius: min(size.height / 2, m.cornerRadius), nib: nib,
            words: words.map { CGRect(origin: CGPoint(x: pool.minX + m.wordsInset.x, y: pool.minY + m.wordsInset.y), size: $0) },
            backToLive: words.map { _ in CGRect(x: pool.maxX + m.dropGap, y: growsUp ? pool.minY : pool.maxY - m.poolHeight, width: backWidth, height: m.poolHeight) },
            fold: content.resizes ? CGRect(x: pool.maxX - m.foldSize, y: pool.minY - m.dropGap - m.foldSize, width: m.foldSize, height: m.foldSize) : nil,
            frames: frames
        )
    }

    /// The same pieces elsewhere in the panel.
    func offset(x dx: CGFloat, y dy: CGFloat) -> PoolLayout {
        guard dx != 0 || dy != 0 else { return self }
        var moved = self
        moved.pool = pool.offsetBy(dx: dx, dy: dy)
        moved.body = body.offsetBy(dx: dx, dy: dy)
        moved.nib = CGPoint(x: nib.x + dx, y: nib.y + dy)
        moved.words = words?.offsetBy(dx: dx, dy: dy)
        moved.backToLive = backToLive?.offsetBy(dx: dx, dy: dy)
        moved.fold = fold?.offsetBy(dx: dx, dy: dy)
        moved.frames = frames.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        return moved
    }

    private static func sideDrops(
        _ content: PoolContent, metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat
    ) -> [(Part, CGFloat)] {
        var drops: [(Part, CGFloat)] = []
        let inset = 2 * m.dropGap + m.dropGap
        if let time = content.time {
            // Wide enough for "00:00" from the start, so the drops after it never move.
            let widest = content.isCountdown ? "0:00 left" : (time.count > 4 ? "00:00" : "0:00")
            drops.append((.time, measure(widest, m.labelFont) + inset))
        }
        if content.showsStop { drops.append((.stop, measure("Stop", m.labelFont) + inset + m.dropGap)) }
        if content.showsDiscard { drops.append((.discard, m.poolHeight)) }
        return drops
    }

    private static func widestSide(metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat) -> CGFloat {
        sideWidth(PoolContent(shape: .voice, time: "0:00 left", isCountdown: true, showsStop: true, showsDiscard: true), metrics: m, measure: measure)
    }

    private static func sideWidth(_ content: PoolContent, metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat) -> CGFloat {
        sideDrops(content, metrics: m, measure: measure).reduce(0) { $0 + $1.1 + m.dropGap }
    }

    /// The size of a message and the frames inside it, from its own top left corner.
    private static func message(
        _ content: PoolContent, room: CGFloat, metrics m: OverlayMetrics, measure: (String, NSFont) -> CGFloat
    ) -> (CGSize, [Part: CGRect]) {
        let lineHeight = ceil(m.messageFont.ascender - m.messageFont.descender)
        let small = m.messageGap * 2 / 3
        // Left to right: the part, its size and the gap before it. The secondary words give way
        // first. A title that is still too long goes on more lines, so a problem is never cut short.
        var row: [(part: Part, size: CGSize, gap: CGFloat)] = []
        func add(_ part: Part, _ width: CGFloat, _ height: CGFloat, gap: CGFloat) {
            row.append((part, CGSize(width: width, height: height), row.isEmpty ? 0 : gap))
        }
        if content.symbol != nil { add(.symbol, lineHeight, lineHeight, gap: 0) }
        if let title = content.title { add(.title, measure(title, m.messageFont), lineHeight, gap: small) }
        if content.showsAppIcon { add(.appIcon, lineHeight, lineHeight, gap: small) }
        if let secondary = content.appName ?? content.secondary {
            add(.secondary, measure(secondary, m.detailFont), lineHeight, gap: content.showsAppIcon ? small / 2 : small)
        }
        if let key = content.keyHint { add(.keycap, measure(key, m.actionFont) + m.messageGap, m.actionHeight, gap: m.messageGap) }
        if let action = content.action { add(.action, measure(action, m.actionFont) + 2 * m.messageGap, m.actionHeight, gap: m.messageGap) }

        let ends = content.action == nil && content.keyHint == nil ? 2 * m.messageInset : m.messageInset + (m.messageHeight - m.actionHeight) / 2 + 1
        var width = row.reduce(ends) { $0 + $1.size.width + $1.gap }
        for part in [Part.secondary, .title] where width > room {
            guard let index = row.firstIndex(where: { $0.part == part }) else { continue }
            let given = min(width - room, row[index].size.width - lineHeight)
            row[index].size.width -= given
            width -= given
            if part == .title {
                row[index].size.height = CGFloat(titleLines(content, width: row[index].size.width, metrics: m)) * lineHeight
            }
        }
        let height = m.messageHeight + (row.first { $0.part == .title }.map { $0.size.height - lineHeight } ?? 0)
        var size = CGSize(width: width, height: height)
        var frames: [Part: CGRect] = [:]
        var x = m.messageInset
        for (part, itemSize, gap) in row {
            x += gap
            frames[part] = CGRect(x: x, y: ((height - itemSize.height) / 2).rounded(), width: itemSize.width, height: itemSize.height)
            x += itemSize.width
        }
        if let detail = content.detail {
            size.width = min(room, max(width, measure(detail, m.detailFont) + 2 * m.messageInset))
            let y = (frames[.title]?.maxY ?? m.messageInset) + 3
            frames[.detail] = CGRect(x: m.messageInset, y: y, width: size.width - 2 * m.messageInset, height: lineHeight)
            size.height = y + lineHeight + (m.messageHeight - lineHeight) / 2
        }
        return (size, frames)
    }
}
#endif
