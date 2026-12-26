#if os(macOS)
import AppKit
import QuartzCore

/// The drop that leaves the feather and lands at the text cursor, where the words already are. It
/// has a window of its own, up only while it falls, which never takes a click.
@MainActor
final class FallingDrop {
    private(set) var panel: OverlayPanel?
    private var generation = 0
    private(set) var isFalling = false

    /// - Parameters:
    ///   - start: the middle of the gathered drop, on screen.
    ///   - target: the text cursor, on screen.
    func fall(from start: CGPoint, to target: CGRect, colors: InkColors, ring: UInt32) {
        stop()
        generation += 1
        let current = generation
        isFalling = true
        let room: CGFloat = 48
        let end = CGPoint(x: target.midX, y: target.midY)
        let frame = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
            .insetBy(dx: -room, dy: -room).integral
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let panel = self.panel ?? OverlayPanel(contentView: view, size: frame.size)
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.setFrame(frame, display: false)
        self.panel = panel

        let from = CGPoint(x: start.x - frame.minX, y: start.y - frame.minY)
        let to = CGPoint(x: end.x - frame.minX, y: end.y - frame.minY)
        let drop = CAShapeLayer()
        drop.stopImplicitActions()
        drop.fillColor = NSColor(hex: colors.top).cgColor
        drop.strokeColor = NSColor(hex: colors.live, alpha: 0.5).cgColor
        drop.lineWidth = 0.75
        drop.shadowOpacity = 0.32
        drop.shadowRadius = 9
        drop.shadowOffset = CGSize(width: 0, height: -4)
        drop.path = Self.teardrop(at: 1)
        drop.position = to
        drop.opacity = 0
        view.layer?.addSublayer(drop)
        let landing = CAShapeLayer()
        landing.stopImplicitActions()
        landing.fillColor = nil
        landing.strokeColor = NSColor(hex: ring).cgColor
        landing.lineWidth = 2
        landing.position = to
        landing.opacity = 0
        view.layer?.addSublayer(landing)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.stop()
            }
        }
        // Falling speeds up all the way down.
        let steps = (0...12).map { CGFloat($0) / 12 }
        let path = CAKeyframeAnimation(keyPath: "position")
        path.values = steps.map { f in CGPoint(x: from.x + (to.x - from.x) * f * f, y: from.y + (to.y - from.y) * f * f) }
        let shape = CAKeyframeAnimation(keyPath: "path")
        shape.values = steps.map { Self.teardrop(at: $0) }
        let shown = CABasicAnimation(keyPath: "opacity")
        shown.fromValue = 1
        shown.toValue = 1
        for animation in [path, shape, shown] { animation.duration = InkMotion.fall }
        drop.add(path, forKey: "position")
        drop.add(shape, forKey: "path")
        drop.add(shown, forKey: "opacity")

        let ringGrows = CABasicAnimation(keyPath: "path")
        ringGrows.fromValue = Self.oval(width: 6, height: 4)
        ringGrows.toValue = Self.oval(width: 36, height: 17)
        let ringFades = CABasicAnimation(keyPath: "opacity")
        ringFades.fromValue = 1
        ringFades.toValue = 0
        let ringMotion = CAAnimationGroup()
        ringMotion.animations = [ringGrows, ringFades]
        ringMotion.duration = InkMotion.landing
        ringMotion.beginTime = CACurrentMediaTime() + InkMotion.fall
        ringMotion.timingFunction = CALayer.easeOut
        landing.add(ringMotion, forKey: "landing")
        CATransaction.commit()
        panel.orderFrontRegardless()
    }

    func stop() {
        guard isFalling else { return }
        generation += 1
        isFalling = false
        panel?.orderOut(nil)
        panel?.contentView = NSView()
    }

    private static func oval(width: CGFloat, height: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: -width, y: -height, width: 2 * width, height: 2 * height), transform: nil)
    }

    /// The drop at `f` of its fall, around its middle, with y up. It thins and stretches as it speeds up.
    static func teardrop(at f: CGFloat) -> CGPath {
        let a = 11 * (1 - 0.3 * f), b = 11 * (1 + 0.5 * sin(f * .pi) + 0.2 * f)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: b * 1.4))
        path.addCurve(to: CGPoint(x: a, y: -b * 0.3), control1: CGPoint(x: a * 0.4, y: b * 0.6), control2: CGPoint(x: a, y: b * 0.1))
        path.addArc(center: CGPoint(x: 0, y: -b * 0.3), radius: a, startAngle: 0, endAngle: .pi, clockwise: true)
        path.addCurve(to: CGPoint(x: 0, y: b * 1.4), control1: CGPoint(x: -a, y: b * 0.1), control2: CGPoint(x: -a * 0.4, y: b * 0.6))
        path.closeSubpath()
        return path
    }
}
#endif
