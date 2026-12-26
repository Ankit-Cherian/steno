#if os(macOS)
import AppKit
import QuartzCore

/// The colors of one piece of the overlay.
struct InkColors: Equatable {
    var top: UInt32
    var low: UInt32
    var text: UInt32
    var secondary: UInt32
    /// The surface line, and what can be pressed.
    var live: UInt32
    var onLive: UInt32
    var increaseContrast = false

    init(_ color: StenoColor, isNotice: Bool = false, increaseContrast: Bool = false) {
        let palette = color.palette
        top = isNotice ? StenoStatusColor.noticeTop : palette.pillTop
        low = isNotice ? StenoStatusColor.noticeLow : palette.pillLow
        text = isNotice ? StenoStatusColor.noticeText : palette.cream
        secondary = isNotice || increaseContrast ? text : palette.subtext
        live = palette.live
        onLive = palette.onCream
        self.increaseContrast = increaseContrast
    }
}

/// A piece of ink with rounded corners: the pool, or a drop beside it.
final class InkSurface: CALayer {
    private let shade = CALayer()
    let body = CAGradientLayer()
    private(set) var rect = CGRect.zero

    override init() {
        super.init()
        shade.shadowColor = NSColor.black.cgColor
        shade.shadowOpacity = 0.32
        shade.shadowRadius = 9
        // The drop is in the path. A window and an offscreen render read a shadow's offset differently.
        shade.shadowOffset = .zero
        body.startPoint = CGPoint(x: 0.5, y: 0)
        body.endPoint = CGPoint(x: 0.5, y: 1)
        for layer in [self, shade, body] { layer.stopImplicitActions() }
        addSublayer(shade)
        addSublayer(body)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// - Parameter fading: changes from the colors that were showing, so gray turns into ink.
    func apply(_ colors: InkColors, reduceTransparency: Bool, fading: Bool = false) {
        let new = [NSColor(hex: colors.top).cgColor, NSColor(hex: colors.low).cgColor]
        if fading { body.move("colors", from: body.presentation()?.colors ?? body.colors, to: new, duration: InkMotion.shape) }
        body.colors = new
        body.borderWidth = colors.increaseContrast ? 1 : 0.75
        body.borderColor = colors.increaseContrast ? NSColor(hex: colors.text, alpha: 0.6).cgColor
            : NSColor.white.withAlphaComponent(0.12).cgColor
        shade.shadowOpacity = reduceTransparency ? 0 : 0.32
    }

    /// Follows the pointer that resizes it: the width at once, and a line more or less eased.
    func resize(to newRect: CGRect, radius: CGFloat) {
        let old = rect
        set(newRect, radius: radius, moving: false, keepsMotion: true)
        body.ease(from: Self.eased(from: old, to: newRect), to: newRect, over: InkMotion.step)
        // A path can't be eased by an offset, so the shadow sets off again from where it is.
        let running = shade.animation(forKey: "shadowPath")?.mutableCopy() as? CABasicAnimation
        if old.height != newRect.height {
            let from = running == nil ? nil : shade.presentation()?.shadowPath
            shade.move("shadowPath", from: from ?? Self.shadow(Self.eased(from: old, to: newRect), radius), to: shade.shadowPath, duration: InkMotion.step)
        } else if let running {
            running.toValue = shade.shadowPath
            shade.add(running, forKey: "shadowPath")
        }
    }

    /// Where a resize eases from: the new width at once, at the old height.
    static func eased(from old: CGRect, to new: CGRect) -> CGRect {
        CGRect(x: new.minX, y: old.minY, width: new.width, height: old.height)
    }

    private static func shadow(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        let radius = min(radius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect.offsetBy(dx: 0, dy: 4), cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    func set(_ newRect: CGRect, radius: CGFloat, moving: Bool, keepsMotion: Bool = false) {
        let path = Self.shadow(newRect, radius)
        if moving, rect != .zero, newRect != rect || radius != body.cornerRadius {
            // Offsets, so a pool that opens under the pointer goes on following it.
            body.ease(from: rect, to: newRect, over: InkMotion.shape)
            body.ease("cornerRadius", from: body.cornerRadius - radius, over: InkMotion.shape)
            shade.move("shadowPath", from: shade.presentation()?.shadowPath ?? shade.shadowPath, to: path, duration: InkMotion.shape)
        } else if !moving, !keepsMotion {
            body.removeAllAnimations()
            shade.removeAllAnimations()
        }
        rect = newRect
        body.frame = newRect
        body.cornerRadius = radius
        shade.shadowPath = path
    }
}

/// The voice as it travels across the pool: how high the surface stands at each point, and how far
/// open the feather's barbs are. Moves on with each input level, so nothing needs a clock.
struct InkWave {
    /// Input levels arrive this often.
    static let rate: CGFloat = 30
    /// How fast the voice travels out from the nib, in points a second.
    static let speed: CGFloat = 420
    private static let kept = 40

    private var levels = [CGFloat](repeating: 0, count: kept)
    private var newest = 0
    private var updates: CGFloat = 0

    mutating func add(_ level: Float) {
        newest = (newest + 1) % Self.kept
        levels[newest] = min(1, CGFloat(max(0, level)) / CGFloat(BrandMark.Motion.referenceLevel))
        updates += 1
    }

    /// The level `seconds` ago, 0 to 1.
    func level(ago seconds: CGFloat) -> CGFloat {
        let back = min(CGFloat(Self.kept - 2), max(0, seconds * Self.rate))
        let later = Int(back), share = back - CGFloat(later)
        func at(_ index: Int) -> CGFloat { levels[(newest - index + Self.kept) % Self.kept] }
        // Eased between two updates, so the travelling surface has no corners.
        let eased = share * share * (3 - 2 * share)
        return at(later) * (1 - eased) + at(later + 1) * eased
    }

    /// The outer barbs' lengths, base to tip. The voice reaches the tip last.
    var barbs: [CGFloat] {
        BrandMark.slots(.full).map { 0.55 + 0.6 * min(1, level(ago: $0 * 0.22) * 1.15) }
    }

    /// How far the feather leans, in radians.
    var lean: CGFloat { (level(ago: 0.05) - 0.4) * 0.07 }

    private func rise(_ u: CGFloat, width: CGFloat, nib: CGFloat) -> CGFloat {
        let ripple = 0.7 + 0.3 * sin(u * (6 + width / 28) - updates / Self.rate * 5)
        return 14 * level(ago: abs(u * width - nib) / Self.speed) * pow(sin(.pi * u), 0.6) * ripple
    }

    /// How high the surface of a pool `width` wide stands, from left to right. Two waves of one width
    /// have the same number of heights, so one can move into the other.
    func heights(width: CGFloat, nib: CGFloat) -> [CGFloat] {
        let steps = max(24, Int(width / 5))
        return (1..<steps).map { rise(CGFloat($0) / CGFloat(steps), width: width, nib: nib) }
    }

    /// The ink above the pool's straight top, from the pool's top left corner with y down.
    static func crest(_ heights: [CGFloat], width: CGFloat, radius: CGFloat) -> CGPath {
        let points = [CGPoint(x: radius, y: 2), CGPoint(x: radius, y: 0)] + Self.points(heights, width: width, radius: radius, below: 0)
            + [CGPoint(x: width - radius, y: 0), CGPoint(x: width - radius, y: 2)]
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    /// The upper edge of the ink, which shows with Increase Contrast.
    static func rim(_ heights: [CGFloat], width: CGFloat, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: radius, y: 0.5)] + points(heights, width: width, radius: radius, below: 0.5)
            + [CGPoint(x: width - radius, y: 0.5)])
        return path
    }

    /// The bright line under that edge.
    static func line(_ heights: [CGFloat], width: CGFloat, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: points(heights, width: width, radius: radius, below: 3.2))
        return path
    }

    private static func points(_ heights: [CGFloat], width: CGFloat, radius: CGFloat, below: CGFloat) -> [CGPoint] {
        let apart = (width - 2 * radius) / CGFloat(heights.count + 1)
        return heights.enumerated().map { CGPoint(x: radius + apart * CGFloat($0 + 1), y: below - $1) }
    }
}
#endif
