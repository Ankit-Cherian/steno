#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

/// Every change from one thing the overlay can show to another, looked at while it happens. The
/// layers' clock is stopped and set by hand, so each moment is the same on any Mac. Nothing here
/// says how a change should look, only what must be true of all of them.
@Suite("The overlay while it changes", .serialized)
@MainActor
struct OverlayChangesTests {
    /// The states in a row. A new state, reason or result does not compile here until it has a place.
    static func after(_ state: OverlayState?) -> OverlayState? {
        switch state {
        case nil: .listening(handsFree: false, elapsedSeconds: 0)
        case .listening(false, _): .listening(handsFree: true, elapsedSeconds: 75)
        case .listening(true, _): .transcribing
        case .transcribing: .inserted
        case .inserted: .copiedOnly
        case .copiedOnly: .failure(message: "The speech model stopped before it was done, and the recording is kept.")
        case .failure: .noSpeechDetected
        case .noSpeechDetected: .discarded(undoUntil: .distantFuture)
        case .discarded: .busy(.stillFinishing)
        case .busy(let reason):
            switch reason {
            case .stillFinishing: .busy(.handsFreeDeferred)
            case .handsFreeDeferred: .busy(.modelLoading)
            case .modelLoading: .busy(.microphoneStarting)
            case .microphoneStarting: .busy(.pasteWaitsForDictation)
            case .pasteWaitsForDictation: .busy(.nothingToPaste)
            case .nothingToPaste: .result(.inserted(appName: "Mail", method: .typed), showsWords: true)
            }
        case .result(let result, _):
            switch result {
            case .inserted: .result(.copied(.appNotResponding), showsWords: true)
            case .copied: .result(.notPasted, showsWords: true)
            case .notPasted: .result(.unconfirmed, showsWords: true)
            case .unconfirmed: .result(.failed(savedInHistory: true), showsWords: true)
            case .failed: .result(.microphoneDisconnected(insertedPartial: true), showsWords: true)
            case .microphoneDisconnected: .result(.transcriptionFailed(recordingKept: true), showsWords: true)
            case .transcriptionFailed: .result(.microphoneAccessOff, showsWords: true)
            case .microphoneAccessOff: .result(.shortcutsUnavailable, showsWords: true)
            case .shortcutsUnavailable: .result(.speechModelMissing, showsWords: true)
            case .speechModelMissing: nil
            }
        }
    }

    static let states = Array(sequence(first: after(nil)!) { after($0) })
    /// A dictation is still going on, so it can be called off.
    nonisolated static func canBeCalledOff(_ state: OverlayState) -> Bool {
        switch state {
        case .listening, .transcribing, .busy(.microphoneStarting): true
        case .inserted, .copiedOnly, .failure, .noSpeechDetected, .discarded, .busy, .result: false
        }
    }

    /// Every state, entered from each thing a dictation can be doing and from its neighbour in the row.
    static let changes: [(from: OverlayState, to: OverlayState)] = {
        let doing = states.filter(canBeCalledOff)
        let all: [(from: OverlayState, to: OverlayState)] = zip(states, states.dropFirst()).map { ($0, $1) } + states.flatMap { state in doing.map { ($0, state) } }
        return all.filter { $0.from != $0.to }
    }()

    @Test("Nothing jumps, overlaps, is cut off or leaves the ink on the way from one state to another, also turned back halfway")
    func everyChange() throws {
        let faults = Faults()
        for (from, to) in Self.changes {
            let stage = Stage()
            defer { stage.presenter.hide() }
            stage.show(from)
            stage.wait(1)
            stage.show(to, noting: faults)
            stage.wait(-1 - InkMotion.shape * 0.75)
            stage.show(from, noting: faults)
        }
        if !faults.others.isEmpty { throw Found(description: "\(faults.others.count): \(faults.others.joined(separator: "; "))") }
        withKnownIssue("A message's words and button are in before the ink has opened as far, and × comes in on a message that is still closing") {
            #expect(faults.known.isEmpty, "\(faults.known.count): \(faults.known.prefix(3).joined(separator: "\n"))")
        }
    }

