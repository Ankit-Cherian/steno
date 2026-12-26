import AppKit
import Testing
@testable import Steno
@testable import StenoKit

/// Drags the overlay's real window with events given straight to it. The window sits below the
/// desktop, so nothing shows, and no event is posted: the pointer and every other app are left alone.
@MainActor
@Suite("Dragging the overlay's window", .serialized)
struct OverlayDraggingTests {
    /// The pointer as the overlay asks for it, and where it is said to be. The real one is left alone.
    @MainActor private final class Pointer {
        enum Look { case usual, open, closed, sideways }
        var look = Look.usual
        var location = CGPoint.zero
    }

    private struct Rig {
        let pointer = Pointer()
        let presenter: WaveformOverlayPresenter
        let panel: NSPanel
        let screen: NSScreen

        @MainActor var pool: CGRect { onScreen(presenter.hostedEvidenceLayout().pool) }

        @MainActor func onScreen(_ rect: CGRect) -> CGRect {
            CGRect(x: panel.frame.minX + rect.minX, y: panel.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }

        /// A mouse event at a point on screen, as the panel receives it.
        @MainActor func send(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: panel.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
            pointer.location = point
            panel.sendEvent(event)
        }

        /// The pointer moves over the overlay without a button down, as its tracking area reports it.
        @MainActor func move(to point: CGPoint) throws {
            pointer.location = point
            presenter.view.mouseMoved(with: try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: panel.convertPoint(fromScreen: point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }

        @MainActor func leave() throws {
            presenter.view.mouseExited(with: try #require(NSEvent.enterExitEvent(
                with: .mouseExited, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)))
        }

        @MainActor var feather: CGPoint {
            let nib = presenter.hostedEvidenceLayout().nib
            let box = onScreen(CGRect(x: nib.x + 14, y: nib.y - 24, width: 0, height: 0))
            return box.origin
        }
    }

    private func rig(live: Bool = false, reduceMotion: Bool = false) throws -> Rig {
        let screen = try #require(NSScreen.main)
        let presenter = OverlayTransitionFrameTests.makePresenter(live: live)
        presenter.setHostedAccessibilityPreferences(.init(reduceMotion: reduceMotion))
        let panel = try #require(presenter.hostedEvidenceWindowNumber().flatMap { NSApp.window(withWindowNumber: $0) } as? NSPanel)
        panel.level = NSWindow.Level(rawValue: OverlayClickThroughTests.bottomLevel + 2)
        let rig = Rig(presenter: presenter, panel: panel, screen: screen), pointer = rig.pointer
        presenter.view.setPointer = { 
            pointer.look = $0 == .openHand ? .open : $0 == .closedHand ? .closed : $0 == .resizeLeftRight ? .sideways : .usual
         }
        presenter.view.pointerLocation = { pointer.location }
        return rig
    }

    private func say(_ count: Int, on presenter: WaveformOverlayPresenter) {
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending),
            stablePrefix: (1...count).map { "word\($0)" }.joined(separator: " "), lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
    }

    private func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    /// Milliseconds this thread has worked, without the time it waited for the window server.
    private var worked: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    /// Prints how long steps took and how much of that was Steno's own work, which has 8 ms.
    ///
    /// The limit is checked in a run of its own, with STENO_CHECK_TIMING set: the release checklist has
    /// the command. macOS keeps every window that ever showed SwiftUI, and hundreds of them, left by
    /// the other tests, each add to what a step costs here. The app has a handful.
    private func expectQuick(_ name: String, _ steps: [(took: Double, work: Double)]) {
        let took = steps.map(\.took).sorted(), work = steps.map(\.work).sorted()
        print("\(name) \(steps.count) steps: middle \(took[took.count / 2]) ms, 99% \(took[took.count * 99 / 100]) ms, slowest \(took.last!) ms, over 8 ms \(took.count { $0 > 8 }); own work: middle \(work[work.count / 2]) ms, slowest \(work.last!) ms")
        guard ProcessInfo.processInfo.environment["STENO_CHECK_TIMING"] != nil else { return }
        print("\(name) checked against 8 ms")
        // The slowest of a few says more about this Mac at that moment than about Steno.
        #expect(work[work.count < 100 ? work.count / 2 : work.count * 99 / 100] < 8, "\(name)")
    }

