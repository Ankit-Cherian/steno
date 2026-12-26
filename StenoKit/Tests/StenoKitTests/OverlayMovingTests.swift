#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

/// Moving the overlay out of the way. Drags are given to the presenter as its view reports them; no
/// window is on screen and the pointer never moves.
@Suite("Moving the overlay", .serialized)
@MainActor
struct OverlayMovingTests {
    nonisolated private static let displays = [OverlayTestDisplays.notched, OverlayTestDisplays.external, OverlayTestDisplays.small, OverlayTestDisplays.sideDock]
    private static let inserted = OverlayState.result(.inserted(appName: "Mail", method: .typed), showsWords: true)
    private static let problem = OverlayState.result(.transcriptionFailed(recordingKept: true), showsWords: false)

    private final class Clock { var now: TimeInterval = 1_000 }
    private final class Saved { var places: [[String: OverlayPlace]] = [] }

    private func make(
        _ display: OverlayDisplayDescriptor = OverlayTestDisplays.external, words: Bool = false, points: CGFloat = 13,
        places: [String: OverlayPlace] = [:], saved: Saved? = nil, clock: Clock? = nil
    ) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.setHostedAccessibilityPreferences(.init(preferredBodyPointSize: points))
        presenter.hostedEvidenceSetDisplay(display)
        presenter.setLiveTranscriptEnabled(words)
        presenter.setStopAction {}
        presenter.arrangement.places = places
        if let saved { presenter.onArrangementChanged = { saved.places.append($0.places) } }
        if let clock { presenter.clock = { clock.now } }
        return presenter
    }

    private func listen(_ presenter: WaveformOverlayPresenter, handsFree: Bool = true) {
        presenter.show(state: .listening(handsFree: handsFree, elapsedSeconds: 0))
    }

    private let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)

    private func say(_ count: Int, _ revision: UInt64, on presenter: WaveformOverlayPresenter) {
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, stablePrefix: (1...count).map { "word\($0)" }.joined(separator: " "),
            lastAcceptedRevision: revision, decodedAudioWatermark: revision * 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
    }

    /// The pool on screen, from the window and the layout inside it.
    private func pool(_ presenter: WaveformOverlayPresenter) -> CGRect { onScreen(presenter.hostedEvidenceLayout().pool, presenter) }

    private func onScreen(_ rect: CGRect, _ presenter: WaveformOverlayPresenter) -> CGRect {
        let panel = presenter.hostedEvidenceWindowFrame() ?? .zero
        return CGRect(x: panel.minX + rect.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Every piece on screen: the pool, the feather, the drops and, while words show, Back to live.
    private func pieces(_ presenter: WaveformOverlayPresenter) -> CGRect {
        let layout = presenter.hostedEvidenceLayout(), size = presenter.view.look.metrics.featherSize
        var all = layout.frames.values.reduce(layout.pool) { $0.union($1) }
        if presenter.hostedEvidenceContent()?.showsFeather == true {
            all = all.union(CGRect(x: layout.nib.x, y: layout.nib.y - size * 0.92, width: size * 0.8, height: size * 0.92))
        }
        if let back = layout.backToLive { all = all.union(back) }
        return onScreen(all, presenter)
    }

    private func drag(_ presenter: WaveformOverlayPresenter, by delta: CGSize, letGo: Bool = true) {
        let from = CGPoint(x: pool(presenter).midX, y: pool(presenter).midY)
        presenter.pressed(at: from)
        for step in 1...4 {
            presenter.mover.dragged(to: CGPoint(x: from.x + delta.width * CGFloat(step) / 4, y: from.y + delta.height * CGFloat(step) / 4))
        }
        if letGo { presenter.released(clicks: 1) }
    }

    private func expectOnScreen(_ presenter: WaveformOverlayPresenter, _ display: OverlayDisplayDescriptor, _ note: String) {
        let clear = CGRect(x: display.visibleFrame.minX, y: display.visibleFrame.minY, width: display.visibleFrame.width,
                           height: display.clearTop - display.visibleFrame.minY)
        let pieces = pieces(presenter)
        #expect(clear.contains(pieces), "\(note): \(pieces) in \(clear)")
        // Nothing is cut off by the window either.
        let window = presenter.hostedEvidenceWindowFrame() ?? .zero
        #expect(window.contains(pieces), "\(note): \(pieces) in the window \(window)")
        // No display beside this one has more of the window, or macOS could show it only there.
        let own = window.intersection(display.frame)
        let sides = [display.frame.minX - window.minX, window.maxX - display.frame.maxX].map { max(0, $0) * window.height }
            + [display.frame.minY - window.minY, window.maxY - display.frame.maxY].map { max(0, $0) * window.width }
        #expect(own.width * own.height > sides.max()!, "\(note): \(window)")
    }

    // MARK: 1. Dragging

    @Test("The overlay follows the pointer point for point, and a press that hardly moves is not a drag")
    func follows() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        let start = pool(presenter), grab = CGPoint(x: start.midX, y: start.midY)
        presenter.pressed(at: grab)
        presenter.mover.dragged(to: CGPoint(x: grab.x + 2, y: grab.y - 3))
        #expect(pool(presenter) == start, "3.6 points is a click")
        for delta in [CGSize(width: 0, height: -4), CGSize(width: 37, height: -120), CGSize(width: -260, height: -90), CGSize(width: 5, height: -300)] {
            presenter.mover.dragged(to: CGPoint(x: grab.x + delta.width, y: grab.y + delta.height))
            #expect(pool(presenter) == start.offsetBy(dx: delta.width, dy: delta.height))
        }
        #expect(saved.places.isEmpty, "nothing is kept until it is let go")
        presenter.released(clicks: 1)
        #expect(saved.places.count == 1)

        presenter.pressed(at: grab)
        presenter.mover.dragged(to: CGPoint(x: grab.x + 3, y: grab.y))
        presenter.released(clicks: 1)
        #expect(saved.places.count == 1 && pool(presenter) == start.offsetBy(dx: 5, dy: -300))
        presenter.hide()
    }

    @Test("Past an edge it waits there, and comes away again when the pointer does")
    func edgeHolds() {
        let presenter = make()
        listen(presenter)
        let start = pool(presenter), grab = CGPoint(x: start.midX, y: start.midY)
        presenter.pressed(at: grab)
        presenter.mover.dragged(to: CGPoint(x: grab.x - 5_000, y: grab.y - 200))
        #expect(pool(presenter).minX == OverlayTestDisplays.external.visibleFrame.minX + 12)
        // The time ticking or the drawing being set again must not pick up from the edge.
        presenter.restyle()
        presenter.mover.dragged(to: CGPoint(x: grab.x - 4_000, y: grab.y - 200))
        #expect(pool(presenter).minX == OverlayTestDisplays.external.visibleFrame.minX + 12)
        presenter.mover.dragged(to: CGPoint(x: grab.x - 100, y: grab.y - 200))
        #expect(pool(presenter) == start.offsetBy(dx: -100, dy: -200))
        presenter.released(clicks: 1)
        presenter.hide()
    }

    @Test("The pool, the time and the feather pick it up; Stop, × and the transparent parts don't")
    func whatPicksItUp() throws {
        let presenter = make(words: true)
        listen(presenter)
        say(300, 1, on: presenter)
        let view = presenter.view, layout = presenter.hostedEvidenceLayout(), container = try #require(view.superview)
        func hit(_ point: CGPoint) -> NSView? { view.hitTest(view.convert(point, to: container)) }
        func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        #expect(hit(middle(layout.pool)) === view, "also over the words, which can hide during a drag")
        #expect(hit(CGPoint(x: layout.pool.minX + 40, y: layout.pool.minY - 8)) === view)
        #expect(hit(CGPoint(x: layout.nib.x + 14, y: layout.nib.y - 24)) === view)
        #expect(hit(middle(try #require(layout.frames[.time]))) === view)
        #expect(hit(middle(try #require(layout.frames[.stop]))) === view.stop)
        #expect(hit(middle(try #require(layout.frames[.discard]))) === view.discard)
        #expect(hit(CGPoint(x: layout.pool.midX, y: layout.pool.maxY + 12)) == nil)
        #expect(hit(CGPoint(x: 4, y: layout.pool.midY)) == nil)
        view.words.scroll(byLines: -4)
        #expect(hit(middle(try #require(layout.backToLive))) === view.backToLive)
        presenter.show(state: .discarded(undoUntil: .distantFuture))
        presenter.hide()
        presenter.onUndoDiscard = {}
        presenter.show(state: .discarded(undoUntil: .distantFuture))
        #expect(hit(middle(try #require(presenter.hostedEvidenceLayout().frames[.action]))) === view.action)
        #expect(view.acceptsFirstMouse(for: nil) && view.words.acceptsFirstMouse(for: nil))
        presenter.hide()
    }

    // MARK: 2. Any state

    @Test("It can be moved while listening, transcribing and on a result, and the dictation goes on")
    func everyState() {
        var stops = 0, cancels = 0
        let presenter = make()
        presenter.setStopAction { stops += 1 }
        presenter.setCancelAction { cancels += 1 }
        listen(presenter, handsFree: false)
        for (name, next) in [("hold", nil), ("transcribing", OverlayState.transcribing), ("result", Self.inserted), ("problem", Self.problem)] {
            if let next { presenter.show(state: next) }
            let state = presenter.state, before = pool(presenter)
            drag(presenter, by: CGSize(width: 40, height: -60))
            #expect(pool(presenter) == before.offsetBy(dx: 40, dy: -60), "\(name)")
            #expect(presenter.state == state && presenter.hostedEvidenceIsVisible(), "\(name)")
        }
        #expect(stops == 0 && cancels == 0)
        presenter.hide()
    }

    @Test("A result doesn't leave in the middle of a drag, whether it was up before or arrives during it", arguments: [false, true])
    func resultWaits(arrives: Bool) {
        let clock = Clock(), presenter = make(clock: clock)
        listen(presenter)
        presenter.show(state: .transcribing)
        if !arrives { presenter.show(state: Self.inserted) }
        drag(presenter, by: CGSize(width: -90, height: -200), letGo: false)
        if arrives { presenter.show(state: Self.inserted) }
        clock.now += 60
        presenter.hostedEvidenceFireResultTimer()
        // The pointer left it behind at an edge.
        presenter.hostedEvidencePointer(inside: false)
        clock.now += 60
        presenter.hostedEvidenceFireResultTimer()
        presenter.finishResultPresentation()
        #expect(presenter.hostedEvidenceIsVisible())
        presenter.released(clicks: 1)
        clock.now += 0.9
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceIsVisible(), "it has a moment left")
        clock.now += 20
        presenter.hostedEvidenceFireResultTimer()
        #expect(!presenter.hostedEvidenceIsVisible())
    }

    @Test("A gathered drop or a message dragged to a side stays under the pointer, on screen and in a window that is mostly there",
          arguments: displays, [13.0, 26])
    func narrowShapes(display: OverlayDisplayDescriptor, points: Double) {
        for state in [OverlayState.transcribing, .noSpeechDetected, Self.problem] {
            for side in [-1.0, 1] as [CGFloat] {
                let presenter = make(display, points: points)
                listen(presenter)
                presenter.show(state: state)
                let start = pool(presenter), grab = CGPoint(x: start.midX, y: start.midY)
                presenter.pressed(at: grab)
                var x = CGFloat(0), last = start
                while abs(x) < display.frame.width {
                    x += side * 17
                    presenter.mover.dragged(to: CGPoint(x: grab.x + x, y: grab.y - 40))
                    let now = pool(presenter)
                    expectOnScreen(presenter, display, "\(state) at \(x)")
                    if now != last { #expect(abs(now.minX - start.minX) <= abs(x) && now.minY == start.minY - 40) }
                    if now.minX != start.minX + x { break }
                    last = now
                }
                // Away from the edge again, all the way to the other side.
                for back in stride(from: x, through: -side * display.frame.width, by: -side * 23) {
                    presenter.mover.dragged(to: CGPoint(x: grab.x + back, y: grab.y - 40))
                    expectOnScreen(presenter, display, "\(state) back at \(back)")
                }
                presenter.mover.dragged(to: CGPoint(x: grab.x, y: grab.y - 40))
                #expect(pool(presenter) == start.offsetBy(dx: 0, dy: -40), "\(state)")
                presenter.released(clicks: 1)
                presenter.hide()
            }
        }
    }

    @Test("What shows can change under a drag, which goes on from there", arguments: [CGSize(width: -300, height: -200), CGSize(width: 3_000, height: -3_000)])
    func changesUnderADrag(delta: CGSize) {
        let presenter = make(words: true)
        listen(presenter)
        say(9, 1, on: presenter)
        let grab = CGPoint(x: pool(presenter).midX, y: pool(presenter).midY)
        drag(presenter, by: delta, letGo: false)
        let changes: [() -> Void] = [
            { say(300, 2, on: presenter) }, { presenter.show(state: .transcribing) }, { presenter.show(state: Self.problem) },
        ]
        for (index, change) in changes.enumerated() {
            change()
            expectOnScreen(presenter, OverlayTestDisplays.external, "change \(index)")
            let before = pool(presenter)
            presenter.mover.dragged(to: CGPoint(x: grab.x + delta.width - 30 * CGFloat(index + 1), y: grab.y + delta.height + 10 * CGFloat(index + 1)))
            let after = pool(presenter)
            if delta.width < 0 { #expect(after == before.offsetBy(dx: -30, dy: 10), "change \(index)") }
            expectOnScreen(presenter, OverlayTestDisplays.external, "after change \(index)")
        }
        presenter.released(clicks: 1)
        presenter.hide()
    }

    @Test("Hiding in the middle of a drag ends it and keeps the place")
    func hiddenUnderADrag() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        drag(presenter, by: CGSize(width: 200, height: -400), letGo: false)
        let dropped = pool(presenter)
        presenter.hide()
        #expect(saved.places.count == 1 && !presenter.mover.isPressed)
        presenter.mover.dragged(to: .zero)
        presenter.released(clicks: 1)
        #expect(saved.places.count == 1)
        listen(presenter)
        #expect(pool(presenter) == dropped)
        presenter.hide()
    }

    // MARK: 3. Staying put

    @Test("It is where it was left for the rest of the dictation and the next one", arguments: [false, true], [CGSize(width: -340, height: -260), CGSize(width: 420, height: -900)])
    func stays(words: Bool, delta: CGSize) {
        let saved = Saved(), presenter = make(words: words, saved: saved)
        listen(presenter)
        drag(presenter, by: delta)
        let left = pool(presenter)
        presenter.restyle()
        #expect(pool(presenter) == left)
        presenter.show(state: .transcribing)
        presenter.show(state: Self.inserted)
        expectOnScreen(presenter, OverlayTestDisplays.external, "result")
        presenter.hide()
        listen(presenter)
        #expect(pool(presenter) == left)
        presenter.hide()
        // And after Steno is opened again.
        let again = make(words: words, places: saved.places.last ?? [:])
        listen(again)
        #expect(pool(again) == left)
        again.hide()
    }

    @Test("A place keeps its edge or its share of the screen when the resolution or the Dock changes")
    func otherResolution() {
        let before = OverlayDisplayDescriptor(id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                              visibleFrame: CGRect(x: 0, y: 56, width: 1728, height: 1028), safeAreaTop: 32, uuid: "A")
        var bigger = before, dock = before
        (bigger.frame, bigger.visibleFrame) = (CGRect(x: 0, y: 0, width: 2056, height: 1329), CGRect(x: 0, y: 56, width: 2056, height: 1240))
        dock.visibleFrame = CGRect(x: 0, y: 140, width: 1728, height: 944)
        let presenter = make(before)
        listen(presenter)
        drag(presenter, by: CGSize(width: 3_000, height: -3_000))
        for display in [bigger, dock] {
            presenter.hostedEvidenceSetDisplay(display)
            presenter.hostedEvidenceDisplaysChanged()
            #expect(pieces(presenter).maxX <= display.visibleFrame.maxX - 12 && pieces(presenter).maxX > display.visibleFrame.maxX - 60)
            #expect(pool(presenter).minY == display.visibleFrame.minY + 12, "just above the Dock")
        }
        presenter.hide()
    }

    @Test("A display that is unplugged sends it to the top centre of another, and has its place back when it returns")
    func unplugged() {
        var one = OverlayTestDisplays.notched, two = OverlayTestDisplays.external
        (one.uuid, two.uuid) = ("ONE", "TWO")
        let presenter = make(two)
        listen(presenter)
        drag(presenter, by: CGSize(width: -500, height: -700))
        let left = pool(presenter)
        presenter.hostedEvidenceSetDisplay(one)
        presenter.hostedEvidenceDisplaysChanged()
        let untouched = make(one)
        listen(untouched)
        #expect(pool(presenter) == pool(untouched))
        drag(presenter, by: CGSize(width: 30, height: -30))
        // It can come back with another number.
        two.id = 77
        presenter.hostedEvidenceSetDisplay(two)
        presenter.hostedEvidenceDisplaysChanged()
        #expect(pool(presenter) == left)
        #expect(Set(presenter.arrangement.places.keys) == ["ONE", "TWO"])
        presenter.hide()
        untouched.hide()
    }

    @Test("A display that goes in the middle of a drag ends the drag")
    func unpluggedUnderADrag() {
        let presenter = make(OverlayTestDisplays.external)
        listen(presenter)
        drag(presenter, by: CGSize(width: -500, height: -700), letGo: false)
        presenter.hostedEvidenceSetDisplay(OverlayTestDisplays.notched)
        presenter.hostedEvidenceDisplaysChanged()
        let there = pool(presenter)
        presenter.mover.dragged(to: CGPoint(x: 100, y: 100))
        #expect(pool(presenter) == there && !presenter.mover.isPressed)
        #expect(presenter.arrangement.places.count == 1)
        presenter.hide()
    }

    @Test("A place that can't be read is dropped", arguments: [
        #"{"across":2,"inward":0.1,"isLow":false}"#, #"{"across":0.5,"inward":-1,"isLow":true}"#, #"{"across":0.5}"#, #""left""#, "7",
    ])
    func unreadable(json: String) {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(OverlayPlace.self, from: Data(json.utf8)) }
    }

    // MARK: 4. On screen

    @Test("Every piece is on screen and clear of the menu bar, the camera and the Dock, dragged anywhere on any display",
          arguments: displays, [13.0, 20, 26])
    func alwaysOnScreen(display: OverlayDisplayDescriptor, points: Double) {
        for words in [false, true] {
            for (dx, dy) in [(-1, 1), (1, 1), (-1, -1), (1, -1), (0, -1), (-1, 0), (1, 0), (0.2, -0.3)] as [(CGFloat, CGFloat)] {
                let presenter = make(display, words: words, points: points)
                presenter.onTryAgain = {}
                presenter.onCopyResult = {}
                let note = "\(display.id) \(points) words \(words) toward \(dx), \(dy)"
                listen(presenter)
                drag(presenter, by: CGSize(width: dx * 4_000, height: dy * 4_000))
                expectOnScreen(presenter, display, note)
                if words {
                    say(300, 1, on: presenter)
                    expectOnScreen(presenter, display, note + " full")
                }
                let still = pool(presenter)
                presenter.showRecordingLimitWarning(limitSeconds: 60)
                #expect(pool(presenter) == still, "\(note): the countdown moved the pool")
                expectOnScreen(presenter, display, note + " countdown")
                for state in [OverlayState.transcribing, Self.inserted, Self.problem] {
                    presenter.show(state: state)
                    expectOnScreen(presenter, display, note + " \(state)")
                }
                presenter.hide()
                // A hold, whose time joins after ten seconds, from the saved place.
                presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
                let hold = pool(presenter)
                presenter.show(state: .listening(handsFree: false, elapsedSeconds: 12))
                #expect(pool(presenter).minX == hold.minX, "\(note): the time moved the pool")
                expectOnScreen(presenter, display, note + " hold")
                presenter.hide()
            }
        }
    }

    @Test("Words grow it down in the upper half and up in the lower half, from the edge it was placed by", arguments: [13.0, 26], [false, true])
    func grows(points: Double, low: Bool) {
        let presenter = make(words: true, points: points)
        listen(presenter)
        drag(presenter, by: CGSize(width: 100, height: low ? -900 : -250))
        let one = pool(presenter), stop = presenter.hostedEvidenceControlScreenFrames()
        for (index, count) in [12, 25, 40, 300].enumerated() {
            say(count, UInt64(index + 1), on: presenter)
            let grown = pool(presenter)
            #expect(low ? grown.minY == one.minY : grown.maxY == one.maxY, "\(count) words")
            #expect(grown.minX == one.minX && presenter.hostedEvidenceControlScreenFrames() == stop, "Stop stays under the pointer")
        }
        #expect(pool(presenter).height > one.height + 40)
        presenter.hide()
    }

    @Test("Dragged across the middle with words showing, the pool turns round without moving")
    func crossesTheMiddle() {
        let presenter = make(words: true)
        listen(presenter)
        say(25, 1, on: presenter)
        let start = pool(presenter), grab = CGPoint(x: start.midX, y: start.midY)
        presenter.pressed(at: grab)
        for step in Array(stride(from: CGFloat(0), through: 1_200, by: 40)) + Array(stride(from: CGFloat(1_200), through: 300, by: -40)) {
            presenter.mover.dragged(to: CGPoint(x: grab.x, y: grab.y - max(4, step)))
            let now = pool(presenter)
            #expect(now == start.offsetBy(dx: 0, dy: -max(4, step)))
            #expect(presenter.hostedEvidenceLayout().growsUp == (now.midY < OverlayRoom(OverlayTestDisplays.external).area.midY))
        }
        presenter.released(clicks: 1)
        presenter.hide()
    }

    // MARK: 5 and 6. Without dragging

    @Test("A double-click puts it back at the top centre; a single click does nothing")
    func doubleClick() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        let home = pool(presenter)
        drag(presenter, by: CGSize(width: -400, height: -800))
        let left = pool(presenter), on = CGPoint(x: left.midX, y: left.midY)
        presenter.pressed(at: on)
        presenter.released(clicks: 1)
        #expect(pool(presenter) == left)
        presenter.pressed(at: on)
        presenter.released(clicks: 2)
        #expect(pool(presenter) == home && presenter.arrangement.places.isEmpty && saved.places.last == [:])
        // The end of a drag that began as a double-click is a drag.
        presenter.pressed(at: CGPoint(x: home.midX, y: home.midY))
        presenter.mover.dragged(to: CGPoint(x: home.midX + 90, y: home.midY - 90))
        presenter.released(clicks: 2)
        #expect(pool(presenter) == home.offsetBy(dx: 90, dy: -90))
        presenter.hide()
    }

    @Test("VoiceOver can move it to the top, to the bottom and back", arguments: [false, true])
    func voiceOver(words: Bool) throws {
        let presenter = make(words: words)
        #expect(presenter.view.accessibilityCustomActions() == nil, "nothing to move while hidden")
        listen(presenter)
        let home = pool(presenter), area = OverlayRoom(OverlayTestDisplays.external).area
        func act(_ name: String) throws {
            let action = try #require(presenter.view.accessibilityCustomActions()?.first { $0.name == name })
            #expect(action.handler?() == true)
        }
        try act("Move to bottom")
        #expect(pool(presenter).minY == area.minY && abs(pool(presenter).midX - home.midX) <= 1)
        drag(presenter, by: CGSize(width: -300, height: 200))
        let across = pool(presenter).minX
        try act("Move to top")
        #expect(pool(presenter).maxY == home.maxY && pool(presenter).minX == across, "it keeps its side")
        try act("Reset position")
        #expect(pool(presenter) == home && presenter.arrangement.places.isEmpty)
        #expect(presenter.hostedEvidenceAnnouncementLog().suffix(3) == ["Moved to the bottom", "Moved to the top", "Back at the top center"])
        presenter.hide()
    }

    @Test("Settings puts it back at once, and what it was told already changes nothing")
    func fromSettings() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        let home = pool(presenter)
        drag(presenter, by: CGSize(width: 250, height: -500))
        let left = pool(presenter)
        presenter.arrangement.places = presenter.arrangement.places
        #expect(pool(presenter) == left)
        presenter.arrangement.places = [:]
        #expect(pool(presenter) == home && saved.places.count == 1, "it doesn't report what it was told")
        presenter.hide()
    }

    @Test("Nobody having moved it, it is exactly where it always was", arguments: displays, [13.0, 26])
    func untouched(display: OverlayDisplayDescriptor, points: Double) {
        let presenter = make(display, points: points), metrics = OverlayMetrics(preferredBodyPointSize: points)
        listen(presenter)
        #expect(pool(presenter).maxY == display.clearTop - 12 - metrics.featherRise)
        let drops = presenter.hostedEvidenceControlScreenFrames().map(\.maxX).max() ?? 0
        if display != OverlayTestDisplays.sideDock || points == 13 { #expect(abs((pool(presenter).minX + drops) / 2 - display.frame.midX) <= 1) }
        presenter.show(state: .transcribing)
        if display != OverlayTestDisplays.sideDock || points == 13 { #expect(abs(pool(presenter).midX - display.frame.midX) <= 1) }
        #expect(presenter.arrangement.places.isEmpty)
        presenter.hide()
    }
}
#endif
