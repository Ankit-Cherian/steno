#if os(macOS)
import AppKit
import QuartzCore

/// The overlay's motion runs on the render server. These are the few ways it moves.
extension CALayer {
    static var easeOut: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1) }

    /// Property writes change the layer at once; only animations added on purpose move it.
    func stopImplicitActions() {
        let none = NSNull()
        actions = Dictionary(uniqueKeysWithValues: [
            "bounds", "position", "opacity", "path", "contents", "hidden", "transform", "cornerRadius", "shadowPath", "sublayers",
            "colors", "backgroundColor", "borderColor", "borderWidth", "fillColor", "strokeColor", "lineWidth", "string",
            "shadowOpacity", "frame", "locations", "onOrderIn", "onOrderOut", "alignmentMode", "contentsScale", "strokeEnd",
        ].map { ($0, none) })
    }

    /// Moves one property to a value the layer already has.
    func move(_ keyPath: String, from: Any?, to: Any?, duration: TimeInterval, timing: CAMediaTimingFunction = easeOut) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        // A frame drawn just before the start would show the end.
        animation.fillMode = .backwards
        add(animation, forKey: keyPath)
    }

    /// Eases away `offset`, a distance the layer has just jumped by. It is added on top of where the
    /// layer is, so it goes on while the layer is moved again.
    func ease(_ keyPath: String, from offset: CGFloat, over duration: TimeInterval = InkMotion.step) {
        guard offset != 0 else { return }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = offset
        animation.toValue = 0
        animation.isAdditive = true
        animation.duration = duration
        animation.timingFunction = Self.easeOut
        animation.fillMode = .backwards
        add(animation, forKey: nil)
    }

    /// Eases a layer that has just gone from `old` to `new`.
    func ease(from old: CGRect, to new: CGRect, over duration: TimeInterval) {
        ease("bounds.size.width", from: old.width - new.width, over: duration)
        ease("bounds.size.height", from: old.height - new.height, over: duration)
        ease("position.x", from: old.midX - new.midX, over: duration)
        ease("position.y", from: old.midY - new.midY, over: duration)
    }

    /// Follows the voice, with an animation made once: making one costs as much as sending it. The
    /// layer copies it.
    func follow(_ animation: CABasicAnimation, from: Any?, to: Any?, over duration: TimeInterval) {
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        add(animation, forKey: animation.keyPath)
    }

    /// Repeats `value`, a function of time that comes round every 2π seconds.
    func loop(_ keyPath: String, samples: Int = 96, after wait: TimeInterval = 0, _ value: (Double) -> Any) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...samples).map { value(Double($0) / Double(samples) * 2 * .pi) }
        animation.duration = 2 * .pi
        animation.repeatCount = .infinity
        animation.calculationMode = .linear
        if wait > 0 { animation.beginTime = convertTime(CACurrentMediaTime(), from: nil) + wait }
        add(animation, forKey: keyPath)
    }

    /// Fades in once a pool that is changing shape has nearly reached its new edges.
    func arriveWithInk() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.beginTime = convertTime(CACurrentMediaTime(), from: nil) + InkMotion.shape * 0.5
        fade.duration = InkMotion.shape * 0.5
        fade.fillMode = .backwards
        add(fade, forKey: "opacity")
    }

    func crossFade(_ duration: TimeInterval) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        fade.timingFunction = Self.easeOut
        add(fade, forKey: "fade")
    }
}

/// Numbers on their way in a straight line, so where they stand is known without asking the render
/// server. Asking costs more than the rest of an update, and there are 30 a second.
struct Glide {
    private var from: [CGFloat] = []
    private(set) var to: [CGFloat] = []
    private var began: TimeInterval = 0
    private var duration: TimeInterval = 0

    func values(at time: TimeInterval) -> [CGFloat] {
        guard duration > 0, from.count == to.count, time < began + duration else { return to }
        let share = CGFloat(max(0, time - began) / duration)
        return zip(from, to).map { $0 + ($1 - $0) * share }
    }

    /// Whether it stands at `target` or is on its way there, as near as anyone could see, so there
    /// is nothing to send. Pauses and steady noise cost nothing this way.
    func leads(to target: [CGFloat], within distance: CGFloat) -> Bool {
        to.count == target.count && zip(to, target).allSatisfy { abs($0 - $1) <= distance }
    }

    /// Sets off from wherever it stands.
    mutating func go(to new: [CGFloat], over duration: TimeInterval, at time: TimeInterval) {
        from = values(at: time)
        to = new
        began = time
        self.duration = duration
    }
}

enum InkMotion {
    /// The pool changing size or place.
    static let shape: TimeInterval = 0.3
    /// Words and controls changing.
    static let content: TimeInterval = 0.12
    /// A line more or less while the pool is being resized.
    static let step: TimeInterval = 0.16
    static let reducedFade: TimeInterval = 0.14
    static let leave: TimeInterval = 0.15
    static let fall: TimeInterval = 0.3
    static let landing: TimeInterval = 0.45
    /// How often the voice may move anything under Reduce Motion.
    static let reducedInterval: TimeInterval = 0.12
}
#endif
