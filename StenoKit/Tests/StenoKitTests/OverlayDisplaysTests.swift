#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

/// Dragging the overlay from one display to another, between made-up displays. No window is on
/// screen and the pointer never moves.
@Suite("Dragging the overlay across displays", .serialized)
@MainActor
struct OverlayDisplaysTests {
    /// Two or more displays as macOS arranges them, the first being where the front app is.
    struct Desk: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let displays: [OverlayDisplayDescriptor]
    }

    nonisolated private static func display(_ id: UInt32, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, top: CGFloat = 25, dock: CGFloat = 0, camera: CGFloat = 0) -> OverlayDisplayDescriptor {
        OverlayDisplayDescriptor(id: id, frame: CGRect(x: x, y: y, width: width, height: height),
                                 visibleFrame: CGRect(x: x, y: y + dock, width: width, height: height - dock - top), safeAreaTop: camera, uuid: "display \(id)")
    }

    nonisolated private static let laptop = display(1, 0, 0, 1728, 1117, top: 33, dock: 58, camera: 32)
    nonisolated private static let desks = [
        Desk(testDescription: "three in a row, at different heights", displays: [laptop, display(2, 1728, -300, 1920, 1200), display(3, -3000, 150, 3000, 1300)]),
        Desk(testDescription: "a small one to the right", displays: [laptop, display(2, 1728, 300, 1024, 640)]),
        Desk(testDescription: "one above, wider", displays: [laptop, display(2, -400, 1117, 2560, 1440)]),
        Desk(testDescription: "one below", displays: [laptop, display(2, 200, -900, 1440, 900)]),
        Desk(testDescription: "one above and one to the left, Dock at its side", displays: [laptop, display(2, 0, 1117, 1920, 1080), display(3, -1280, 100, 1280, 800, dock: 70)]),
        Desk(testDescription: "touching at a corner only", displays: [laptop, display(2, 1728, 1117, 1920, 1080)]),
    ]

    private final class Saved { var all: [OverlayArrangement] = [] }

    private func make(_ displays: [OverlayDisplayDescriptor], words: Bool = true, points: CGFloat = 13, arrangement: OverlayArrangement = .init(), saved: Saved? = nil) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.setHostedAccessibilityPreferences(.init(preferredBodyPointSize: points))
        presenter.hostedEvidenceSetDisplays(displays)
        presenter.setLiveTranscriptEnabled(words)
        presenter.setStopAction {}
        presenter.arrangement = arrangement
        if let saved { presenter.onArrangementChanged = { saved.all.append($0) } }
        return presenter
    }

    /// - Parameter front: the display with the front app, which the app names before every dictation.
    private func listen(_ presenter: WaveformOverlayPresenter, front: OverlayDisplayDescriptor? = nil) {
        if let front = front ?? presenter.testing.displays?.first { presenter.pinNextSessionToDisplay(containing: middle(front.frame)) }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
    }

    private func say(_ count: Int, on presenter: WaveformOverlayPresenter) {
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending),
            stablePrefix: (1...count).map { "word\($0)" }.joined(separator: " "), lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
    }

    private func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

    private func onScreen(_ rect: CGRect, _ presenter: WaveformOverlayPresenter) -> CGRect {
        let panel = presenter.hostedEvidenceWindowFrame() ?? .zero
        return CGRect(x: panel.minX + rect.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func pool(_ presenter: WaveformOverlayPresenter) -> CGRect { onScreen(presenter.hostedEvidenceLayout().pool, presenter) }

    private func pieces(_ presenter: WaveformOverlayPresenter) -> CGRect {
        let layout = presenter.hostedEvidenceLayout(), size = presenter.view.look.metrics.featherSize
        var all = layout.frames.values.reduce(layout.pool) { $0.union($1) }
        for other in [layout.backToLive, layout.fold] { if let other { all = all.union(other) } }
        if presenter.hostedEvidenceContent()?.showsFeather == true {
            all = all.union(CGRect(x: layout.nib.x, y: layout.nib.y - size * 0.92, width: size * 0.8, height: size * 0.92))
        }
        return onScreen(all, presenter)
    }

    private func clear(_ display: OverlayDisplayDescriptor) -> CGRect {
        CGRect(x: display.visibleFrame.minX, y: display.visibleFrame.minY, width: display.visibleFrame.width, height: display.clearTop - display.visibleFrame.minY)
    }

    /// Whole on its display, whole in its window, and most of the window there too.
    private func expectWhole(_ presenter: WaveformOverlayPresenter, _ note: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let display = try #require(presenter.hostedEvidenceDisplay()), pieces = pieces(presenter), window = presenter.hostedEvidenceWindowFrame() ?? .zero
        #expect(clear(display).contains(pieces), "\(note): \(pieces) in \(clear(display))", sourceLocation: sourceLocation)
        #expect(window.contains(pieces), "\(note): \(pieces) cut off by \(window)", sourceLocation: sourceLocation)
        let own = window.intersection(display.frame)
        for other in presenter.testing.displays ?? [] where other != display {
            let there = window.intersection(other.frame)
            #expect(own.width * own.height > there.width * there.height, "\(note): more of \(window) is on \(other.id)", sourceLocation: sourceLocation)
        }
    }

    /// A line of pointer positions macOS could report: only those on a display.
    private func path(_ from: CGPoint, _ to: CGPoint, _ displays: [OverlayDisplayDescriptor], every step: CGFloat = 50) -> [CGPoint] {
        let count = max(1, Int(hypot(to.x - from.x, to.y - from.y) / step))
        return (1...count).map { CGPoint(x: from.x + (to.x - from.x) * CGFloat($0) / CGFloat(count), y: from.y + (to.y - from.y) * CGFloat($0) / CGFloat(count)) }
            .filter { point in displays.contains { $0.frame.contains(point) } }
    }

    // MARK: Crossing

    @Test("One drag visits every display and comes back: always whole on one, and under the pointer again where there is room",
          arguments: desks, ["words", "mini", "large text", "message"])
    func visitsAll(desk: Desk, shape: String) async throws {
        let displays = desk.displays, presenter = make(displays, points: shape == "large text" ? 26 : 13,
                                                      arrangement: OverlayArrangement(size: OverlaySize(isMini: shape == "mini")))
        listen(presenter)
        if shape == "words" || shape == "large text" { say(300, on: presenter) }
        if shape == "message" { presenter.show(state: .result(.transcriptionFailed(recordingKept: true), showsWords: true)) }
        let start = pool(presenter), grab = CGPoint(x: start.minX + start.width * 0.4, y: start.midY), held = CGSize(width: grab.x - start.minX, height: start.maxY - grab.y)
        presenter.pressed(at: grab)
        var at = grab, changes = 0, on = presenter.hostedEvidenceDisplay()
        for stop in (displays + displays.reversed()).map({ middle($0.frame) }) {
            for point in path(at, stop, displays) {
                await Task.yield()  // Other tests wait for the main thread.
                presenter.mover.dragged(to: point)
                try expectWhole(presenter, "\(shape) at \(point)")
                let now = try #require(presenter.hostedEvidenceDisplay())
                #expect(now.frame.insetBy(dx: -8, dy: -8).contains(point), "it follows to the pointer's display")
                if now != on { changes += 1 }
                on = now
            }
            at = stop
            // In the middle there is room on every side, so it is held by the point it was taken by.
            let pool = pool(presenter)
            // Only the largest text needs more than half of a small display.
            if shape != "large text" || on?.frame.width ?? 0 > 1_500 { #expect(abs(stop.x - pool.minX - held.width) <= 1, "\(desk) \(stop) \(pool)") }
            if shape == "message" || shape == "mini" { #expect(abs(pool.maxY - stop.y - held.height) <= 1) }
        }
        #expect(on == displays[0] && changes >= 2 * (displays.count - 1))
        presenter.released(clicks: 1)
        #expect(presenter.arrangement.display == nil, "back where it began, it was never moved across")
        presenter.hide()
    }

    @Test("A hand that rests on a shared edge moves nothing back and forth")
    func noFlutter() throws {
        let displays = Self.desks[0].displays, presenter = make(displays)
        listen(presenter)
        let grab = middle(pool(presenter)), edge = displays[0].frame.maxX
        presenter.pressed(at: grab)
        var changes = 0, last = presenter.hostedEvidenceWindowFrame(), on = presenter.hostedEvidenceDisplay()
        // Up to the edge it waits there.
        presenter.mover.dragged(to: CGPoint(x: edge - 1, y: 600))
        let waiting = pool(presenter)
        #expect(presenter.hostedEvidenceDisplay() == displays[0])
        for wobble in [1.0, 3, -2, 5, 7, 0, 7.9, -4, 2] {
            presenter.mover.dragged(to: CGPoint(x: edge + wobble, y: 600))
            #expect(pool(presenter) == waiting, "at \(wobble)")
        }
        last = presenter.hostedEvidenceWindowFrame()
        for wobble in [9.0, 3, -2, 5, -7, 0, 12, -6, 2, 8, -7.9] {
            presenter.mover.dragged(to: CGPoint(x: edge + wobble, y: 600))
            if presenter.hostedEvidenceDisplay() != on { changes += 1 }
            on = presenter.hostedEvidenceDisplay()
        }
        #expect(changes == 1 && on == displays[1] && presenter.hostedEvidenceWindowFrame() != last)
        presenter.mover.dragged(to: CGPoint(x: edge - 9, y: 600))
        #expect(presenter.hostedEvidenceDisplay() == displays[0] && pool(presenter) == waiting)
        presenter.hide()
    }

    @Test("Between displays of the same kind nothing in the window is drawn differently, so only the window moves")
    func sameWindow() throws {
        let displays = [Self.display(1, 0, 0, 2560, 1440), Self.display(2, 2560, 0, 2560, 1440)], presenter = make(displays)
        listen(presenter)
        say(300, on: presenter)
        let grab = middle(pool(presenter))
        presenter.pressed(at: grab)
        presenter.mover.dragged(to: CGPoint(x: 1_700, y: 900))
        let layout = presenter.hostedEvidenceLayout(), words = presenter.view.words.shownLines
        presenter.mover.dragged(to: CGPoint(x: 3_300, y: 900))
        #expect(presenter.hostedEvidenceDisplay() == displays[1])
        #expect(presenter.hostedEvidenceLayout() == layout && presenter.view.words.shownLines == words)
        presenter.hide()
    }

    @Test("A pull on an edge never crosses")
    func pullStays() {
        let displays = Self.desks[0].displays, presenter = make(displays, arrangement: OverlayArrangement(places: ["display 1": OverlayPlace(across: 0.9, inward: 0, isLow: false)], size: OverlaySize(width: 0)))
        listen(presenter)
        let start = pool(presenter), at = CGPoint(x: start.minX + 3, y: start.midY)
        presenter.pressed(at: at, edge: .left)
        presenter.mover.dragged(to: CGPoint(x: -900, y: at.y))
        #expect(presenter.hostedEvidenceDisplay() == displays[0] && pool(presenter).maxX == start.maxX)
        presenter.released(clicks: 1)
        #expect(presenter.arrangement.display == nil && presenter.arrangement.size == OverlaySize())
        presenter.hide()
    }

    // MARK: Afterwards

    private func drag(_ presenter: WaveformOverlayPresenter, to point: CGPoint) {
        let from = middle(pool(presenter))
        presenter.pressed(at: from)
        for step in path(from, point, presenter.testing.displays ?? [], every: 60) { presenter.mover.dragged(to: step) }
        presenter.mover.dragged(to: point)
        presenter.released(clicks: 1)
    }

    @Test("Let go on another display, it keeps that place, stays there for later dictations, and leaves the old place alone")
    func staysThere() throws {
        let displays = Self.desks[0].displays, home = OverlayPlace(across: 0.2, inward: 0.4, isLow: false)
        let saved = Saved(), presenter = make(displays, arrangement: OverlayArrangement(places: ["display 1": home]), saved: saved)
        listen(presenter)
        drag(presenter, to: CGPoint(x: 3_000, y: 400))
        #expect(saved.all.count == 1)
        #expect(presenter.arrangement.display == "display 2" && presenter.arrangement.places["display 1"] == home && presenter.arrangement.places["display 2"] != nil)
        let there = pool(presenter)
        presenter.hide()
        // The front app is on the first display, then the third.
        for display in [displays[0], displays[2]] {
            listen(presenter, front: display)
            #expect(pool(presenter) == there)
            presenter.show(state: .result(.copied(.appChanged), showsWords: true))
            #expect(presenter.hostedEvidenceDisplay() == displays[1])
            presenter.hide()
        }
        // Moved on that display, it still stays there. A double-click changes only the place.
        listen(presenter, front: displays[2])
        drag(presenter, to: CGPoint(x: 2_600, y: 800))
        presenter.pressed(at: middle(pool(presenter)))
        presenter.released(clicks: 2)
        #expect(presenter.arrangement.display == "display 2" && presenter.arrangement.places == ["display 1": home])
        #expect(presenter.hostedEvidenceDisplay() == displays[1])
        // Reset puts everything back, at once.
        presenter.arrangement = OverlayArrangement()
        #expect(presenter.hostedEvidenceDisplay() == displays[2], "where the front app is")
        try expectWhole(presenter, "reset")
        presenter.hide()
    }

    @Test("Never dragged across, it follows the front app")
    func follows() {
        let displays = Self.desks[0].displays, presenter = make(displays)
        listen(presenter)
        drag(presenter, to: CGPoint(x: 900, y: 300))
        #expect(presenter.arrangement.display == nil && presenter.arrangement.places.count == 1)
        presenter.hide()
        for display in displays.reversed() {
            listen(presenter, front: display)
            #expect(presenter.hostedEvidenceDisplay() == display)
            presenter.hide()
        }
    }

    @Test("Its display unplugged, it goes to the front app's, and back to its place when the display returns", arguments: [false, true])
    func unplugged(during: Bool) throws {
        let displays = Self.desks[0].displays, saved = Saved(), presenter = make(displays, saved: saved)
        listen(presenter)
        drag(presenter, to: CGPoint(x: 3_000, y: 400))
        let there = pool(presenter), kept = presenter.arrangement
        if !during { presenter.hide() }
        presenter.hostedEvidenceSetDisplays([displays[0], displays[2]])
        if during { presenter.hostedEvidenceDisplaysChanged() } else { listen(presenter) }
        #expect(presenter.hostedEvidenceDisplay() == displays[0])
        try expectWhole(presenter, "unplugged")
        presenter.hostedEvidenceSetDisplays(displays)
        if during { presenter.hostedEvidenceDisplaysChanged() } else { presenter.hide(); listen(presenter) }
        #expect(pool(presenter) == there)
        #expect(presenter.arrangement == kept && saved.all.count == 1)
        presenter.hide()
    }

    @Test("Unplugging the display under a drag ends the drag on a display that is there")
    func unpluggedUnderADrag() throws {
        let displays = Self.desks[0].displays, presenter = make(displays)
        listen(presenter)
        presenter.pressed(at: middle(pool(presenter)))
        for x in stride(from: CGFloat(900), through: 2_800, by: 100) { presenter.mover.dragged(to: CGPoint(x: x, y: 500)) }
        #expect(presenter.hostedEvidenceDisplay() == displays[1])
        presenter.hostedEvidenceSetDisplays([displays[0]])
        presenter.hostedEvidenceDisplaysChanged()
        #expect(presenter.hostedEvidenceDisplay() == displays[0] && !presenter.mover.isPressed)
        presenter.mover.dragged(to: CGPoint(x: 700, y: 500))
        presenter.released(clicks: 1)
        try expectWhole(presenter, "after")
        presenter.hide()
    }

    @Test("What it shows can change in the middle of a crossing, and it stays with the pointer")
    func changesOnTheWay() throws {
        let displays = Self.desks[0].displays, presenter = make(displays)
        listen(presenter)
        presenter.pressed(at: middle(pool(presenter)))
        presenter.mover.dragged(to: CGPoint(x: 1_700, y: 500))
        presenter.mover.dragged(to: CGPoint(x: 2_800, y: 500))
        for state in [OverlayState.transcribing, .result(.copied(.appChanged), showsWords: true)] {
            presenter.show(state: state)
            #expect(presenter.hostedEvidenceDisplay() == displays[1])
            presenter.mover.dragged(to: CGPoint(x: 2_900, y: 450))
            try expectWhole(presenter, "\(state)")
        }
        presenter.released(clicks: 1)
        #expect(presenter.arrangement.display == "display 2")
        presenter.hide()
    }

    @Test("Captions stay on the front app's display, during the drag and afterwards")
    func captionsStay() {
        let displays = Self.desks[0].displays, presenter = make(displays)
        presenter.setCaptionsEnabled(true)
        listen(presenter)
        say(40, on: presenter)
        let frame = presenter.hostedEvidenceCaptionsFrame()
        #expect(frame.map { displays[0].frame.contains($0) } == true)
        presenter.pressed(at: middle(pool(presenter)))
        for x in stride(from: CGFloat(900), through: 3_200, by: 100) {
            presenter.mover.dragged(to: CGPoint(x: x, y: 500))
            #expect(presenter.hostedEvidenceCaptionsFrame() == frame)
        }
        presenter.released(clicks: 1)
        presenter.hide()
        listen(presenter)
        say(40, on: presenter)
        #expect(presenter.hostedEvidenceDisplay() == displays[1] && presenter.hostedEvidenceCaptionsFrame() == frame)
        presenter.hide()
    }
}
#endif
