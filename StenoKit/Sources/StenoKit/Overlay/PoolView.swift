#if os(macOS)
import AppKit
import QuartzCore

/// The overlay's drawing: the pool of ink with its feather, the words in it and the drops beside
/// it. It is told what to show and where; `WaveformOverlayPresenter` decides both. Everything that
/// moves is an animation on the render server.
@MainActor
final class PoolView: NSView {
    struct Look: Equatable {
        var color = StenoColor.forest
        var metrics = OverlayMetrics()
        var reduceMotion = false
        var reduceTransparency = false
        var increaseContrast = false
    }

    /// The ink's layers, under every subview.
    private let ink = InkView()
    let words = LiveWordsView(frame: .zero)
    private let title = NSTextField(labelWithString: "")
    private let secondary = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private let appIcon = NSImageView()
    private let time = PoolControl(style: .time)
    private let keycap = PoolControl(style: .keycap)
    let stop = PoolControl(style: .stop)
    let discard = PoolControl(style: .discard)
    let action = PoolControl(style: .action)
    let backToLive = PoolControl(style: .action)
    let fold = PoolControl(style: .fold)

    /// The pointer moved over the pool or its drops (true), or left them.
    var pointerChanged: ((Bool) -> Void)?
    private(set) var isPointerInside = false
    /// A press on anything that isn't a button, where it goes, and its end with the number of clicks.
    /// Points are on screen.
    var pressed: ((CGPoint, OverlayPull.Edge?) -> Void)?
    var dragged: ((CGPoint) -> Void)?
    var released: ((Int) -> Void)?
    /// VoiceOver asks to move the overlay or change its size.
    var moveAsked: ((OverlayMover.Move) -> Void)?
    /// Whether there is a smaller or a larger size to go to.
    var offersSize: (OverlayMover.Move) -> Bool = { _ in true }
    /// The pointer a press shows until it ends. Nil while nothing is held.
    private var held: NSCursor?
    private var changesPointer = false
    /// The pointer is on the overlay or just above the pool, where the fold button stands.
    private var isNear = false
    /// Set in tests, which leave the real pointer alone.
    var setPointer: (NSCursor) -> Void = { $0.set() }
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    private var tracking: NSTrackingArea?