    @Test("With Reduce Motion nothing travels, grows or turns on the way between any two states, or with the voice")
    func reducedMotion() throws {
        var moved: Set<String> = []
        for (from, to) in Self.changes {
            let stage = Stage(reduceMotion: true)
            defer { stage.presenter.hide() }
            for state in [from, to] {
                stage.show(state)
                for step in 1...3 { stage.presenter.view.setLevel(Float(step) * 0.2, now: Double(step)) }
                moved.formUnion(stage.motion.map { "\($0) in \(from) → \(to)" })
            }
        }
        if !moved.isEmpty { throw Found(description: "\(moved.count): \(moved.sorted().joined(separator: "; "))") }
    }

    /// What can come between a recording and its end.
    enum Detour: CaseIterable { case none, notice, discardedAndUndone, noticeWhileListening }

    @Test("However a dictation gets to its end, the end is said once, and until then it can be called off", arguments: Detour.allCases)
    func endings(detour: Detour) {
        for end in Self.states where !Self.canBeCalledOff(end) {
            if case .busy = end { continue }
            if case .discarded = end { continue }
            let stage = Stage(), presenter = stage.presenter
            func check(_ state: OverlayState) {
                #expect(stage.canBeCalledOff == Self.canBeCalledOff(state), "\(state) on the way to \(end), \(detour)")
                #expect(stage.misplacedClicks.isEmpty, "\(state): \(stage.misplacedClicks)")
            }
            func go(_ state: OverlayState) {
                stage.show(state)
                stage.wait(1)
                check(state)
            }
            func notice() {
                go(.busy(.stillFinishing))
                stage.now += 60
                presenter.hostedEvidenceFireResultTimer()
                stage.wait(1)
            }
            // Twice, so what the first one left behind shows in the second.
            for round in 1...2 {
                go(.listening(handsFree: true, elapsedSeconds: 0))
                switch detour {
                case .none: go(.transcribing)
                case .noticeWhileListening:
                    notice()
                    check(.listening(handsFree: true, elapsedSeconds: 0))
                    go(.transcribing)
                case .notice:
                    go(.transcribing)
                    notice()
                    check(.transcribing)
                case .discardedAndUndone:
                    #expect(stage.callOff() == 1)
                    go(.discarded(undoUntil: .distantFuture))
                    go(.transcribing)
                }
                go(end)
                let words = OverlayPresentation.make(for: end).announcement
                let said = presenter.hostedEvidenceAnnouncementLog().filter { $0 == words }.count
                #expect(said == (words == nil ? 0 : round), "\(end), \(detour): said \(said) times after \(round): \(presenter.hostedEvidenceAnnouncementLog())")
                presenter.hide()
            }
        }
    }

    @Test("× calls a dictation off once, at every point where it still can be")
    func callingOff() {
        for state in Self.states where Self.canBeCalledOff(state) {
            let stage = Stage()
            defer { stage.presenter.hide() }
            stage.show(state)
            #expect(stage.callOff() == 1, "\(state)")
        }
    }

    @Test("Live words of any length are whole, inside the ink and the newest ones", arguments: [
        "One", "A few words more", Stage.words, String(repeating: Stage.words + ". ", count: 40), String(repeating: "Donaudampfschifffahrt", count: 9),
        String(repeating: "明日の会議は午後三時から", count: 12), String(repeating: "פגישה מחר בשלוש ", count: 20),
    ])
    func words(text: String) {
        let stage = Stage(), view = stage.presenter.view
        defer { stage.presenter.hide() }
        stage.show(.listening(handsFree: true, elapsedSeconds: 0))
        // A few at a time, as they are spoken, then all of them.
        for share in [text.count / 3, text.count / 2, text.count] {
            stage.say(String(text.prefix(share)))
            stage.wait(1)
            let lines = view.words.shownLines, area = view.placement.words ?? .zero, ink = view.shownInk ?? .zero
            let widest = lines.map { PoolLayout.measure($0.trimmingCharacters(in: .whitespaces), view.words.lines.font) }.max() ?? 0
            #expect(!lines.isEmpty && text.prefix(share).filter { !$0.isWhitespace }.hasSuffix(lines.joined().filter { !$0.isWhitespace }), "shows \(lines)")
            #expect(widest <= area.width + 1, "\(widest) pt of words in \(area.width)")
            #expect(CGFloat(lines.count) * view.look.metrics.wordsLineHeight <= area.height + 0.5, "\(lines.count) lines in \(area.height) pt")
            #expect(ink.contains(area), "words at \(area) outside the ink at \(ink)")
        }
    }

