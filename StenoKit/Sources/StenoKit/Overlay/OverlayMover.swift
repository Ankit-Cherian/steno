#if os(macOS)
import AppKit
import QuartzCore

/// Keeps the overlay's window where someone put it, and the pool the size they made it. A drag moves
/// the window alone; nothing in it is drawn again. A pull on a side edge draws the pool again in a
/// window that stays put.
@MainActor
final class OverlayMover {
    /// A press that travels less than this far is a click.
    static let threshold: CGFloat = 4

    enum Move: CaseIterable { case top, bottom, reset, smaller, larger, fold }
    /// An edge of the pool that stays where it is on screen while the pool changes size.
    private struct Still {
        let edge: OverlayPull.Edge
        let x: CGFloat
    }

    /// What stands in the window, as laid out before the window's own position comes into it.
    private struct Pieces {
        var layout: PoolLayout
        var metrics: OverlayMetrics
        var display: OverlayDisplayDescriptor
    }

    private struct Press {
        let pointer: CGPoint
        /// The display it was on.
        let from: String?
        /// Where the body would be now had the pointer not moved.
        var start: CGRect
        /// Where the body is, once this is a drag.
        var place: OverlayPlace?
        /// The display a drag went over to.
        var display: String?
        /// How far the pointer has gone.
        var travelled = CGSize.zero

        /// The body has another size on this display. The pointer holds it by the same point of it.
        mutating func hold(_ size: CGSize) {
            let across = (pointer.x - start.minX) / start.width, up = (pointer.y - start.minY) / start.height
            start = CGRect(origin: CGPoint(x: (pointer.x - across * size.width).rounded(), y: (pointer.y - up * size.height).rounded()), size: size)
        }
    }

    private(set) var arrangement = OverlayArrangement()
    /// Someone moved the overlay, put it back or made it another size.
    var arrangementChanged: ((OverlayArrangement) -> Void)?
    /// Draws what is up again, moving there or at once: after the overlay turned to grow the other
    /// way, or slid inside its window.
    var redraw: (_ moving: Bool) -> Void = { _ in }
    /// The displays there are now, for a pointer that has left the overlay's own.
    var displays: () -> [OverlayDisplayDescriptor] = { [] }
    /// A drag went on to another display. Draws what is up again for it, at once.
    var crossed: (OverlayDisplayDescriptor) -> Void = { _ in }
    /// A move that isn't a drag is over.
    var arrived: () -> Void = {}
    /// Whether a move that isn't a drag may be seen on its way.
    var animates: () -> Bool = { false }
    weak var panel: OverlayPanel?

    private var pieces: Pieces?
    /// Where the window is, or where it is gliding to. Nil while the overlay is hidden.
    private(set) var home: CGRect?
    /// The body on screen, for the window at `home`.
    private(set) var body: CGRect?
    private var press: Press?
    private var glide: Timer?
    private var pull: OverlayPull?
    private var still: Still?
    private var isCrossing = false
    /// Where a pool nobody has moved stands since its size changed, until the overlay leaves.
    private var passing: OverlayPlace?

    var isPressed: Bool { press != nil }
    var isDragging: Bool { press?.place != nil }
    var isPulling: Bool { pull != nil }
    var isGliding: Bool { glide != nil }
    var size: OverlaySize { arrangement.size }
    /// The display someone dragged the overlay to, during the drag too.
    var chosenDisplay: String? { press?.display ?? arrangement.display }

    isolated deinit { glide?.invalidate() }

    func place(on display: OverlayDisplayDescriptor) -> OverlayPlace? {
        press?.place ?? passing ?? arrangement.places[display.key]
    }

    // MARK: Drawing