    private(set) var look = Look()
    private(set) var content: PoolContent?
    private(set) var placement = PoolLayout(panelSize: .zero, pool: .zero, radius: 0, nib: .zero)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        ink.frame = bounds
        ink.autoresizingMask = [.width, .height]
        addSubview(ink)
        for field in [title, secondary, detail] {
            field.lineBreakMode = .byTruncatingTail
            field.maximumNumberOfLines = 1
            field.cell?.usesSingleLineMode = true
        }
        symbol.imageScaling = .scaleProportionallyDown
        appIcon.imageScaling = .scaleProportionallyUpOrDown
        for image in [symbol, appIcon] { image.setAccessibilityElement(false) }
        time.setAccessibilityLabel("Elapsed time")
        stop.title = "Stop"
        // Starts with the visible word, so Voice Control's "Click Stop" still finds it.
        stop.setAccessibilityLabel("Stop and insert")
        stop.toolTip = "Stop and insert"
        discard.setAccessibilityLabel("Discard")
        backToLive.title = PoolLayout.backToLiveTitle
        backToLive.setAccessibilityLabel(PoolLayout.backToLiveTitle)
        backToLive.pressAction = { [weak self] in self?.words.backToLive() }
        words.readingChanged = { [weak self] in self?.placeBackToLive() }
        for view in [words, title, secondary, detail, symbol, appIcon, keycap, action, backToLive, time, stop, discard, fold] as [NSView] {
            view.wantsLayer = true
            view.isHidden = true
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    // MARK: Look

    func apply(_ newLook: Look, fading: Bool = false) {
        look = newLook
        let m = newLook.metrics
        let colors = InkColors(newLook.color, isNotice: content?.isNotice == true, increaseContrast: newLook.increaseContrast)
        ink.apply(colors, reduceMotion: newLook.reduceMotion, reduceTransparency: newLook.reduceTransparency, fading: fading)
        title.font = m.messageFont
        title.textColor = NSColor(hex: colors.text)
        for field in [secondary, detail] {
            field.font = m.detailFont
            field.textColor = NSColor(hex: colors.secondary)
        }
        for control in controls {
            control.labelFont = control.style.isDrop ? m.labelFont : m.actionFont
            control.apply(colors, reduceTransparency: newLook.reduceTransparency, fading: fading)
        }
        words.reduceMotion = newLook.reduceMotion
    }

    private var controls: [PoolControl] { [time, stop, discard, action, keycap, backToLive, fold] }

    // MARK: Showing

    /// - Parameters:
    ///   - moving: moves from what was showing; otherwise everything is in place at once.
    ///   - resizing: an edge of the pool is following the pointer.
    func show(_ newContent: PoolContent, icon: NSImage? = nil, layout: PoolLayout, moving: Bool, resizing: Bool = false) {
        let previous = content, before = placement
        content = newContent
        placement = layout
        let animates = moving && !look.reduceMotion
        apply(look, fading: animates && previous.map { $0.isNotice != newContent.isNotice } == true)
        let discardWasAt = discard.isHidden ? nil : discard.layer?.position
        ink.show(newContent.shape, layout: layout, size: look.metrics.featherSize, feather: newContent.showsFeather,
                 moving: animates, easing: resizing && !animates && !look.reduceMotion)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(title, newContent.title, .title)
        set(secondary, newContent.appName ?? newContent.secondary, .secondary)
        set(detail, newContent.detail, .detail)
        let rightToLeft = newContent.detail.map { LiveWordsText.isRightToLeft($0) } ?? false
        // The cell lays a cut line out by its own direction, so the field carries it.
        detail.baseWritingDirection = rightToLeft ? .rightToLeft : .natural
        detail.alignment = rightToLeft ? .right : .natural
        symbol.isHidden = newContent.symbol == nil
        if let shown = newContent.symbol {
            symbol.image = NSImage(systemSymbolName: shown.name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12.5 * look.metrics.textScale, weight: .semibold))
            symbol.contentTintColor = NSColor(hex: shown.color)
            symbol.frame = layout.frames[.symbol] ?? .zero
        }
        appIcon.image = icon
        appIcon.isHidden = icon == nil
        appIcon.frame = layout.frames[.appIcon] ?? .zero

        time.isCaution = newContent.isCountdown
        time.setAccessibilityLabel(newContent.isCountdown ? "Time left" : "Elapsed time")
        set(time, newContent.time, .time)
        set(keycap, newContent.keyHint, .keycap)
        set(action, newContent.action, .action)
        action.setAccessibilityLabel(newContent.action)
        set(stop, newContent.showsStop ? "Stop" : nil, .stop)
        set(discard, newContent.showsDiscard ? "" : nil, .discard)

        discard.isQuiet = newContent.shape == .gathered
        if animates, discardWasAt != nil, !discard.isHidden, let previous, previous.shape != newContent.shape, let layer = discard.layer {
            // It follows the pool's edge, so it never lies on the ink.
            layer.move("position", from: discardWasAt, to: layer.position, duration: InkMotion.shape)
        }
        if animates, before.growsUp != layout.growsUp {
            // The drops change ends with the edge that stays still.
            for (control, part) in [(time, PoolLayout.Part.time), (stop, .stop), (discard, .discard)] {
                guard let old = before.frames[part], let new = layout.frames[part], !control.isHidden, let layer = control.layer else { continue }
                layer.move("position", from: CGPoint(x: layer.position.x, y: layer.position.y + old.minY - new.minY), to: layer.position, duration: InkMotion.shape)
            }
        }
        if animates, layout.growsUp, before.growsUp, !words.isHidden, let old = before.words, let new = layout.words, new.minY < old.minY {
            words.rise(by: old.minY - new.minY)
        }
        words.cornerRadius = layout.radius
        if let text = layout.words {
            words.frame = layout.pool
            words.inset = CGPoint(x: text.minX - layout.pool.minX, y: text.minY - layout.pool.minY)
            // Moves as the pool does, in `InkView.show`.
            if animates, previous != nil {
                words.follow(from: before.pool, to: layout.pool, over: InkMotion.shape)
            } else if resizing, !look.reduceMotion {
                words.follow(from: InkSurface.eased(from: before.pool, to: layout.pool), to: layout.pool, over: InkMotion.step)
            } else {
                words.stayInPlace()
            }
        }
        let opens = words.isHidden && layout.words != nil && previous?.shape == .voice
        words.setShown(layout.words != nil)
        // The words come in with the ink that opens for them.
        if opens, animates { words.layer?.arriveWithInk() }
        placeBackToLive()
        placeFold()
        updateTrackingAreas()
        CATransaction.commit()

        if moving, previous != nil, previous != newContent { fadeIn(previous: previous, now: newContent) }
    }