    @Test("Pressing the pool or its words and dragging moves the window with the pointer; nothing else changes", arguments: [false, true])
    func dragsTheWindow(live: Bool) throws {
        let rig = try rig(live: live), presenter = rig.presenter
        defer { presenter.hide() }
        var stops = 0, cancels = 0
        presenter.setStopAction { stops += 1 }
        presenter.setCancelAction { cancels += 1 }
        let key = NSApp.keyWindow, wasActive = NSApp.isActive
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        if live { say(300, on: presenter) }
        let start = rig.pool, grab = middle(start), state = presenter.state
        try rig.send(.leftMouseDown, at: grab)
        for step in 1...30 {
            let delta = CGSize(width: -4 * CGFloat(step), height: -6 * CGFloat(step))
            try rig.send(.leftMouseDragged, at: CGPoint(x: grab.x + delta.width, y: grab.y + delta.height))
            #expect(rig.pool == start.offsetBy(dx: delta.width, dy: delta.height), "step \(step)")
        }
        try rig.send(.leftMouseUp, at: CGPoint(x: grab.x - 120, y: grab.y - 180))
        #expect(rig.pool == start.offsetBy(dx: -120, dy: -180))
        #expect(presenter.arrangement.places.count == 1 && presenter.state == state && stops == 0 && cancels == 0)
        #expect(NSApp.keyWindow === key && !rig.panel.isKeyWindow && NSApp.isActive == wasActive)
    }