    /// Puts the window where these pieces belong, and the pieces where they belong in the window. A
    /// window that is already up stays put while it has room for them, so they can move inside it.
    /// - Returns: the pieces' final layout, and whether the window had to jump.
    func arrange(_ layout: PoolLayout, metrics: OverlayMetrics, on display: OverlayDisplayDescriptor) -> (layout: PoolLayout, jumped: Bool) {
        if let pieces, pieces.display != display {
            endPress()
            passing = nil
        }
        let next = Pieces(layout: layout, metrics: metrics, display: display)
        var target = target(for: next, place: place(on: display))
        if isDragging, let body, let pieces, body.size == layout.body.size, pieces.layout.side == layout.side {
            // The same shape under the pointer is exactly where it was. Its place is a rounded share
            // of the screen, and rounding at every redraw would add up.
            target = body
        } else if isCrossing, var press {
            let room = OverlayRoom(display)
            press.hold(layout.body.size)
            target = room.clamp(press.start.offsetBy(dx: press.travelled.width, dy: press.travelled.height), side: layout.side, rise: metrics.featherRise)
            press.place = room.place(of: target, side: layout.side, rise: metrics.featherRise, growsUp: layout.growsUp)
            self.press = press
        }
        let wasUp = home != nil
        let frame = home.flatMap { holds(target, next, in: $0) ? $0 : nil } ?? resting(next, body: target)
        let jumped = frame != home
        if jumped {
            stopGlide()
            home = frame
            if let panel, panel.frame != frame { panel.setFrame(frame, display: false) }
        }
        if !isCrossing, var press, let body, body != target {
            // The pieces changed under the pointer. What it has travelled still counts.
            press.start = CGRect(origin: CGPoint(x: press.start.minX + target.minX - body.minX, y: press.start.minY + target.minY - body.minY),
                                 size: target.size)
            self.press = press
        }
        pieces = next
        body = target
        if still != nil {
            passing = OverlayRoom(display).place(of: target, side: layout.side, rise: metrics.featherRise, growsUp: layout.growsUp)
        }
        let placed = layout.offset(x: target.minX - frame.minX - layout.body.minX, y: frame.maxY - target.maxY - layout.body.minY)
        return (placed, jumped && wasUp)
    }

    /// The window moved. Late news of an earlier move can make macOS put it back where it was,
    /// mostly right after it went to another display. Only this type decides where it is.
    func windowMoved() {
        guard glide == nil, let home, let panel, panel.frame != home, let display = pieces?.display.key,
              displays().contains(where: { $0.key == display }) else { return }
        panel.setFrame(home, display: false)
    }

    /// The overlay is off screen. A drag that was going on ends where it was.
    func leave() {
        endPress()
        stopGlide()
        home = nil
        body = nil
        pieces = nil
        passing = nil
    }

    /// Where the window goes for `pieces` when nothing in it has to stay put.
    private func resting(_ pieces: Pieces, body: CGRect) -> CGRect {
        let size = pieces.layout.panelSize
        guard let place = place(on: pieces.display) else {
            return PoolLayout.panelFrame(size: size, metrics: pieces.metrics, display: pieces.display)
        }
        let group = CGRect(x: body.minX, y: body.minY, width: body.width + pieces.layout.side.widest, height: body.height)
        return PoolLayout.panelFrame(size: size, metrics: pieces.metrics, display: pieces.display, place: place, holding: group)
    }

    private func target(for pieces: Pieces, place: OverlayPlace?) -> CGRect {
        let layout = pieces.layout, rise = pieces.metrics.featherRise, room = OverlayRoom(pieces.display)
        if let still, let body {
            let x = still.edge == .left ? still.x : still.x - layout.body.width
            let y = layout.growsUp ? body.minY : body.maxY - layout.body.height
            return room.clamp(CGRect(origin: CGPoint(x: x, y: y), size: layout.body.size), side: layout.side, rise: rise)
        }
        if let place { return room.body(at: place, size: layout.body.size, side: layout.side, rise: rise) }
        // The top centre: where the pieces stand in a window nobody has moved.
        let frame = PoolLayout.panelFrame(size: layout.panelSize, metrics: pieces.metrics, display: pieces.display)
        let top = frame.maxY - PoolLayout.rest(in: layout.panelSize, metrics: pieces.metrics).top
        let body = CGRect(x: frame.minX + layout.body.minX, y: top - layout.body.height, width: layout.body.width, height: layout.body.height)
        return room.clamp(body, side: layout.side, rise: rise)
    }

    /// Whether a window at `frame` has room for the pieces with their body at `body`, now and once
    /// the pool is full.
    private func holds(_ body: CGRect, _ pieces: Pieces, in frame: CGRect) -> Bool {
        let layout = pieces.layout, shadow = OverlayRoom.gap
        guard frame.size == layout.panelSize, body.minX - shadow >= frame.minX, body.maxX + layout.side.widest + shadow <= frame.maxX else { return false }
        let rest = PoolLayout.rest(in: layout.panelSize, metrics: pieces.metrics)
        let above = PoolLayout.margins.top + pieces.metrics.featherRise, full = rest.bottom - above
        return layout.growsUp
            ? body.minY + full + above <= frame.maxY && body.minY - PoolLayout.margins.bottom >= frame.minY
            : body.maxY + above <= frame.maxY && body.maxY - full - PoolLayout.margins.bottom >= frame.minY
    }