    private func set(_ field: NSTextField, _ text: String?, _ part: PoolLayout.Part) {
        let wraps = (placement.frames[part]?.height ?? 0) > 1.5 * ceil((field.font ?? look.metrics.messageFont).pointSize * 1.2)
        field.maximumNumberOfLines = wraps ? 0 : 1
        field.cell?.usesSingleLineMode = !wraps
        field.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        field.isHidden = text == nil
        field.stringValue = text ?? ""
        field.toolTip = text
        // A text field draws 2 points in from its frame.
        field.frame = (placement.frames[part] ?? .zero).insetBy(dx: -2, dy: 0)
    }

    private func set(_ control: PoolControl, _ text: String?, _ part: PoolLayout.Part) {
        control.setShown(text != nil)
        control.title = text ?? ""
        control.frame = placement.frames[part] ?? .zero
    }

    /// New words and controls fade in where they are; the time ticking doesn't.
    private func fadeIn(previous: PoolContent?, now: PoolContent) {
        let duration = look.reduceMotion ? InkMotion.reducedFade : InkMotion.content
        var arriving: [NSView] = []
        if previous?.title != now.title { arriving += [title, secondary, appIcon, symbol, detail] }
        if previous?.showsStop != now.showsStop { arriving.append(stop) }
        if previous?.showsDiscard != now.showsDiscard { arriving.append(discard) }
        if (previous?.time == nil) != (now.time == nil) { arriving.append(time) }
        if previous?.action != now.action { arriving.append(action) }
        if previous?.keyHint != now.keyHint { arriving.append(keycap) }
        // A message turning into the pool: what stands in the pool or beside it waits for the ink.
        let waits = previous?.shape == .message && now.shape == .voice && !look.reduceMotion
        for view in arriving where !view.isHidden {
            if waits { view.layer?.arriveWithInk() } else { view.layer?.move("opacity", from: 0, to: 1, duration: duration) }
        }
        if look.reduceMotion { ink.layer?.crossFade(duration) }
        checkPointer()
    }

    private func placeBackToLive() {
        let shown = !words.isHidden && words.page.isReadingBack
        backToLive.setShown(shown)
        backToLive.frame = placement.backToLive ?? .zero
    }

    private func placeFold() {
        fold.frame = placement.fold ?? .zero
        fold.opens = content?.isMini == true
        let name = fold.opens ? "Show words" : "Minimize"
        fold.toolTip = name
        fold.setAccessibilityLabel(name)
        let shown = isNear && held == nil && placement.fold != nil
        guard shown == fold.isHidden else { return }
        fold.setShown(shown)
        if shown { fold.layer?.move("opacity", from: 0, to: 1, duration: InkMotion.content) }
    }

    func setLevel(_ level: Float, now: TimeInterval) { ink.setLevel(level, now: now) }

    /// The gathered drop has left for the text cursor: only the feather is still here, lifting away.
    func release() {
        for view in subviews where view !== ink { view.isHidden = true }
        controls.forEach { $0.setShown(false) }
        ink.release()
        showPointer(nil)
    }

    /// Nothing runs and no words are kept while the overlay is off screen.
    func rest() {
        content = nil
        words.clear()
        ink.rest()
        for field in [title, secondary, detail] {
            field.stringValue = ""
            field.toolTip = nil
        }
        for view in subviews where view !== ink {
            view.layer?.removeAllAnimations()
            view.isHidden = true
        }
        controls.forEach { $0.setShown(false) }
        isPointerInside = false
        isNear = false
        held = nil
        showPointer(nil)
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let button = OverlayHitTesting.interactiveView(at: point, in: self, interactiveViews: buttons) { return button }
        // Not the words, though they scroll: they can hide during a drag, and macOS then stops
        // sending it to a view that is gone.
        return picksUp(superview.map { convert(point, from: $0) } ?? point) ? self : nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard !words.isHidden else { return }
        words.scrollWheel(with: event)
    }

