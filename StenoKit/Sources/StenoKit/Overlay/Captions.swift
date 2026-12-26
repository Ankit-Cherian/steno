#if os(macOS)
import AppKit
import QuartzCore

/// Where captions go on a display and how large they are.
struct CaptionsLayout: Equatable {
    static let lines = 2
    /// Room around the text for its dark edge and shadow.
    static let margin: CGFloat = 12
    private static let gapAboveDock: CGFloat = 26

    var pointSize: CGFloat
    var lineHeight: CGFloat
    var textWidth: CGFloat
    /// The window, in AppKit's coordinates.
    var frame: CGRect

    init(display: OverlayDisplayDescriptor, textScale: CGFloat) {
        let area = display.visibleFrame
        pointSize = ((area.width < 700 ? 22 : 27) * textScale).rounded()
        lineHeight = (pointSize * 1.4).rounded()
        // The same width for every caption, so the left edge never moves.
        textWidth = min(640 * textScale, area.width - 2 * (Self.gapAboveDock + Self.margin)).rounded(.down)
        let size = CGSize(width: textWidth + 2 * Self.margin, height: CGFloat(Self.lines) * lineHeight + 2 * Self.margin)
        // The visible frame ends at the Dock.
        frame = CGRect(x: (area.midX - size.width / 2).rounded(), y: area.minY + Self.gapAboveDock - Self.margin,
                       width: size.width, height: size.height)
    }

    var font: NSFont { .systemFont(ofSize: pointSize, weight: .bold) }
}

/// Two steady lines of the live words at the bottom of the screen: white, with a dark edge in the
/// chosen color so they read over anything.
@MainActor
final class CaptionsView: NSView {
    private let strip = CALayer()
    private var lineLayers: [Int: CaptionLine] = [:]
    private(set) var lines = LiveWordsLayout(width: 1, font: .systemFont(ofSize: 27, weight: .bold))
    private(set) var page = LiveWordsPage()
    private(set) var words = LiveTranscriptWords()
    private var placement = CaptionsLayout(display: .fallback, textScale: 1)
    private var edgeColor: UInt32 = 0
    private var reduceMotion = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        strip.stopImplicitActions()
        strip.shadowOpacity = 0.55
        strip.shadowRadius = 5
        strip.shadowOffset = .zero
        layer?.addSublayer(strip)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Captions")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func accessibilityValue() -> Any? { words.text }
    var isEmpty: Bool { lines.count == 0 }

    func configure(_ newLayout: CaptionsLayout, edge: UInt32, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        guard newLayout != placement || edge != edgeColor || lines.width != newLayout.textWidth else { return }
        (placement, edgeColor) = (newLayout, edge)
        strip.shadowColor = NSColor(hex: edge).cgColor
        lines = LiveWordsLayout(width: newLayout.textWidth, font: newLayout.font)
        lines.update(words)
        page = LiveWordsPage()
        page.follow(lines: lines.count, capacity: CaptionsLayout.lines)
        removeLines()
        showLines(moving: false)
    }

    func show(_ words: LiveTranscriptWords) {
        guard lines.update(words) else { return }
        self.words = words
        let before = page.liveTop
        page.follow(lines: lines.count, capacity: CaptionsLayout.lines)
        showLines(moving: page.liveTop != before && !isHidden)
    }

    func clear() {
        words = LiveTranscriptWords()
        lines = LiveWordsLayout(width: lines.width, font: lines.font)
        page = LiveWordsPage()
        removeLines()
        strip.removeAllAnimations()
        strip.position = .zero
    }

    private func removeLines() {
        for line in lineLayers.values { line.removeFromSuperlayer() }
        lineLayers = [:]
    }