    @Test("A press that starts on Stop, × or Back to live does what it always did, and dragging it moves nothing")
    func buttonsStayButtons() throws {
        let rig = try rig(live: true), presenter = rig.presenter
        defer { presenter.hide() }
        var stops = 0, cancels = 0
        presenter.setStopAction { stops += 1 }
        presenter.setCancelAction { cancels += 1 }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        presenter.view.words.scroll(byLines: -4)
        let layout = presenter.hostedEvidenceLayout(), before = rig.panel.frame
        func pressAndDrag(_ rect: CGRect?) throws {
            let point = middle(rig.onScreen(try #require(rect)))
            try rig.send(.leftMouseDown, at: point)
            for step in 1...5 {
                let moved: CGFloat = 20 * CGFloat(step)
                try rig.send(.leftMouseDragged, at: CGPoint(x: point.x - moved, y: point.y - moved))
            }
            try rig.send(.leftMouseUp, at: CGPoint(x: point.x - 100, y: point.y - 100))
        }
        #expect(presenter.view.words.page.isReadingBack)
        try pressAndDrag(layout.backToLive)
        #expect(!presenter.view.words.page.isReadingBack)
        try pressAndDrag(layout.frames[.stop])
        #expect(stops == 1)
        presenter.view.discard.setShown(true)
        try pressAndDrag(layout.frames[.discard])
        #expect(cancels == 1)
        #expect(rig.panel.frame == before && presenter.arrangement.places.isEmpty)
    }

    @Test("A drag that began on the words goes on after they are gone")
    func wordsLeaveUnderADrag() throws {
        let rig = try rig(live: true), presenter = rig.presenter
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        let grab = middle(rig.pool)
        try rig.send(.leftMouseDown, at: grab)
        try rig.send(.leftMouseDragged, at: CGPoint(x: grab.x, y: grab.y - 100))
        presenter.show(state: .transcribing)
        #expect(presenter.view.words.isHidden)
        let before = rig.pool
        try rig.send(.leftMouseDragged, at: CGPoint(x: grab.x + 50, y: grab.y - 140))
        #expect(rig.pool == before.offsetBy(dx: 50, dy: -40))
        try rig.send(.leftMouseUp, at: CGPoint(x: grab.x + 50, y: grab.y - 140))
        #expect(!presenter.mover.isPressed && rig.pointer.look != .closed)
    }

    @Test("Scrolling still reads the words back after the overlay was moved")
    func stillScrolls() throws {
        let rig = try rig(live: true), presenter = rig.presenter
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        let grab = middle(rig.pool)
        try rig.send(.leftMouseDown, at: grab)
        try rig.send(.leftMouseDragged, at: CGPoint(x: grab.x + 60, y: grab.y - 120))
        try rig.send(.leftMouseUp, at: CGPoint(x: grab.x + 60, y: grab.y - 120))
        let before = rig.panel.frame
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        let hit = try #require(presenter.view.hitTest(rig.panel.convertPoint(fromScreen: middle(rig.pool))))
        hit.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        #expect(presenter.view.words.page.isReadingBack && rig.panel.frame == before)
    }

    @Test("A double-click takes it back to the top centre, gliding unless motion is reduced", arguments: [false, true])
    func doubleClick(reduceMotion: Bool) async throws {
        let rig = try rig(reduceMotion: reduceMotion), presenter = rig.presenter
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let home = rig.panel.frame, grab = middle(rig.pool), there = CGPoint(x: grab.x + 150, y: grab.y - 200)
        try rig.send(.leftMouseDown, at: grab)
        try rig.send(.leftMouseDragged, at: there)
        try rig.send(.leftMouseUp, at: there)
        #expect(rig.panel.frame == home.offsetBy(dx: 150, dy: -200))
        for clicks in 1...2 {
            try rig.send(.leftMouseDown, at: there, clicks: clicks)
            try rig.send(.leftMouseUp, at: there, clicks: clicks)
        }
        #expect(presenter.arrangement.places.isEmpty)
        #expect((rig.panel.frame == home) == reduceMotion && presenter.mover.isGliding == !reduceMotion)
        #expect(await eventuallyOnMain { rig.panel.frame == home && !presenter.mover.isGliding })
    }

    @Test("A click lets a gliding overlay go on; a drag picks it up where it is")
    func whileGliding() async throws {
        let rig = try rig(), presenter = rig.presenter
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let home = rig.panel.frame
        for drags in [false, true] {
            // Caught on its way: moved, and not there yet. A busy Mac can miss a whole glide.
            for _ in 0..<20 {
                presenter.move(.bottom)
                try #require(await eventuallyOnMain { !presenter.mover.isGliding })
                let low = rig.panel.frame
                presenter.move(.reset)
                #expect(presenter.mover.isGliding)
                #expect(await eventuallyOnMain { rig.panel.frame != low })
                if presenter.mover.isGliding { break }
            }
            try #require(presenter.mover.isGliding)
            let grab = CGPoint(x: rig.panel.frame.minX + presenter.hostedEvidenceLayout().pool.midX, y: rig.panel.frame.maxY - presenter.hostedEvidenceLayout().pool.midY)
            presenter.pressed(at: grab)
            if drags {
                let caught = rig.panel.frame
                presenter.mover.dragged(to: CGPoint(x: grab.x - 9, y: grab.y))
                #expect(!presenter.mover.isGliding && abs(rig.panel.frame.minY - caught.minY) <= 1 && abs(rig.panel.frame.minX - caught.minX) <= 1)
                presenter.mover.dragged(to: CGPoint(x: grab.x - 49, y: grab.y))
                #expect(abs(rig.panel.frame.minX - caught.minX + 40) <= 1)
            }
            presenter.released(clicks: 1)
            #expect(presenter.arrangement.places.isEmpty == !drags)
            if !drags { #expect(await eventuallyOnMain { rig.panel.frame == home }) }
        }
    }

    @Test("Moved into a corner, the pool, the time and the feather take the pointer and every transparent part passes it on",
          arguments: [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0)])
    func clickThrough(across: Double, up: Double) async throws {
        let rig = try rig(), presenter = rig.presenter, panel = rig.panel
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let grab = middle(rig.pool), corner = CGPoint(x: grab.x + across * 9_000, y: grab.y + up * 9_000)
        try rig.send(.leftMouseDown, at: grab)
        try rig.send(.leftMouseDragged, at: corner)
        try rig.send(.leftMouseUp, at: corner)
        let below = OverlayClickThroughTests.plainWindow(panel.frame.insetBy(dx: -40, dy: -40), level: OverlayClickThroughTests.bottomLevel + 1)
        let above = OverlayClickThroughTests.plainWindow(CGRect(x: rig.screen.frame.midX, y: rig.screen.frame.midY, width: 8, height: 8), level: OverlayClickThroughTests.bottomLevel + 3)
        defer {
            below.orderOut(nil)
            above.orderOut(nil)
        }
        func window(at point: CGPoint) -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: above.windowNumber) }
        let layout = presenter.hostedEvidenceLayout(), pool = rig.pool
        try #require(rig.screen.visibleFrame.contains(pool))
        try #require(await eventuallyOnMain { window(at: middle(pool)) == panel.windowNumber }, "the pool never took a click")
        #expect(window(at: middle(rig.onScreen(try #require(layout.frames[.time])))) == panel.windowNumber)
        #expect(window(at: middle(rig.onScreen(try #require(layout.frames[.stop])))) == panel.windowNumber)
        var asked = 0
        for x in stride(from: panel.frame.minX + 4, to: panel.frame.maxX, by: 24) {
            for y in stride(from: panel.frame.minY + 4, to: panel.frame.maxY, by: 24) {
                let point = CGPoint(x: x, y: y)
                let pieces = layout.frames.values.reduce(layout.pool) { $0.union($1) }
                // Clear of the pieces, the feather and the shadow under them.
                let drawn = rig.onScreen(pieces.union(CGRect(x: layout.nib.x - 20, y: layout.nib.y - 60, width: 80, height: 60))).insetBy(dx: -26, dy: -30)
                guard rig.screen.visibleFrame.contains(point), !drawn.contains(point) else { continue }
                #expect(window(at: point) == below.windowNumber, "a click at \(point) went elsewhere")
                asked += 1
            }
        }
        #expect(asked > 10, "only \(asked) points")
    }