    // MARK: Dragging

    /// - Parameter pointer: on screen, as in every call here.
    /// - Parameter edge: the side edge of the pool that was taken hold of, if one was.
    func pressed(at pointer: CGPoint, edge: OverlayPull.Edge? = nil) {
        guard let body else { return }
        press = Press(pointer: pointer, from: pieces?.display.key, start: body)
        guard let edge else { return }
        pull = OverlayPull(edge: edge, pointer: pointer.x, start: body.width, still: edge == .left ? body.maxX : body.minX, began: size)
    }

    func dragged(to pointer: CGPoint) {
        if pull != nil { return pulled(to: pointer.x) }
        guard var press, let pieces, let body, let home, let panel else { return }
        let dx = pointer.x - press.pointer.x, dy = pointer.y - press.pointer.y
        guard isDragging || hypot(dx, dy) >= Self.threshold else { return }
        if isGliding {
            // Picked up on its way somewhere. A click alone lets it go on.
            stopGlide()
            press.start = body.offsetBy(dx: panel.frame.minX - home.minX - dx.rounded(), dy: panel.frame.minY - home.minY - dy.rounded())
        }
        press.travelled = CGSize(width: dx.rounded(), height: dy.rounded())
        self.press = press
        let next = OverlayPlacementPolicy.crossed(from: pieces.display, to: pointer, displays: displays)
        let room = OverlayRoom(next ?? pieces.display), side = pieces.layout.side, rise = pieces.metrics.featherRise
        let target = room.clamp(press.start.offsetBy(dx: press.travelled.width, dy: press.travelled.height), side: side, rise: rise)
        let place = room.place(of: target, side: side, rise: rise)
        self.press?.place = place
        if let next { return cross(to: next, body: target) }
        shift(to: target)
        if place.isLow != pieces.layout.growsUp { redraw(true) }
    }