    private func showLines(moving: Bool) {
        // The line that just went up stays while it fades, so the words slide rather than jump.
        let range = max(0, page.liveTop - (moving ? 1 : 0))..<max(0, lines.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, line) in lineLayers where !range.contains(index) {
            line.removeFromSuperlayer()
            lineLayers[index] = nil
        }
        for index in range {
            let line = lineLayers[index] ?? CaptionLine()
            if line.superlayer == nil { strip.addSublayer(line) }
            lineLayers[index] = line
            line.frame = CGRect(x: CaptionsLayout.margin, y: CaptionsLayout.margin + CGFloat(index) * placement.lineHeight,
                                width: placement.textWidth, height: placement.lineHeight)
            line.show(lines[index], font: lines.font, edge: edgeColor, rightToLeft: lines.isRightToLeft)
            if index < page.liveTop, line.opacity == 1 {
                line.opacity = 0
                line.move("opacity", from: 1, to: 0, duration: InkMotion.leave)
            }
        }
        let target = CGPoint(x: 0, y: -CGFloat(page.liveTop) * placement.lineHeight)
        if moving, reduceMotion {
            strip.crossFade(InkMotion.reducedFade)
        } else if moving {
            strip.move("position", from: strip.presentation()?.position ?? strip.position, to: target, duration: 0.24)
        }
        strip.position = target
        CATransaction.commit()
    }

    #if DEBUG
    var shownLines: [String] { (page.liveTop..<lines.count).map { lines[$0] } }
    #endif
}

/// One line, drawn as outlines: the letters in white over the same letters with a wide, rounded
/// edge. Stroked text would leave spikes on the sharp corners of letters such as y.
private final class CaptionLine: CALayer {
    private let edge = CAShapeLayer()
    private let letters = CAShapeLayer()
    private var text = ""

    override init() {
        super.init()
        edge.lineJoin = .round
        edge.fillColor = nil
        letters.fillColor = .white
        for layer in [edge, letters] {
            layer.stopImplicitActions()
            addSublayer(layer)
        }
        stopImplicitActions()
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ newText: String, font: NSFont, edge color: UInt32, rightToLeft: Bool) {
        guard newText != text else { return }
        text = newText
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: newText, attributes: [.font: font]))
        let baseline = ((bounds.height + font.ascender + font.descender) / 2).rounded()
        let start = rightToLeft ? bounds.width - CTLineGetTypographicBounds(line, nil, nil, nil) : 0
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &positions)
            // The run's own font, which differs where the caption font has no such letter.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = (attributes[kCTFontAttributeName] as? NSFont) ?? font
            for (glyph, position) in zip(glyphs, positions) {
                guard let outline = CTFontCreatePathForGlyph(runFont as CTFont, glyph, nil) else { continue }
                path.addPath(outline, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: start + position.x, ty: baseline - position.y))
            }
        }
        edge.strokeColor = NSColor(hex: color).cgColor
        edge.lineWidth = font.pointSize * 0.24
        edge.path = path
        letters.path = path
    }
}

/// The captions' window. It passes every click through and is never key.
@MainActor
final class Captions {
    let view = CaptionsView(frame: .zero)
    private(set) var panel: OverlayPanel?
    private(set) var isShown = false
    private var generation = 0

    var frame: CGRect? { panel?.frame }

    func place(on display: OverlayDisplayDescriptor, color: StenoColor, preferences: OverlayAccessibilityPreferences) {
        let layout = CaptionsLayout(display: display, textScale: OverlayMetrics(preferredBodyPointSize: preferences.preferredBodyPointSize).textScale)
        let panel = panel ?? makePanel(layout.frame.size)
        self.panel = panel
        if panel.frame != layout.frame { panel.setFrame(layout.frame, display: false) }
        view.configure(layout, edge: color.palette.pillLow, reduceMotion: preferences.reduceMotion)
    }

    /// Appears with its first words and not before, so nothing empty ever shows.
    func show(_ words: LiveTranscriptWords, offscreen: Bool) {
        view.show(words)
        guard !view.isEmpty, !isShown else { return }
        isShown = true
        generation += 1
        view.layer?.removeAnimation(forKey: "opacity")
        view.layer?.opacity = 1
        if !offscreen { panel?.orderFrontRegardless() }
    }

    func hide(fading: Bool) {
        guard isShown else { return view.clear() }
        isShown = false
        generation += 1
        let current = generation
        guard fading, let layer = view.layer else { return leave() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { if let self, self.generation == current { self.leave() } }
        }
        layer.move("opacity", from: 1, to: 0, duration: InkMotion.leave)
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
    }

    private func leave() {
        panel?.orderOut(nil)
        view.clear()
    }

    private func makePanel(_ size: CGSize) -> OverlayPanel {
        let panel = OverlayPanel(contentView: view, size: size)
        panel.ignoresMouseEvents = true
        return panel
    }
}
#endif