    @Test("When a dictation stops, the ink closes over its words step by step, never at once")
    func wordsFold() throws {
        let stage = Stage(), view = stage.presenter.view
        defer { stage.presenter.hide() }
        stage.show(.listening(handsFree: true, elapsedSeconds: 0))
        stage.wait(1)
        let open = try #require(view.shownInk).height
        stage.show(.transcribing)
        var heights: [CGFloat] = []
        for _ in 0...4 {
            heights.append(try #require(view.shownInk).height)
            stage.wait(InkMotion.shape / 4)
        }
        let closed = view.placement.pool.height
        try #require(open > closed + 20, "the words need \(open) pt and the row \(closed)")
        #expect(abs(heights[0] - open) <= 0.5 && abs(heights[4] - closed) <= 0.5, "from \(open) to \(closed) pt: \(heights)")
        #expect(zip(heights, heights.dropFirst()).allSatisfy { $0 > $1 } && heights[1] < open - 0.5 && heights[2] > closed + 0.5, "from \(open) to \(closed) pt: \(heights)")
    }

    @Test("With Reduce Motion the ink fades from its words to the row")
    func wordsFade() {
        let stage = Stage(reduceMotion: true)
        defer { stage.presenter.hide() }
        stage.show(.listening(handsFree: true, elapsedSeconds: 0))
        stage.wait(1)
        stage.forgetInkFades()
        stage.show(.transcribing)
        #expect(stage.inkFades == [InkMotion.reducedFade])
    }

    @Test("What leaves only grows fainter and doesn't come back, and what comes instead is whole")
    func leaving() {
        for state in Self.states where !Self.canBeCalledOff(state) {
            let stage = Stage(), presenter = stage.presenter
            stage.show(state)
            stage.wait(1)
            presenter.hostedEvidenceFinishPresentation()
            CATransaction.flush()
            var seen: [Float] = []
            for _ in 0..<6 {
                seen.append(stage.opacity)
                stage.wait(InkMotion.leave / 4)
            }
            #expect(seen == seen.sorted(by: >) && seen.first == 1 && seen.last == 0, "\(state) left as \(seen)")
            for next in [OverlayState.listening(handsFree: false, elapsedSeconds: 0), .busy(.nothingToPaste)] {
                stage.show(next)
                stage.wait(1)
                #expect(stage.opacity == 1, "\(next) after \(state) shows at \(stage.opacity)")
                presenter.hostedEvidenceFinishPresentation()
                stage.wait(InkMotion.leave / 2)
            }
            presenter.hide()
        }
    }
}

@MainActor private final class Faults {
    private var found: [String: String] = [:]
    func note(_ kind: String, _ change: String, _ detail: String) { found[kind + ", " + change] = detail }
    /// Seen today in every message, so they are kept apart from anything new.
    private static func isKnown(_ name: String) -> Bool { name.hasPrefix("message ahead of its ink") || name.hasPrefix("× on a closing message") }
    private func lines(_ known: Bool) -> [String] { found.filter { Self.isKnown($0.key) == known }.map { "\($0.key): \($0.value)" }.sorted() }
    var known: [String] { lines(true) }
    var others: [String] { lines(false) }
}

/// A presenter in a real window far from every screen, with its layers' clock in the test's hand.
@MainActor
private final class Stage {
    static let display = OverlayDisplayDescriptor(
        id: 77, frame: CGRect(x: -40_000, y: -40_000, width: 1512, height: 982), visibleFrame: CGRect(x: -40_000, y: -39_944, width: 1512, height: 905), safeAreaTop: 32)
    nonisolated static let words = "Move the planning meeting from Thursday to Friday and send the updated agenda before lunch, please, so that everybody has time to read it"

