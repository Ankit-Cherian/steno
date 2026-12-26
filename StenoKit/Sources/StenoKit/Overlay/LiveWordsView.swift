#if os(macOS)
import AppKit
import QuartzCore

/// The live words in the pool. Each line is one text layer drawn once; turning a page or scrolling
/// moves the strip that holds them, on the render server. Only the lines near the pool have layers.
@MainActor
final class LiveWordsView: NSView {
    private let clip = CALayer()
    private let strip = CALayer()
    /// Dissolves a line as it passes the top or the bottom, so none is cut through its letters.
    private let edges = CAGradientLayer()
    private let thumb = CALayer()
    private var lineLayers: [Int: CATextLayer] = [:]
    private(set) var lines = LiveWordsLayout(width: 1, font: .systemFont(ofSize: 14.5))
    private(set) var page = LiveWordsPage()
    private(set) var words = LiveTranscriptWords()

    private(set) var capacity = OverlayMetrics.mostLines
    private var lineHeight: CGFloat = 21
    private var color = NSColor.white
    var reduceMotion = false
    /// Where in the text the reader is, while reading back. It holds at every width.
    private var readPlace: Int?
    /// The reader started or stopped reading back.
    var readingChanged: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clip.masksToBounds = true
        clip.addSublayer(strip)
        edges.colors = [NSColor.clear, .white, .white, .clear].map(\.cgColor)
        clip.mask = edges
        thumb.cornerRadius = 1.5
        thumb.backgroundColor = NSColor.white.withAlphaComponent(0.34).cgColor
        thumb.isHidden = true
        for layer in [clip, strip, edges, thumb] as [CALayer] { layer.stopImplicitActions() }
        clip.addSublayer(thumb)
        layer?.addSublayer(clip)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Live words")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func accessibilityValue() -> Any? { words.text }

    /// Lines the words take, up to what fits.
    var visibleLines: Int { max(1, min(capacity, lines.count)) }
    var isEmpty: Bool { lines.count == 0 }

    // MARK: Content

    /// Sets the text's measure. Returns whether the words are on other lines now.
    @discardableResult
    func configure(width: CGFloat, font: NSFont, lineHeight: CGFloat, capacity: Int, color: NSColor) -> Bool {
        let isReset = width != lines.width || font != lines.font || lineHeight != self.lineHeight || capacity != self.capacity
        guard isReset || color != self.color else { return false }
        if font != lines.font || color != self.color || lineHeight != self.lineHeight { removeLines() }
        (self.lineHeight, self.capacity, self.color) = (lineHeight, capacity, color)
        if font != lines.font {
            lines = LiveWordsLayout(width: width, font: font)
            lines.update(words)
        } else {
            lines.setWidth(width)
        }
        if isReset {
            // The newest words stay in view, or the ones being read back.
            page = LiveWordsPage(lines: lines.count, capacity: capacity, reading: readPlace.map { CGFloat(lines.line(at: $0)) })
            strip.removeAllAnimations()
        }
        showLines(moving: false, arriving: false)
        return isReset
    }

    /// The words keep up while they are away, so they can come back at once.
    func setShown(_ shown: Bool) {
        guard shown == isHidden else { return }
        isHidden = !shown
        if shown { showLines(moving: false, arriving: false) } else { removeLines() }
    }

    func show(_ words: LiveTranscriptWords) {
        guard lines.update(words) else { return }
        self.words = words
        let wasReading = page.isReadingBack
        let before = page.top
        page.follow(lines: lines.count, capacity: capacity)
        if !page.isReadingBack { readPlace = nil }
        showLines(moving: page.top != before)
        if wasReading != page.isReadingBack { readingChanged?() }
    }

    func clear() {
        words = LiveTranscriptWords()
        lines = LiveWordsLayout(width: lines.width, font: lines.font)
        page = LiveWordsPage()
        readPlace = nil
        removeLines()
        thumb.isHidden = true
        strip.removeAllAnimations()
        strip.position = .zero
    }

    /// The pool grew upward by `distance`: the lines rise with its top edge.
    func rise(by distance: CGFloat) {
        let shown = strip.presentation()?.position ?? strip.position
        strip.move("position", from: CGPoint(x: shown.x, y: shown.y + distance), to: strip.position, duration: InkMotion.shape)
    }

    /// The pool eases from `old` to `new`. Words stay inside the ink on its way.
    func follow(from old: CGRect, to new: CGRect, over duration: TimeInterval) {
        edges.ease(from: old, to: new, over: duration)
    }

    func stayInPlace() { edges.removeAllAnimations() }

