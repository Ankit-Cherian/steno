#if os(macOS)
import AppKit

/// One of the small pieces beside or inside the pool: the time, Stop and × are drops of their own;
/// an action and a key stand inside it. A button answers on press, takes the first click and never
/// takes focus from the app in front.
@MainActor
final class PoolControl: NSControl {
    enum Style {
        case time, stop, discard
        case action, keycap
        /// Folds the pool, or opens it.
        case fold

        var isButton: Bool { self == .stop || self == .discard || self == .action || self == .fold }
        var isDrop: Bool { self == .time || self == .stop || self == .discard || self == .fold }
    }

    let style: Style
    var title = "" { didSet { if title != oldValue { needsDisplay = true } } }
    var pressAction: (() -> Void)?
    var labelFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold) { didSet { if labelFont != oldValue { needsDisplay = true } } }
    /// The time while it counts down.
    var isCaution = false { didSet { if isCaution != oldValue { needsDisplay = true } } }
    /// Smaller and softer, for × beside the drop that is working. It takes presses over its whole frame.
    var isQuiet = false { didSet { if isQuiet != oldValue { needsDisplay = true } } }
    /// The fold button while the pool is folded: it opens it.
    var opens = false { didSet { if opens != oldValue { needsDisplay = true } } }
    private var colors = InkColors(.forest)
    private let surface: InkSurface?
    private let glyph = CALayer()
    private var isHovered = false { didSet { needsDisplay = true } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(style: Style) {
        self.style = style
        surface = style.isDrop ? InkSurface() : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        if let surface { layer?.addSublayer(surface) }
        glyph.stopImplicitActions()
        layer?.addSublayer(glyph)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if style == .keycap {
            setAccessibilityElement(false)
        } else {
            setAccessibilityElement(true)
            setAccessibilityRole(style.isButton ? .button : .staticText)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityValue() -> Any? { style == .time ? title : nil }

    func apply(_ colors: InkColors, reduceTransparency: Bool, fading: Bool = false) {
        surface?.apply(colors, reduceTransparency: reduceTransparency, fading: fading)
        guard colors != self.colors else { return }
        self.colors = colors
        needsDisplay = true
    }

    // MARK: Drawing

    override func updateLayer() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface?.set(shapeBounds, radius: shapeBounds.height / 2, moving: false)
        glyph.frame = bounds
        let scale = window?.backingScaleFactor ?? 2
        glyph.contentsScale = scale
        glyph.contents = drawing(scale: scale)
        CATransaction.commit()
    }

    private var shapeBounds: CGRect { isQuiet ? bounds.insetBy(dx: bounds.height / 7, dy: bounds.height / 7) : bounds }

    /// The fill of an inner control or a pressed drop, and the words or the ×, as one image.
    private func drawing(scale: CGFloat) -> CGImage? {
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

        let shape = NSBezierPath(roundedRect: shapeBounds, xRadius: shapeBounds.height / 2, yRadius: shapeBounds.height / 2)
        switch style {
        case .action:
            NSColor(hex: colors.live).setFill()
            shape.fill()
        case .keycap:
            NSColor.white.withAlphaComponent(0.14).setFill()
            shape.fill()
        case .time, .stop, .discard, .fold: break
        }
        if style.isButton, isHovered || isPressed {
            NSColor.white.withAlphaComponent(isPressed ? 0.24 : 0.12).setFill()
            shape.fill()
        }
        let ink = NSColor(hex: isCaution ? StenoStatusColor.caution : style == .action ? colors.onLive : style == .stop ? colors.live : isQuiet ? colors.secondary : colors.text)
        if style == .discard {
            let arm = shapeBounds.height * 3.6 / 28
            let cross = NSBezierPath()
            for up in [CGFloat(1), -1] {
                cross.move(to: NSPoint(x: bounds.midX - arm, y: bounds.midY - arm * up))
                cross.line(to: NSPoint(x: bounds.midX + arm, y: bounds.midY + arm * up))
            }
            cross.lineWidth = shapeBounds.height * 1.7 / 28
            cross.lineCapStyle = .round
            ink.setStroke()
            cross.stroke()
        } else if style == .fold {
            // A bar for a pool with no words, and lines for the words coming back.
            let unit = shapeBounds.height / 24
            let bars = NSBezierPath()
            for (width, y) in opens ? [(10, 3.6), (10, 0), (6, -3.6)] : [(9, 0)] as [(CGFloat, CGFloat)] {
                bars.move(to: NSPoint(x: bounds.midX - 5 * unit, y: bounds.midY + y * unit))
                bars.line(to: NSPoint(x: bounds.midX + (width - 5) * unit, y: bounds.midY + y * unit))
            }
            bars.lineWidth = 1.6 * unit
            bars.lineCapStyle = .round
            ink.setStroke()
            bars.stroke()
        } else {
            let text = NSAttributedString(string: title, attributes: [.font: labelFont, .foregroundColor: ink])
            let size = text.size()
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        }
        return context.makeImage()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if glyph.contentsScale != window?.backingScaleFactor { needsDisplay = true }
    }

    // MARK: Pressing

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard style.isButton else { return }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
    }

    override func mouseDown(with event: NSEvent) {
        guard canPress else { return }
        // On press, not release: the overlay is up only briefly.
        isPressed = true
        pressAction?()
    }

    override func mouseUp(with event: NSEvent) { isPressed = false }
    override func performClick(_ sender: Any?) { if canPress { pressAction?() } }
    override func accessibilityPerformPress() -> Bool {
        guard canPress else { return false }
        pressAction?()
        return true
    }

    private var canPress: Bool { style.isButton && isEnabled && !isHidden }

    /// Shows or hides the control, and lets it be pressed only while it shows.
    func setShown(_ shown: Bool) {
        isHidden = !shown
        isEnabled = shown
        if !shown {
            isHovered = false
            isPressed = false
        }
    }
}
#endif