    /// Takes the drag over to another display, where the pointer holds the body at the same point.
    /// The window goes there whole, in the same step as anything that changes in it.
    private func cross(to display: OverlayDisplayDescriptor, body target: CGRect) {
        guard let body, let home else { return }
        press?.display = display.key
        passing = nil
        pieces?.display = display
        self.home = Self.keep(home.offsetBy(dx: target.minX - body.minX, dy: target.minY - body.minY), on: display)
        self.body = target
        isCrossing = true
        crossed(display)
        isCrossing = false
        if let frame = self.home, let panel, panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    /// - Returns: whether that was a drag rather than a click.
    @discardableResult
    func released() -> Bool {
        defer { press = nil }
        if let pull {
            self.pull = nil
            guard still != nil else { return false }
            finishSize(from: pull.began)
            return true
        }
        guard let place = press?.place, let pieces else { return false }
        // Back where it began, it wasn't moved across.
        keep(place, on: pieces.display, chosen: press?.display == press?.from ? nil : press?.display)
        return true
    }

    private func endPress() {
        released()
        press = nil
    }

    // MARK: Another size

    private func pulled(to x: CGFloat) {
        guard let pull, let pieces else { return }
        guard still != nil || abs(x - pull.pointer) >= Self.threshold else { return }
        if still == nil {
            stopGlide(landing: true)
            still = Still(edge: pull.edge == .left ? .right : .left, x: pull.still)
        }
        let room = OverlayRoom(pieces.display), m = pieces.metrics
        let beside = max(pieces.layout.side.widest, m.dropGap + PoolLayout.backToLiveWidth(metrics: m))
        let longest = pull.edge == .left ? pull.still - room.area.minX : room.area.maxX - beside - pull.still
        let new = pull.size(at: x, from: size, longest: longest, metrics: m)
        guard new != size else { return }
        let folds = new.isMini != size.isMini
        arrangement.size = new
        redraw(folds)
    }

    /// Changes the size without a pull. The right edge stays still, and Stop and × beside it.
    func change(to new: OverlaySize) {
        guard new != size, press == nil else { return }
        let old = size
        arrangement.size = new
        guard let body else { arrangementChanged?(arrangement); return }
        stopGlide(landing: true)
        still = Still(edge: .right, x: body.maxX)
        redraw(true)
        finishSize(from: old)
    }

    private func finishSize(from old: OverlaySize) {
        still = nil
        let before = arrangement.places
        if let passing, let pieces, arrangement.places[pieces.display.key] != nil {
            // Somewhere it was put on purpose, so it is there next time too.
            arrangement.places[pieces.display.key] = passing
            self.passing = nil
        }
        if size != old || arrangement.places != before { arrangementChanged?(arrangement) }
    }

    /// Moves the window so its body is at `target`.
    private func shift(to target: CGRect) {
        guard let pieces, let body, let home, target.origin != body.origin else { return }
        let together = home.offsetBy(dx: target.minX - body.minX, dy: target.minY - body.minY)
        let frame = Self.keep(together, on: pieces.display)
        self.home = frame
        self.body = target
        panel?.setFrameOrigin(frame.origin)
        if frame != together { redraw(false) }
    }

    /// The window with at most 30% of its width past either side of the display. macOS can show a
    /// window that crosses displays only on the one that has most of it, and a narrow shape in the
    /// middle would take nearly half the window past the edge. The shape then slides inside it.
    private static func keep(_ frame: CGRect, on display: OverlayDisplayDescriptor) -> CGRect {
        let past = (frame.width * 0.3).rounded()
        let x = max(display.frame.minX - past, min(frame.minX, display.frame.maxX + past - frame.width))
        return CGRect(origin: CGPoint(x: x, y: frame.minY), size: frame.size)
    }

    /// - Parameter chosen: the display a drag went over to, if it did.
    private func keep(_ place: OverlayPlace?, on display: OverlayDisplayDescriptor, chosen: String? = nil) {
        passing = nil
        let old = arrangement
        arrangement.places[display.key] = place
        if let chosen { arrangement.display = chosen }
        if arrangement != old { arrangementChanged?(arrangement) }
    }

    // MARK: Moving without a drag

    /// Moves the overlay on the display it is on, from a double-click or VoiceOver, or
    /// changes its size.
    func move(_ move: Move) {
        let new: OverlaySize? = switch move {
        case .smaller: size.smaller
        case .larger: size.larger
        case .fold: OverlaySize(width: size.width, isMini: !size.isMini)
        case .top, .bottom, .reset: nil
        }
        if let new { return change(to: new) }
        guard let pieces, press?.place == nil else { return }
        press = nil
        let old = passing ?? arrangement.places[pieces.display.key]
        let place: OverlayPlace? = switch move {
        case .top: old.map { OverlayPlace(across: $0.across, inward: 0, isLow: false) }
        case .bottom: OverlayPlace(across: old?.across ?? 0.5, inward: 0, isLow: true)
        case .reset: nil
        case .smaller, .larger, .fold: old
        }
        guard place != old else { return }
        keep(place, on: pieces.display)
        settle()
    }

    /// Takes what Settings has. What is up goes there.
    func take(_ new: OverlayArrangement) {
        guard new != arrangement else { return }
        let old = arrangement
        arrangement = new
        guard let pieces, press == nil else { return }
        if new.size != old.size || new.places[pieces.display.key] != old.places[pieces.display.key] {
            passing = nil
            settle()
        }
    }

    /// Moves the window and all that is in it to the saved place.
    private func settle() {
        guard let pieces, let body, let home, let panel else { return }
        let from = panel.frame.origin
        stopGlide()
        let target = target(for: pieces, place: arrangement.places[pieces.display.key])
        self.home = Self.keep(home.offsetBy(dx: target.minX - body.minX, dy: target.minY - body.minY), on: pieces.display)
        self.body = target
        redraw(true)
        guard let to = self.home?.origin, to != from, panel.frame.origin == from else { return }
        guard animates() else {
            panel.setFrameOrigin(to)
            return arrived()
        }
        let began = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                let share = min(1, (CACurrentMediaTime() - began) / InkMotion.shape), eased = 1 - pow(1 - share, 3)
                panel.setFrameOrigin(CGPoint(x: (from.x + (to.x - from.x) * eased).rounded(), y: (from.y + (to.y - from.y) * eased).rounded()))
                if share == 1 {
                    self.stopGlide()
                    panel.setFrameOrigin(to)
                    self.arrived()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        glide = timer
    }

    /// - Parameter landing: puts the window where it was going.
    private func stopGlide(landing: Bool = false) {
        guard let glide else { return }
        glide.invalidate()
        self.glide = nil
        if landing, let home { panel?.setFrameOrigin(home.origin) }
    }
}
#endif