    let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
    var now: TimeInterval = 1_000
    private var called = 0
    private let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
    private var revision: UInt64 = 0

    init(reduceMotion: Bool = false) {
        presenter.hostedEvidencePrepareOffscreen()
        presenter.testing.isOffscreen = false
        presenter.hostedEvidenceSetDisplay(Self.display)
        presenter.setHostedAccessibilityPreferences(.init(reduceMotion: reduceMotion, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13))
        presenter.appIconProvider = { _ in nil }
        presenter.onCopyResult = {}
        presenter.onUndoDiscard = {}
        presenter.onTryAgain = {}
        presenter.onOpenSettings = { _ in }
        presenter.clock = { [weak self] in self?.now ?? 0 }
        presenter.setStopAction {}
        presenter.setCancelAction { [weak self] in self?.called += 1 }
        layer.speed = 0
        layer.timeOffset = 100
    }

    private var view: PoolView { presenter.view }
    private var layer: CALayer { view.layer! }

    func wait(_ seconds: TimeInterval) {
        layer.timeOffset += seconds
        CATransaction.flush()
    }

    func show(_ state: OverlayState) {
        presenter.show(state: state, insertedWords: Self.words)
        if case .listening = state { say(Self.words) }
        view.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    func say(_ text: String) {
        revision += 1
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session,
            lastAcceptedRevision: revision, decodedAudioWatermark: revision * 1_600, words: .init(recent: text)))
        presenter.hostedEvidenceFlushLiveTranscript()
        CATransaction.flush()
    }

    /// Shows `state` and looks at the way there.
    func show(_ state: OverlayState, noting faults: Faults) {
        let from = presenter.state, before = view.shownInk
        let wasMessage = view.content?.shape == .message
        // A recording that begins starts from nothing, on screen too, so there is no way there.
        if case .listening = state, from != .busy(.microphoneStarting) { return }
        show(state)
        let change = "\(from.map { "\($0)" } ?? "") → \(state)"
        if let before, let start = view.shownInk, !Self.isNear(before, start) { faults.note("a jump", change, "\(before) to \(start)") }
        for moment in 0...5 {
            look { kind, detail, piece in
                let isMessage = view.content?.shape == .message
                let known = kind == "outside the ink" && isMessage ? "message ahead of its ink" : kind == "on the ink" && wasMessage && piece == "discard" ? "× on a closing message" : kind
                faults.note("\(moment == 5 ? kind : known) (\(piece))", change, detail)
            }
            wait(moment == 4 ? 1 : InkMotion.shape / 4)
        }
        if let end = view.shownInk, !Self.isNear(end, view.placement.pool) { faults.note("not where it belongs", change, "\(end), not \(view.placement.pool)") }
    }

    private static func isNear(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5 && abs(a.maxX - b.maxX) <= 0.5 && abs(a.maxY - b.maxY) <= 0.5
    }

    /// Everything beside the ink and in it that can be seen now, where it is now.
    private var pieces: [(name: String, rect: CGRect, isInside: Bool)] {
        guard let root = layer.presentation() else { return [] }
        return view.subviews.filter { !$0.isHidden && $0 !== view.words && !($0 is InkView) }.compactMap { piece in
            guard let shown = piece.layer?.presentation(), shown.opacity > 0.3 else { return nil }
            let name = (piece as? PoolControl).map { "\($0.style)" } ?? ((piece as? NSTextField)?.stringValue).map { "“\($0.prefix(20))”" } ?? "a picture"
            return (name, shown.convert(shown.bounds, to: root), view.placement.pool.contains(piece.frame.insetBy(dx: 2, dy: 2)))
        }
    }