    /// Whether a press at `point` can move the overlay: on the pool, the time or the feather. macOS
    /// gives the clicks on every transparent part to the window below.
    private func picksUp(_ point: CGPoint) -> Bool {
        guard let content, !stop.frame.contains(point) || stop.isHidden, !discard.frame.contains(point) || discard.isHidden else { return false }
        if placement.body.contains(point) || placement.frames[.time]?.contains(point) == true { return true }
        // The moving surface stands above the pool, and the feather above that.
        if content.shape == .voice, placement.pool.offsetBy(dx: 0, dy: -16).contains(point) { return true }
        return featherBox?.contains(point) == true
    }

    private var featherBox: CGRect? {
        guard content?.showsFeather == true else { return nil }
        let size = look.metrics.featherSize
        return CGRect(x: placement.nib.x - size / 6, y: placement.nib.y - size, width: size * 7 / 6, height: size)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the pointer was at `event`, whatever the window has done since.
    private static func location(of event: NSEvent) -> CGPoint {
        if let point = event.cgEvent?.location, let main = NSScreen.screens.first { return CGPoint(x: point.x, y: main.frame.maxY - point.y) }
        return event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    override func mouseDown(with event: NSEvent) {
        let place = Self.location(of: event), edge = edge(at: local(place))
        held = edge == nil ? .closedHand : .resizeLeftRight
        placeFold()
        showPointer(held)
        pressed?(place, edge)
    }

    // A press that began on a button comes up here too, and moves nothing.
    override func mouseDragged(with event: NSEvent) {
        guard let held else { return }
        showPointer(held)
        dragged?(Self.location(of: event))
    }

    override func mouseUp(with event: NSEvent) {
        guard held != nil else { return }
        held = nil
        released?(event.clickCount)
        let point = local(Self.location(of: event))
        isNear = point.map(isNear(_:)) == true
        placeFold()
        showPointer(at: point)
    }

    private func local(_ point: CGPoint) -> CGPoint? { window.map { convert($0.convertPoint(fromScreen: point), from: nil) } }

    /// Nil gives the pointer back to whatever is under it.
    private func showPointer(_ pointer: NSCursor?) {
        guard pointer != nil || changesPointer else { return }
        changesPointer = pointer != nil
        setPointer(pointer ?? .arrow)
    }

    /// Arrows over an edge that can be pulled, an open hand over the rest of what a drag can start
    /// from, and the usual pointer over the buttons.
    private func showPointer(at point: CGPoint?) {
        guard let point, picksUp(point), !buttons.contains(where: { !$0.isHidden && $0.frame.contains(point) }) else { return showPointer(nil) }
        showPointer(edge(at: point) == nil ? .openHand : .resizeLeftRight)
    }

    /// The overlay changed or moved while the pointer rested, which sends no event: the hand goes if
    /// nothing to drag is under it any more.
    func checkPointer() {
        guard changesPointer, held == nil, content != nil else { return }
        showPointer(at: local(pointerLocation()))
    }

    /// The side edge of the pool at `point`, while the pool can change size.
    private func edge(at point: CGPoint?) -> OverlayPull.Edge? {
        guard let point, content?.resizes == true, placement.pool.contains(point) else { return nil }
        let reach = look.metrics.edgeReach
        return point.x < placement.pool.minX + reach ? .left : point.x >= placement.pool.maxX - reach ? .right : nil
    }

    private var buttons: [PoolControl] { [backToLive, fold, stop, discard, action] }

    private func isNear(_ point: CGPoint) -> Bool {
        let pool = placement.pool, above = pool.minY - (placement.fold?.minY ?? pool.minY)
        return covered.contains(point) || pool.offsetBy(dx: 0, dy: -above).union(pool).contains(point)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard content != nil else { return nil }
        var actions = [("Move to top", OverlayMover.Move.top), ("Move to bottom", .bottom), ("Reset position", .reset)]
        if let content, content.resizes {
            actions += [("Make smaller", .smaller), ("Make larger", .larger)].filter { offersSize($0.1) }
            actions.append((content.isMini ? "Show words" : "Minimize", .fold))
        }
        return actions.map { name, move in
            NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.moveAsked?(move)
                return self != nil
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        tracking = nil
        guard content != nil else { return }
        let area = NSTrackingArea(rect: covered.union(featherBox ?? covered).union(placement.fold ?? covered), options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    /// The pool and its drops, which hold a result while the pointer rests on them.
    private var covered: CGRect { placement.frames.values.reduce(placement.pool) { $0.union($1) } }

    override func mouseEntered(with event: NSEvent) { pointerMoved(event, holds: false) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event, holds: true) }
    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        isNear = false
        placeFold()
        if held == nil { showPointer(nil) }
        pointerChanged?(false)
    }

    private func pointerMoved(_ event: NSEvent, holds: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        isNear = isNear(point)
        placeFold()
        if held == nil { showPointer(at: point) }
        let inside = covered.contains(point)
        guard inside || isPointerInside else { return }
        isPointerInside = inside
        if holds || !inside { pointerChanged?(inside) }
    }

    #if DEBUG
    var fieldTexts: [String] { [title, secondary, detail].filter { !$0.isHidden }.map(\.stringValue) }
    var timeText: String? { time.isHidden ? nil : time.title }
    var shownControls: [PoolControl] { controls.filter { !$0.isHidden } }
    var inkIsMoving: Bool { ink.isMoving }
    /// Where the ink is at this moment, on its way or not.
    var shownInk: CGRect? { ink.shownPool }
    var surfaceIsRaised: Bool { ink.surfaceHeight > 4 }
    var featherPose: FeatherLayer.Pose? { ink.featherPose }
    var lineOpacity: Float { ink.lineOpacity }
    #endif
}

/// The pool, its moving surface, the gathered drop and the feather.
@MainActor
final class InkView: NSView {
    private let feather = FeatherLayer()
    private let pool = InkSurface()
    private let crest = CAShapeLayer()
    /// Carries the pool's outline over the crest under Increase Contrast.
    private let rim = CAShapeLayer()
    private let line = CAShapeLayer()
    private let bead = CAGradientLayer()
    private let beadShape = CAShapeLayer()
    private let beadRim = CAShapeLayer()
    private let beadLight = CAShapeLayer()
    private var wave = InkWave()
    private var heights = Glide()
    private let surfaceMove = CABasicAnimation(keyPath: "path")
    private var shape: PoolContent.Shape?
    private var nibOffset: CGFloat = 17
    private var reduceMotion = false
    private var lastReducedWrite: TimeInterval?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        rim.fillColor = nil
        rim.lineWidth = 1
        line.fillColor = nil
        line.lineWidth = 2.3
        line.lineCap = .round
        line.lineJoin = .round
        beadShape.fillColor = NSColor.black.cgColor
        beadRim.fillColor = nil
        bead.addSublayer(beadRim)
        bead.mask = beadShape
        for layer in [crest, rim, line, bead, beadShape, beadRim, beadLight] { layer.stopImplicitActions() }
        for sublayer in [feather, pool, crest, rim, line, bead, beadLight] as [CALayer] { layer?.addSublayer(sublayer) }
        rest()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    /// How high the moving line reaches, for tests.
    var surfaceHeight: CGFloat { line.isHidden ? 0 : line.path?.boundingBoxOfPath.height ?? 0 }

    func apply(_ colors: InkColors, reduceMotion: Bool, reduceTransparency: Bool, fading: Bool) {
        self.reduceMotion = reduceMotion
        feather.apply(colors)
        pool.apply(colors, reduceTransparency: reduceTransparency, fading: fading)
        crest.fillColor = NSColor(hex: colors.top).cgColor
        rim.strokeColor = colors.increaseContrast ? pool.body.borderColor : nil
        line.strokeColor = NSColor(hex: colors.live).cgColor
        bead.colors = [NSColor(hex: colors.top).cgColor, NSColor(hex: colors.low).cgColor]
        // The mask hides the outer half of the rim.
        beadRim.strokeColor = pool.body.borderColor
        beadRim.lineWidth = 2 * pool.body.borderWidth
        beadLight.fillColor = NSColor(hex: colors.live).cgColor
    }

    func show(_ newShape: PoolContent.Shape, layout: PoolLayout, size: CGFloat, feather showsFeather: Bool, moving: Bool, easing: Bool = false) {
        let previous = shape
        shape = newShape
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        pool.isHidden = false
        let before = pool.rect
        if easing {
            pool.resize(to: layout.pool, radius: layout.radius)
            // What stands on the ink rises and falls with it.
            for layer in [feather, crest, rim, line] as [CALayer] { layer.ease("position.y", from: before.minY - layout.pool.minY) }
        } else {
            pool.set(layout.pool, radius: layout.radius, moving: moving && previous != nil)
        }
        nibOffset = layout.nib.x - layout.pool.minX

        // The feather.
        let wasHidden = feather.isHidden || feather.opacity == 0
        feather.isHidden = !showsFeather
        feather.removeAnimation(forKey: "opacity")
        feather.opacity = 1
        feather.stand(on: layout.nib, size: size, moving: moving && !wasHidden)
        feather.take(newShape == .voice ? .listening : newShape == .gathered ? .writing : .still, reduceMotion: reduceMotion)

        // The surface moves only while listening.
        for layer in [crest, rim, line] {
            let old = layer.frame
            layer.isHidden = newShape != .voice
            layer.frame = CGRect(origin: layout.pool.origin, size: layout.pool.size)
            guard moving, previous == .voice else { continue }
            if old.width != layer.frame.width {
                layer.arriveWithInk()
                continue
            }
            guard old.minY != layer.frame.minY else { continue }
            // Rises with the top of a pool that grows upward.
            let shown = (layer.presentation()?.frame ?? old).minY
            layer.move("position", from: CGPoint(x: layer.position.x, y: shown + layer.bounds.height / 2), to: layer.position, duration: InkMotion.shape)
        }
        if newShape == .voice, previous != .voice { wave = InkWave() }
        if newShape == .voice { drawSurface(over: 0) }
        if newShape == .voice, previous == .message, moving {
            for layer in [feather, crest, rim, line] as [CALayer] { layer.arriveWithInk() }
        }

        let gathers = newShape == .gathered
        bead.isHidden = !gathers
        beadLight.isHidden = !gathers
        pool.body.opacity = gathers ? 0 : 1
        pool.body.removeAnimation(forKey: "opacity")
        bead.removeAnimation(forKey: "opacity")
        guard gathers else {
            for layer in [bead, beadShape, beadRim, beadLight] { layer.removeAllAnimations() }
            return
        }
        placeLight(in: layout.pool)
        // The pool draws together first. The drop takes its place in one frame, as the same circle in
        // the same colors, and only then grows its tip. Fading between them would show both edges.
        let wait = moving && previous != .gathered ? InkMotion.shape * 0.8 : 0
        drawBead(in: layout.pool, tip: layout.pool.minY - layout.nib.y + 3, growingAfter: wait)
        guard wait > 0 else { return }
        bead.move("opacity", from: 0, to: 0, duration: wait)
        pool.body.move("opacity", from: 1, to: 1, duration: wait)
    }

    func release() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [pool, crest, rim, line, bead, beadLight] as [CALayer] { layer.isHidden = true }
        feather.lift(duration: InkMotion.fall)
        CATransaction.commit()
    }

    private func placeLight(in rect: CGRect) {
        let r = rect.width * 2.6 / 30
        beadLight.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
        beadLight.position = CGPoint(x: rect.midX - rect.width * 4 / 30, y: rect.midY - rect.height * 5 / 30)
        if !reduceMotion { beadLight.loop("opacity") { 0.5 + 0.5 * abs(sin($0 * 3)) } }
    }

    /// A drop of ink that hangs from the nib by a tip `tip` points above its round part, and
    /// trembles unless motion is reduced. After `wait` it grows from a circle filling `rect`.
    private func drawBead(in rect: CGRect, tip: CGFloat, growingAfter wait: TimeInterval) {
        let room = max(0, tip) + 4
        bead.frame = rect.insetBy(dx: -room, dy: -room)
        // The same gradient as the pool's, over the same height.
        bead.startPoint = CGPoint(x: 0.5, y: room / bead.bounds.height)
        bead.endPoint = CGPoint(x: 0.5, y: 1 - room / bead.bounds.height)
        let centre = CGPoint(x: bead.bounds.midX, y: bead.bounds.midY), radius = rect.width / 2
        func outline(_ t: Double, tip: CGFloat, moving: CGFloat) -> CGPath {
            let path = CGMutablePath()
            for step in 0..<72 {
                let n = Double(step) / 72 * 2 * .pi
                // The angle from straight up; y grows downward.
                let away = abs(remainder(n + .pi / 2, 2 * .pi))
                let r = radius + tip * exp(-pow(away / 0.42, 1.5)) + moving * (1.5 * sin(n * 3 + t * 5) + 0.9 * sin(n * 2 - t * 7))
                let point = CGPoint(x: centre.x + cos(n) * r, y: centre.y + sin(n) * r)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            return path
        }
        for layer in [beadShape, beadRim] {
            layer.frame = bead.bounds
            layer.path = outline(0, tip: tip, moving: 0)
            layer.removeAllAnimations()
            guard !reduceMotion else { continue }
            let grown = wait > 0 ? wait + InkMotion.content : 0
            layer.loop("path", after: grown) { outline($0, tip: tip, moving: 1) }
            guard wait > 0 else { continue }
            let growth = CABasicAnimation(keyPath: "path")
            growth.fromValue = outline(0, tip: 0, moving: 0)
            growth.toValue = outline(0, tip: tip, moving: 1)
            growth.duration = InkMotion.content
            growth.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + wait
            growth.fillMode = .both
            growth.timingFunction = CALayer.easeOut
            layer.add(growth, forKey: "growth")
        }
    }

    // MARK: Voice

    func setLevel(_ level: Float, now: TimeInterval) {
        guard shape == .voice else { return }
        wave.add(level)
        if reduceMotion {
            if let lastReducedWrite, now - lastReducedWrite < InkMotion.reducedInterval { return }
            lastReducedWrite = now
            let opacity = Float(0.55 + 0.45 * min(1, wave.level(ago: 0) * 1.4))
            line.move("opacity", from: line.presentation()?.opacity ?? line.opacity, to: opacity, duration: InkMotion.reducedInterval)
            line.opacity = opacity
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let step = 1.5 / InkWave.rate
        drawSurface(over: step)
        feather.setBarbs(wave.barbs, over: step)
        feather.lean(wave.lean, over: step)
        CATransaction.commit()
    }

    private func drawSurface(over duration: TimeInterval) {
        let size = crest.bounds.size
        guard size.width > 0 else { return }
        let now = CACurrentMediaTime(), radius = pool.body.cornerRadius
        let target = (reduceMotion ? InkWave() : wave).heights(width: size.width, nib: nibOffset)
        if duration > 0, heights.leads(to: target, within: 0.1) { return }
        heights.go(to: target, over: duration, at: now)
        let shown = heights.values(at: now)
        for (layer, path) in [(crest, InkWave.crest), (rim, InkWave.rim), (line, InkWave.line)] {
            guard layer !== rim || rim.strokeColor != nil else { continue }
            let new = path(heights.to, size.width, radius)
            if duration > 0 {
                layer.follow(surfaceMove, from: path(shown, size.width, radius), to: new, over: duration)
            } else {
                layer.removeAnimation(forKey: "path")
            }
            layer.path = new
        }
        line.opacity = reduceMotion ? line.opacity : 1
    }

    func rest() {
        shape = nil
        wave = InkWave()
        heights = Glide()
        lastReducedWrite = nil
        for layer in [feather, pool, pool.body, crest, rim, line, bead, beadShape, beadRim, beadLight] as [CALayer] { layer.removeAllAnimations() }
        for layer in [feather, pool, crest, rim, line, bead, beadLight] as [CALayer] { layer.isHidden = true }
        feather.take(.still, reduceMotion: true)
        feather.opacity = 1
        pool.body.opacity = 1
        line.opacity = 1
    }

    #if DEBUG
    var isMoving: Bool {
        [feather, pool.body, crest, line, beadShape, beadLight].contains { !($0.animationKeys() ?? []).isEmpty }
    }
    /// Nil while no feather is drawn.
    var featherPose: FeatherLayer.Pose? { feather.isHidden ? nil : feather.pose }
    var lineOpacity: Float { line.opacity }
    var shownPool: CGRect? { pool.body.presentation()?.frame }
    #endif
}

/// The icon of an app by name: the running one's, else one installed in the usual places.
enum AppIcons {
    static func icon(named name: String) -> NSImage? {
        if let icon = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.icon { return icon }
        let folders = ["/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities"]
        return folders.map { "\($0)/\(name).app" }.first(where: FileManager.default.fileExists).map(NSWorkspace.shared.icon(forFile:))
    }
}
#endif