    @Test("The empty part that hangs over the menu bar, a display above or the Dock passes every click on", arguments: [
        "menu bar", "display above", "Dock",
    ])
    func hangsOver(what: String) async throws {
        let rig = try rig(), presenter = rig.presenter, panel = rig.panel
        // Made-up displays on a real screen, so this doesn't depend on where this Mac has its menu
        // bar, camera and Dock. For the display above, the lower half of the screen is the display.
        let screen = try #require(NSScreen.screens.first).frame
        let height = what == "display above" ? screen.height / 2 : screen.height
        let menuBar: CGFloat = what == "menu bar" ? 30 : 0
        let display = OverlayDisplayDescriptor(
            id: 9, frame: CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: height),
            visibleFrame: CGRect(x: screen.minX, y: screen.minY + 80, width: screen.width, height: height - 80 - menuBar), safeAreaTop: 0)
        presenter.hostedEvidenceSetDisplay(display)
        defer { presenter.hide() }
        if what == "Dock" { presenter.arrangement.places = [display.key: OverlayPlace(across: 0.5, inward: 0, isLow: true)] }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let below = OverlayClickThroughTests.plainWindow(panel.frame.insetBy(dx: -40, dy: -40), level: OverlayClickThroughTests.bottomLevel + 1)
        let above = OverlayClickThroughTests.plainWindow(CGRect(x: screen.minX, y: screen.midY, width: 8, height: 8), level: OverlayClickThroughTests.bottomLevel + 3)
        defer {
            below.orderOut(nil)
            above.orderOut(nil)
        }
        func window(at point: CGPoint) -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: above.windowNumber) }
        let clicked = middle(rig.pool)
        try #require(await eventuallyOnMain { window(at: clicked) == panel.windowNumber }, "the pool never took a click at \(clicked): it went to \(window(at: clicked)), not \(panel.windowNumber) (below \(below.windowNumber), above \(above.windowNumber)), window \(panel.frame)")

        let low = what == "Dock", edge = low ? display.visibleFrame.minY : display.clearTop
        let over = low ? CGRect(x: panel.frame.minX, y: panel.frame.minY, width: panel.frame.width, height: edge - panel.frame.minY)
            : CGRect(x: panel.frame.minX, y: edge, width: panel.frame.width, height: panel.frame.maxY - edge)
        try #require(over.height > 20, "the window doesn't reach past \(edge): \(panel.frame)")
        #expect(presenter.visiblePieces().allSatisfy { !$0.frame.intersects(over) })
        var asked = 0
        for x in stride(from: over.minX + 2, to: over.maxX, by: 12) {
            for y in stride(from: over.minY + 2, to: over.maxY, by: 6) where screen.contains(CGPoint(x: x, y: y)) {
                #expect(window(at: CGPoint(x: x, y: y)) == below.windowNumber, "a click at \(x), \(y) went elsewhere")
                #expect(presenter.view.hitTest(panel.convertPoint(fromScreen: CGPoint(x: x, y: y))) == nil)
                asked += 1
            }
        }
        #expect(asked > 100, "only \(asked) points")
    }

    // MARK: The pointer

    @Test("An open hand over the ink, the feather and the time; the usual pointer over every button and beside the overlay")
    func openHand() throws {
        let rig = try rig(live: true), presenter = rig.presenter, look = rig.pointer
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        presenter.view.words.scroll(byLines: -4)
        let layout = presenter.hostedEvidenceLayout()
        func over(_ rect: CGRect?) throws -> Pointer.Look {
            try rig.move(to: middle(rig.onScreen(try #require(rect))))
            return look.look
        }
        for (name, rect) in [("Stop", layout.frames[.stop]), ("×", layout.frames[.discard]), ("Back to live", layout.backToLive)] {
            #expect(try over(layout.pool) == .open)
            #expect(try over(rect) == .usual, "\(name)")
        }
        #expect(try over(layout.frames[.time]) == .open)
        try rig.move(to: rig.feather)
        #expect(look.look == .open)
        #expect(try over(CGRect(x: layout.pool.midX, y: layout.pool.maxY + 12, width: 0, height: 0)) == .usual)

        presenter.show(state: .discarded(undoUntil: .distantFuture))
        let message = presenter.hostedEvidenceLayout()
        #expect(try over(message.frames[.title]) == .open)
        #expect(try over(message.frames[.action]) == .usual)
    }

    @Test("A closed hand for the whole drag, also past an edge where the overlay stops, and then whatever is under the pointer")
    func closedHand() throws {
        let rig = try rig(), presenter = rig.presenter, look = rig.pointer
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let grab = middle(rig.pool), near = CGPoint(x: grab.x - 80, y: grab.y - 120), past = CGPoint(x: grab.x - 9_000, y: grab.y - 120)
        try rig.send(.leftMouseDown, at: grab)
        #expect(look.look == .closed)
        try rig.send(.leftMouseDragged, at: near)
        #expect(look.look == .closed)
        try rig.send(.leftMouseUp, at: near)
        #expect(look.look == .open, "still over it")

        try rig.send(.leftMouseDown, at: near)
        try rig.send(.leftMouseDragged, at: past)
        #expect(!rig.pool.contains(past))
        try rig.leave()
        #expect(look.look == .closed, "leaving it behind at an edge doesn't end the drag")
        presenter.show(state: .transcribing)
        #expect(look.look == .closed, "nor does what it shows")
        try rig.send(.leftMouseDragged, at: CGPoint(x: past.x + 10, y: past.y))
        #expect(look.look == .closed)
        try rig.send(.leftMouseUp, at: past)
        #expect(look.look == .usual, "nothing to drag there")

        // A press on a button never shows it.
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let stop = middle(rig.onScreen(try #require(presenter.hostedEvidenceLayout().frames[.stop])))
        try rig.send(.leftMouseDown, at: stop)
        try rig.send(.leftMouseDragged, at: CGPoint(x: stop.x - 40, y: stop.y))
        #expect(look.look == .usual)
        try rig.send(.leftMouseUp, at: CGPoint(x: stop.x - 40, y: stop.y))
    }

    @Test("Arrows over the side edges and for the whole pull; pulling one makes the pill narrower and moves nothing else", arguments: [true, false])
    func edges(left: Bool) throws {
        let rig = try rig(live: true), presenter = rig.presenter, look = rig.pointer
        defer { presenter.hide() }
        var stops = 0
        presenter.setStopAction { stops += 1 }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        let start = rig.pool, window = rig.panel.frame, sign: CGFloat = left ? 1 : -1
        let edge = CGPoint(x: left ? start.minX + 3 : start.maxX - 3, y: start.midY)
        try rig.move(to: edge)
        #expect(look.look == .sideways)
        try rig.move(to: CGPoint(x: edge.x + sign * 12, y: edge.y))
        #expect(look.look == .open)
        try rig.send(.leftMouseDown, at: edge)
        for step in 1...20 {
            let inward = 8 * CGFloat(step)
            try rig.send(.leftMouseDragged, at: CGPoint(x: edge.x + sign * inward, y: edge.y - 3 * CGFloat(step)))
            #expect(look.look == .sideways)
            #expect(rig.pool.width == start.width - inward && rig.pool.maxY == start.maxY)
            #expect(left ? rig.pool.maxX == start.maxX : rig.pool.minX == start.minX)
        }
        #expect(rig.panel.frame == window, "the window stays, what is in it changes")
        try rig.send(.leftMouseUp, at: CGPoint(x: edge.x + sign * 160, y: edge.y))
        #expect(look.look == .sideways, "still on the edge")
        #expect(presenter.arrangement.places.isEmpty && presenter.arrangement.size.width < 1 && stops == 0)
        try rig.leave()
        #expect(look.look == .usual)

        // Without words of its own there is nothing to pull: the edge moves it like the rest.
        presenter.hide()
        presenter.setLiveTranscriptEnabled(false)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        try rig.move(to: CGPoint(x: rig.pool.minX + 3, y: rig.pool.midY))
        #expect(look.look == .open)
    }

    @Test("The button shows only while the pointer is on the overlay, can be reached, and folds it in one click")
    func foldButton() async throws {
        let rig = try rig(live: true, reduceMotion: true), presenter = rig.presenter, look = rig.pointer
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(300, on: presenter)
        let button = presenter.view.fold
        #expect(button.isHidden)
        try rig.move(to: middle(rig.pool))
        #expect(!button.isHidden && look.look == .open)
        let at = middle(rig.onScreen(try #require(presenter.hostedEvidenceLayout().fold)))
        // On the way up to it nothing hides it.
        for y in stride(from: rig.pool.maxY - 2, to: at.y, by: 1) {
            try rig.move(to: CGPoint(x: at.x, y: y))
            #expect(!button.isHidden, "at \(y)")
        }
        try rig.move(to: at)
        #expect(look.look == .usual)
        let stop = rig.onScreen(try #require(presenter.hostedEvidenceLayout().frames[.stop]))
        for mini in [true, false] {
            try rig.send(.leftMouseDown, at: at)
            try rig.send(.leftMouseUp, at: at)
            #expect(presenter.arrangement.size.isMini == mini && !button.isHidden, "a second click undoes it")
            #expect(rig.onScreen(try #require(presenter.hostedEvidenceLayout().frames[.stop])) == stop)
        }
        try rig.send(.leftMouseDown, at: middle(rig.pool))
        #expect(button.isHidden, "not during a drag")
        try rig.send(.leftMouseUp, at: middle(rig.pool))
        #expect(!button.isHidden)
        try rig.leave()
        #expect(button.isHidden)
    }

    @Test("Across the displays this Mac has, or on its only one: whole on one at every step, sharp on each, and quick")
    func acrossRealDisplays() async throws {
        let rig = try rig(live: true), presenter = rig.presenter, panel = rig.panel
        defer { presenter.hide() }
        let key = NSApp.keyWindow, wasActive = NSApp.isActive
        presenter.pinNextSessionToDisplay(containing: middle(rig.screen.frame))
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(5_000, on: presenter)
        var at = middle(rig.pool), steps: [(took: Double, work: Double)] = [], crossings = steps, on = presenter.hostedEvidenceDisplay()
        let screens = NSScreen.screens
        try rig.send(.leftMouseDown, at: at)
        for _ in 0..<2 {
            for screen in screens + screens.reversed() {
                let stop = middle(screen.frame), from = at, count = Int(hypot(stop.x - from.x, stop.y - from.y) / 30)
                for step in 1...max(1, count) {
                    let share = CGFloat(step) / CGFloat(max(1, count))
                    at = CGPoint(x: from.x + (stop.x - from.x) * share, y: from.y + (stop.y - from.y) * share)
                    // The real pointer is always on a display.
                    guard screens.contains(where: { $0.frame.contains(at) }) else { continue }
                    let began = CACurrentMediaTime(), before = worked
                    try autoreleasepool {
                        try rig.send(.leftMouseDragged, at: at)
                        CATransaction.flush()
                    }
                    let took = (took: (CACurrentMediaTime() - began) * 1_000, work: worked - before)
                    let display = try #require(presenter.hostedEvidenceDisplay())
                    if display == on { steps.append(took) } else { crossings.append(took) }
                    on = display
                    let clear = CGRect(x: display.visibleFrame.minX, y: display.visibleFrame.minY, width: display.visibleFrame.width, height: display.clearTop - display.visibleFrame.minY)
                    for piece in presenter.visiblePieces() { #expect(clear.contains(piece.frame), "\(piece) in \(clear)") }
                    // At the pace of a real pointer. Late news of an earlier move arrives here, and
                    // would put the window back.
                    try await Task.sleep(for: .milliseconds(8))
                    #expect(panel.frame == presenter.mover.home)
                }
                // macOS agrees which display it is on, and it is drawn for that one.
                #expect(await eventuallyOnMain { panel.screen?.frame == screen.frame && panel.backingScaleFactor == screen.backingScaleFactor })
                #expect(presenter.view.words.lineScales == [screen.backingScaleFactor])
            }
        }
        try rig.send(.leftMouseUp, at: at)
        #expect(NSApp.keyWindow === key && !panel.isKeyWindow && NSApp.isActive == wasActive)
        expectQuick("DRAG", steps)
        #expect(crossings.isEmpty == (screens.count == 1))
        if !crossings.isEmpty { expectQuick("CROSS", crossings) }
    }

    @Test("Words stay inside the ink while it grows, folds and opens under one pull, and the ink keeps up", arguments: [false, true])
    func wordsStayInTheInk(low: Bool) async throws {
        let rig = try rig(live: true), presenter = rig.presenter, view = presenter.view
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        if low { presenter.move(.bottom) }
        var seen = 0, worst: CGFloat = 0
        func look() {
            // What is on screen. Until a change is drawn, the words' new place is known and the ink's isn't.
            CATransaction.flush()
            guard !view.words.isHidden, let ink = view.shownInk, let words = view.words.shownRect else { return }
            seen += 1
            worst = max(worst, ink.minX - words.minX, words.maxX - ink.maxX, ink.minY - words.minY, words.maxY - ink.maxY)
        }
        func wait(_ steps: Int) async throws {
            for _ in 0..<steps {
                try await Task.sleep(for: .milliseconds(8))
                look()
            }
        }
        try await wait(40)
        say(300, on: presenter)
        try await wait(50)
        let edge = CGPoint(x: rig.pool.minX + 3, y: rig.pool.midY)
        try rig.send(.leftMouseDown, at: edge)
        var opened: CFTimeInterval?, wasMini = false, checked = 0
        for inward in Array(stride(from: 0, through: 330, by: 6)) + Array(stride(from: 330, through: 0, by: -4)) {
            try rig.send(.leftMouseDragged, at: CGPoint(x: edge.x + CGFloat(inward), y: edge.y))
            try await wait(1)
            let isMini = presenter.arrangement.size.isMini
            if wasMini, !isMini { opened = CACurrentMediaTime() }
            wasMini = isMini
            if let opened, CACurrentMediaTime() - opened > 0.35, let ink = view.shownInk {
                checked += 1
                #expect(abs(ink.width - presenter.hostedEvidenceLayout().pool.width) < 8, "the ink fell behind at \(inward)")
            }
        }
        try rig.send(.leftMouseUp, at: edge)
        try await wait(30)
        #expect(seen > 150, "seen \(seen)")
        #expect(checked > 10, "checked \(checked)")
        #expect(worst < 1.5, "words \(worst) points outside the ink")
    }

    @Test("With 30 minutes of words, a pull stays quick and keeps nothing it doesn't need")
    func longPull() throws {
        let rig = try rig(live: true), presenter = rig.presenter
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(5_000, on: presenter)
        let start = rig.pool, edge = CGPoint(x: start.minX + 3, y: start.midY)
        try rig.send(.leftMouseDown, at: edge)
        var steps: [(took: Double, work: Double)] = [], most = 0
        func memory() -> Int {
            var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
            return Int(info.phys_footprint)
        }
        var before = 0
        for lap in 0..<20 {
            for step in 0..<200 {
                let inward = 320 * abs(sin(Double(step) / 200 * .pi))
                let size = presenter.arrangement.size, began = CACurrentMediaTime(), worked = worked
                try autoreleasepool {
                    try rig.send(.leftMouseDragged, at: CGPoint(x: edge.x + inward, y: edge.y))
                    CATransaction.flush()
                }
                // Past the narrowest and in mini, most steps have nothing to do.
                if presenter.arrangement.size != size { steps.append(((CACurrentMediaTime() - began) * 1_000, self.worked - worked)) }
                most = max(most, presenter.view.words.layerCount)
            }
            if lap == 4 { before = memory() }
        }
        try rig.send(.leftMouseUp, at: edge)
        let grown = Double(memory() - before) / 1_048_576
        expectQuick("PULL", steps)
        print("PULL lines kept \(most), memory \(grown) MB")
        #expect(steps.count > 2_000 && most <= 24 && grown < 8)
    }

    @Test("The pointer is given back on leaving, and when the overlay hides, shrinks or goes away under it")
    func givenBack() async throws {
        let rig = try rig(live: true), presenter = rig.presenter, look = rig.pointer
        defer { presenter.hide() }
        func rest() throws {
            presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
            try rig.move(to: CGPoint(x: rig.pool.minX + 60, y: rig.pool.midY))
            try #require(look.look == .open)
        }
        try rest()
        try rig.leave()
        #expect(look.look == .usual)

        try rest()
        presenter.hide()
        #expect(look.look == .usual, "hidden under it")

        try rest()
        try rig.send(.leftMouseDown, at: look.location)
        try rig.send(.leftMouseDragged, at: CGPoint(x: look.location.x + 30, y: look.location.y - 60))
        #expect(look.look == .closed)
        presenter.hide()
        #expect(look.look == .usual, "hidden in the middle of a drag")
        try rig.send(.leftMouseUp, at: look.location)
        #expect(look.look == .usual)
        presenter.arrangement.places = [:]

        // The wide pool gathers into a drop somewhere else.
        try rest()
        presenter.show(state: .transcribing)
        try #require(!rig.pool.contains(look.location))
        #expect(look.look == .usual, "replaced under it")
        presenter.hide()

        // It stays while there is still something to drag under it.
        try rest()
        presenter.restyle()
        #expect(look.look == .open)

        // A double-click sends it home from under the pointer.
        let grab = look.location, there = CGPoint(x: grab.x, y: grab.y - 300)
        try rig.send(.leftMouseDown, at: grab)
        try rig.send(.leftMouseDragged, at: there)
        try rig.send(.leftMouseUp, at: there)
        #expect(look.look == .open)
        try rig.send(.leftMouseDown, at: there, clicks: 2)
        try rig.send(.leftMouseUp, at: there, clicks: 2)
        #expect(await eventuallyOnMain { !presenter.mover.isGliding })
        #expect(look.look == .usual)
    }

    @Test("Resting on the feather shows the hand but holds a result no longer than before; the pool still holds it")
    func featherHoldsNothing() throws {
        let rig = try rig(), presenter = rig.presenter
        defer { presenter.hide() }
        var now: TimeInterval = 1_000
        presenter.clock = { now }
        for (name, onFeather) in [("feather", true), ("pool", false)] {
            presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
            presenter.show(state: .transcribing)
            presenter.show(state: .result(.copied(.appChanged), showsWords: true))
            try #require(presenter.hostedEvidenceContent()?.showsFeather == true)
            if onFeather { try rig.move(to: middle(rig.pool)) }
            try rig.move(to: onFeather ? rig.feather : middle(rig.pool))
            #expect(rig.pointer.look == .open, "\(name)")
            now += 60
            presenter.hostedEvidenceFireResultTimer()
            #expect((presenter.isFadingOut || !presenter.hostedEvidenceIsVisible()) == onFeather, "\(name)")
            presenter.hide()
        }
    }
}