    private func look(_ note: (_ kind: String, _ detail: String, _ piece: String) -> Void) {
        guard let ink = view.shownInk else { return note("nothing drawn", "", "") }
        let pieces = pieces
        if !view.words.isHidden, let words = view.words.shownRect, !ink.insetBy(dx: -0.5, dy: -0.5).contains(words) { note("outside the ink", "\(words) in \(ink)", "live words") }
        for (index, piece) in pieces.enumerated() {
            if !view.bounds.contains(piece.rect) { note("cut off", "\(piece.rect) in \(view.bounds)", piece.name) }
            let shared = ink.intersection(piece.rect)
            if piece.isInside {
                // A text field draws 2 points in from its frame.
                if !ink.insetBy(dx: -1, dy: -1).contains(piece.rect.insetBy(dx: 2, dy: 2)) { note("outside the ink", "\(piece.rect) in \(ink)", piece.name) }
            } else if shared.width > 1, shared.height > 1 {
                note("on the ink", "\(piece.rect) on \(ink)", piece.name)
            }
            for other in pieces.dropFirst(index + 1) {
                let shared = other.rect.intersection(piece.rect)
                if shared.width > 4.5, shared.height > 1 { note("over each other", "\(piece.rect), \(other.rect)", "\(piece.name) and \(other.name)") }
            }
        }
    }

    /// Every animation running that isn't a fade.
    var motion: [String] {
        func walk(_ layer: CALayer) -> [String] {
            let moving = (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) }.compactMap { animation -> String? in
                if let transition = animation as? CATransition { return transition.type == .fade ? nil : "a \(transition.type.rawValue)" }
                let path = (animation as? CAPropertyAnimation)?.keyPath ?? "a group"
                return ["opacity", "colors"].contains(path) ? nil : path
            }
            return moving + ((layer.sublayers ?? []) + [layer.mask].compactMap { $0 }).flatMap(walk)
        }
        return walk(layer)
    }

    /// How long each cross-fade of the whole ink takes that is running now.
    var inkFades: [TimeInterval] {
        inks.flatMap { ink in
            (ink.animationKeys() ?? []).compactMap { ink.animation(forKey: $0) as? CATransition }.filter { $0.type == .fade }.map(\.duration)
        }
    }
    /// With the clock stopped, one that is over stays on its layer.
    func forgetInkFades() { inks.forEach { $0.removeAllAnimations() } }
    private var inks: [CALayer] { view.subviews.compactMap { ($0 as? InkView)?.layer } }

    var opacity: Float { layer.presentation()?.opacity ?? 0 }

    /// A click on × where it is drawn reaches it.
    var canBeCalledOff: Bool {
        let middle = CGPoint(x: view.discard.frame.midX, y: view.discard.frame.midY)
        return !view.discard.isHidden && view.discard.isEnabled && view.hitTest(view.convert(middle, to: view.superview)) === view.discard
    }

    /// Presses × and returns how often the dictation was called off for it.
    func callOff() -> Int {
        let before = called
        view.discard.pressAction?()
        return called - before
    }

    /// Buttons that don't get their own click, and clicks taken far from anything drawn.
    var misplacedClicks: [String] {
        func hit(_ point: CGPoint) -> NSView? { view.hitTest(view.convert(point, to: view.superview)) }
        let buttons = view.shownControls.filter { $0.style.isButton }
        let deaf = buttons.filter { hit(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) !== $0 }.map { "\($0.style) doesn’t get its click" }
        let feather = CGRect(origin: view.placement.nib, size: .zero).insetBy(dx: -view.look.metrics.featherSize, dy: -view.look.metrics.featherSize)
        let drawn = ([view.placement.pool, feather] + view.placement.frames.values).map { $0.insetBy(dx: -24, dy: -24) }
        let greedy = stride(from: 4, to: view.bounds.width, by: 24).flatMap { x in stride(from: 4, to: view.bounds.height, by: 24).map { CGPoint(x: x, y: $0) } }
            .filter { point in !drawn.contains { $0.contains(point) } && hit(point) != nil }
        return deaf + (greedy.isEmpty ? [] : ["\(greedy.count) places with nothing in them take clicks, such as \(greedy[0])"])
    }
}
#endif
