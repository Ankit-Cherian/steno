#if os(macOS)
import AppKit
import QuartzCore

/// The voice quill standing in the ink, turning about its nib. A dark edge around the light barbs
/// keeps it readable on any background.
final class FeatherLayer: CALayer {
    enum Pose: Equatable {
        case listening
        /// Swaying, as if it wrote.
        case writing
        case still
    }

    private let edge = CAShapeLayer()
    private let edgeOuter = CAShapeLayer()
    private let inner = CAShapeLayer()
    private let outer = CAShapeLayer()
    private let shaft = CAShapeLayer()
    private(set) var pose = Pose.still
    private var side: CGFloat = 0
    private var barbs = Glide()
    private var angle = Glide()
    private let barbMove = CABasicAnimation(keyPath: "path")
    private let leanMove = CABasicAnimation(keyPath: "transform.rotation.z")

    override init() {
        super.init()
        for layer in [edge, edgeOuter, inner, outer, shaft] {
            layer.stopImplicitActions()
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.fillColor = nil
            addSublayer(layer)
        }
        stopImplicitActions()
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Stands the nib on `nib`, in the coordinates of the layer that holds this one.
    func stand(on nib: CGPoint, size: CGFloat, moving: Bool) {
        if size != side {
            side = size
            bounds = CGRect(x: 0, y: 0, width: size, height: size)
            anchorPoint = CGPoint(x: BrandMark.nib.x / 100, y: BrandMark.nib.y / 100)
            let barb = 2.1 * size / 100, dark = 5.5 * size / 100
            // At this size a split through the whole vane reads as a leaf's vein, so each is only a notch.
            let vane = CGMutablePath()
            vane.addPath(BrandMark.innerVane(in: bounds, cut: .full))
            vane.addPath(Self.splits(in: bounds))
            inner.path = vane
            shaft.path = BrandMark.shaft(in: bounds, cut: .full)
            let under = CGMutablePath()
            under.addPath(inner.path!)
            under.addPath(shaft.path!)
            edge.path = under
            for layer in [inner, outer] { layer.lineWidth = barb }
            for layer in [edge, edgeOuter] { layer.lineWidth = barb + dark }
            setBarbs(InkWave().barbs, over: 0)
        }
        if moving {
            ease("position.x", from: position.x - nib.x, over: InkMotion.shape)
            ease("position.y", from: position.y - nib.y, over: InkMotion.shape)
        }
        position = nib
    }

    private static func splits(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let transform = BrandMark.fit(rect)
        for gap in BrandMark.Cut.full.gaps {
            let station = BrandMark.Station(u: (CGFloat(gap) + 0.5) / CGFloat(BrandMark.Cut.full.perSide), lean: BrandMark.Cut.full.lean)
            for (outerSide, share) in [(true, CGFloat(0.4)), (false, 1)] {
                let end = station.end(outerSide: outerSide, share: share)
                let reach = outerSide ? 1 : CGFloat(0.55)
                path.move(to: station.center, transform: transform)
                path.addLine(to: CGPoint(x: station.center.x + (end.x - station.center.x) * reach,
                                         y: station.center.y + (end.y - station.center.y) * reach), transform: transform)
            }
        }
        return path
    }

    func apply(_ colors: InkColors) {
        for layer in [edge, edgeOuter] {
            layer.strokeColor = NSColor(hex: colors.low).cgColor
            layer.fillColor = nil
        }
        for layer in [inner, outer] { layer.strokeColor = NSColor(hex: colors.text).cgColor }
        shaft.fillColor = NSColor(hex: colors.live).cgColor
    }

    func setBarbs(_ lengths: [CGFloat], over duration: TimeInterval) {
        let now = CACurrentMediaTime()
        if duration > 0, barbs.leads(to: lengths, within: 0.01) { return }
        barbs.go(to: lengths, over: duration, at: now)
        let path = BrandMark.outerVane(in: bounds, cut: .full, lengths: lengths)
        let shown = duration > 0 ? BrandMark.outerVane(in: bounds, cut: .full, lengths: barbs.values(at: now)) : path
        for layer in [outer, edgeOuter] {
            if duration > 0 {
                layer.follow(barbMove, from: shown, to: path, over: duration)
            }
            layer.path = path
        }
    }

    /// Leans by `angle` radians, clockwise when positive.
    func lean(_ new: CGFloat, over duration: TimeInterval) {
        guard pose == .listening else { return }
        let now = CACurrentMediaTime()
        if angle.leads(to: [new], within: 0.002) { return }
        angle.go(to: [new], over: duration, at: now)
        follow(leanMove, from: angle.values(at: now)[0], to: new, over: duration)
        setValue(new, forKeyPath: "transform.rotation.z")
    }

    func take(_ newPose: Pose, reduceMotion: Bool) {
        guard newPose != pose else { return }
        pose = newPose
        angle.go(to: [0], over: 0, at: 0)
        removeAnimation(forKey: "transform.rotation.z")
        setValue(0, forKeyPath: "transform.rotation.z")
        if newPose != .listening { setBarbs(BrandMark.fullStations.map(\.resting), over: reduceMotion ? 0 : 0.2) }
        if newPose == .writing, !reduceMotion {
            loop("transform.rotation.z") { sin($0 * 8) * 0.07 + sin($0 * 3) * 0.05 }
        }
    }

    /// Lifts off the ink and is gone.
    func lift(duration: TimeInterval) {
        let shown = presentation() ?? self
        move("opacity", from: shown.opacity, to: 0, duration: duration, timing: .init(name: .linear))
        move("position", from: shown.position, to: CGPoint(x: shown.position.x, y: shown.position.y - 9), duration: duration)
        opacity = 0
    }
}
#endif