    /// Lets the first click on another app's desk pick the overlay up.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func backToLive() {
        guard page.isReadingBack else { return }
        page.backToLive()
        readPlace = nil
        showLines(moving: true)
        readingChanged?()
    }

    override func scrollWheel(with event: NSEvent) {
        guard page.liveTop > 0 else { return }
        let points = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * lineHeight
        scroll(byLines: -points / lineHeight)
    }

    func scroll(byLines distance: CGFloat) {
        guard page.liveTop > 0, distance != 0 else { return }
        let wasReading = page.isReadingBack
        page.scroll(by: distance)
        readPlace = page.isReadingBack ? lines.start(ofLine: Int(page.top.rounded())) : nil
        strip.removeAllAnimations()
        showLines(moving: false)
        if wasReading != page.isReadingBack { readingChanged?() }
    }

    // MARK: Layers

    /// `bounds` is the whole pool; the text sits `inset` inside it.
    var inset = CGPoint(x: 19, y: 9) { didSet { needsLayout = true } }

    /// The pool's corners, which the scroll bar stays clear of.
    var cornerRadius: CGFloat = 15 { didSet { needsLayout = true } }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The lines at rest are inside the inset; only passing ones reach the soft edges.
        clip.frame = bounds
        clip.bounds.origin.y = -inset.y
        edges.frame = clip.bounds
        let edge = bounds.height > 0 ? min(0.5, (inset.y + 2) / bounds.height) : 0
        edges.locations = [NSNumber(value: Double(edge / 4)), NSNumber(value: Double(edge)), NSNumber(value: Double(1 - edge)), NSNumber(value: Double(1 - edge / 4))]
        placeThumb()
        CATransaction.commit()
    }

    private func removeLines() {
        for line in lineLayers.values { line.removeFromSuperlayer() }
        lineLayers = [:]
    }

    private func showLines(moving: Bool, arriving: Bool = true) {
        guard !isHidden else { return }
        let shownTop = strip.presentation().map { -$0.position.y / lineHeight } ?? page.top
        let from = moving ? min(shownTop, page.top) : page.top
        let to = moving ? max(shownTop, page.top) : page.top
        let range = max(0, Int(from.rounded(.down)) - 1)..<max(0, min(lines.count, Int(to.rounded(.up)) + capacity + 1))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, line) in lineLayers where !range.contains(index) {
            line.removeFromSuperlayer()
            lineLayers[index] = nil
        }
        for index in range {
            let text = lines[index]
            let line = lineLayers[index] ?? makeLine()
            lineLayers[index] = line
            let frame = CGRect(x: inset.x, y: CGFloat(index) * lineHeight + lineOffset, width: lines.width + 2, height: lineHeight)
            if line.frame != frame { line.frame = frame }
            guard (line.string as? NSAttributedString)?.string != text else { continue }
            line.alignmentMode = lines.isRightToLeft ? .right : .left
            line.string = NSAttributedString(string: text, attributes: [.font: lines.font, .foregroundColor: color])
            if arriving, !reduceMotion {
                // New words arrive in place; the ones already there don't move.
                let arrive = CATransition()
                arrive.duration = 0.16
                line.add(arrive, forKey: "arrive")
            }
        }
        for (index, line) in lineLayers {
            let opacity = Float(share(of: index))
            guard line.opacity != opacity else { continue }
            if moving, !reduceMotion { line.move("opacity", from: line.presentation()?.opacity ?? line.opacity, to: opacity, duration: 0.2) }
            line.opacity = opacity
        }
        let target = CGPoint(x: 0, y: -page.top * lineHeight)
        if moving {
            if reduceMotion {
                let turn = CATransition()
                turn.duration = 0.15
                clip.add(turn, forKey: "turn")
            } else {
                strip.move("position", from: strip.presentation()?.position ?? strip.position, to: target, duration: 0.32)
            }
        }
        strip.position = target
        placeThumb()
        CATransaction.commit()
    }

    /// How much of a line shows: all of it inside the pool, fading as it passes the top or the bottom.
    private func share(of index: Int) -> CGFloat {
        let above = page.top - CGFloat(index), below = CGFloat(index) - page.top - CGFloat(capacity - 1)
        return min(1, max(0, 1 - max(above, below) * 1.6))
    }

    /// Centres the font's own line in the line height.
    private var lineOffset: CGFloat {
        ((lineHeight - (lines.font.ascender - lines.font.descender + lines.font.leading)) / 2).rounded(.down)
    }

    private func makeLine() -> CATextLayer {
        let line = CATextLayer()
        line.stopImplicitActions()
        line.anchorPoint = .zero
        line.contentsScale = window?.backingScaleFactor ?? 2
        strip.addSublayer(line)
        return line
    }

    private func placeThumb() {
        thumb.isHidden = page.liveTop == 0
        guard page.liveTop > 0 else { return }
        let track = bounds.height - 2 * cornerRadius
        let height = max(14, track * CGFloat(capacity) / CGFloat(page.liveTop + capacity))
        thumb.frame = CGRect(x: bounds.width - 7, y: cornerRadius - inset.y + (track - height) * page.top / CGFloat(page.liveTop), width: 3, height: height)
    }

    override func layout() {
        super.layout()
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        // Another display of the same sharpness needs nothing drawn again.
        for line in lineLayers.values where line.contentsScale != scale {
            line.contentsScale = scale
            line.setNeedsDisplay()
        }
    }

    #if DEBUG
    var layerCount: Int { lineLayers.count }
    /// Where words can be seen at this moment, in the pool's coordinates.
    var shownRect: CGRect? { edges.presentation().map { $0.frame.offsetBy(dx: frame.minX, dy: frame.minY + inset.y) } }
    var lineScales: Set<CGFloat> { Set(lineLayers.values.map(\.contentsScale)) }
    var shownLines: [String] {
        let top = Int(page.top.rounded())
        return (top..<min(lines.count, top + capacity)).map { lines[$0] }
    }
    #endif
}
#endif
