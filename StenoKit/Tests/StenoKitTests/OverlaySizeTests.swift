#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

/// Making the overlay smaller. Pulls are given to the presenter as its view reports them; no window
/// is on screen and the pointer never moves.
@Suite("The overlay's size", .serialized)
@MainActor
struct OverlaySizeTests {
    nonisolated private static let displays = [OverlayTestDisplays.notched, OverlayTestDisplays.external, OverlayTestDisplays.small, OverlayTestDisplays.sideDock]
    nonisolated private static let corners: [OverlayPlace?] = [nil] + [(0.0, false), (1, false), (0, true), (1, true), (0.5, true)].map { OverlayPlace(across: $0.0, inward: 0, isLow: $0.1) }

    private final class Saved { var all: [OverlayArrangement] = [] }
    private final class Counter { var count = 0 }

    private func make(
        _ display: OverlayDisplayDescriptor = OverlayTestDisplays.external, points: CGFloat = 13, size: OverlaySize = OverlaySize(),
        place: OverlayPlace? = nil, words: Bool = true, captions: Bool = false, saved: Saved? = nil
    ) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.setHostedAccessibilityPreferences(.init(preferredBodyPointSize: points))
        presenter.hostedEvidenceSetDisplay(display)
        presenter.setLiveTranscriptEnabled(words)
        presenter.setCaptionsEnabled(captions)
        presenter.setStopAction {}
        presenter.arrangement = OverlayArrangement(places: place.map { [display.key: $0] } ?? [:], size: size)
        if let saved { presenter.onArrangementChanged = { saved.all.append($0) } }
        return presenter
    }

    private func listen(_ presenter: WaveformOverlayPresenter) {
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
    }

    private let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)

    /// `count` numbered words, in settled runs as the preview sends them.
    private func words(_ count: Int) -> LiveTranscriptWords {
        let all = (1...count).map { "word\($0) " }
        return LiveTranscriptWords(settled: stride(from: 0, to: count - count % 40, by: 40).map { all[$0..<$0 + 40].joined() },
                                   recent: all[(count - count % 40)...].joined())
    }

    private func say(_ count: Int, _ revision: UInt64 = 1, on presenter: WaveformOverlayPresenter) {
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, lastAcceptedRevision: revision, decodedAudioWatermark: revision * 1_600, words: words(count)))
        presenter.hostedEvidenceFlushLiveTranscript()
    }

    private func onScreen(_ rect: CGRect?, _ presenter: WaveformOverlayPresenter) -> CGRect {
        let panel = presenter.hostedEvidenceWindowFrame() ?? .zero, rect = rect ?? .null
        return CGRect(x: panel.minX + rect.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    private func pool(_ presenter: WaveformOverlayPresenter) -> CGRect { onScreen(presenter.hostedEvidenceLayout().pool, presenter) }
    private func part(_ part: PoolLayout.Part, _ presenter: WaveformOverlayPresenter) -> CGRect {
        onScreen(presenter.hostedEvidenceLayout().frames[part], presenter)
    }

    private func take(_ edge: OverlayPull.Edge, _ presenter: WaveformOverlayPresenter) -> CGPoint {
        let pool = pool(presenter), at = CGPoint(x: edge == .left ? pool.minX + 4 : pool.maxX - 4, y: pool.midY)
        presenter.pressed(at: at, edge: edge)
        return at
    }

    private func move(_ presenter: WaveformOverlayPresenter, from: CGPoint, inward: CGFloat, _ edge: OverlayPull.Edge) {
        presenter.mover.dragged(to: CGPoint(x: from.x + (edge == .left ? inward : -inward), y: from.y + 9))
    }

    private func newestWord(_ presenter: WaveformOverlayPresenter) -> String? {
        presenter.view.words.shownLines.last?.split(separator: " ").last.map(String.init)
    }

    /// Every piece, the fold button among them, is on its display and inside the window.
    private func expectOnScreen(_ presenter: WaveformOverlayPresenter, _ display: OverlayDisplayDescriptor, _ note: String) {
        let layout = presenter.hostedEvidenceLayout()
        var all = layout.frames.values.reduce(layout.pool) { $0.union($1) }
        for other in [layout.fold, layout.backToLive] { if let other { all = all.union(other) } }
        if presenter.hostedEvidenceContent()?.showsFeather == true {
            let size = presenter.view.look.metrics.featherSize
            all = all.union(CGRect(x: layout.nib.x, y: layout.nib.y - size * 0.92, width: size * 0.8, height: size * 0.92))
        }
        let clear = CGRect(x: display.visibleFrame.minX, y: display.visibleFrame.minY, width: display.visibleFrame.width, height: display.clearTop - display.visibleFrame.minY)
        #expect(clear.contains(onScreen(all, presenter)), "\(note): \(onScreen(all, presenter)) in \(clear)")
        #expect(CGRect(origin: .zero, size: layout.panelSize).contains(all), "\(note): cut off by the window")
    }

    // MARK: Pulling

    @Test("The edge follows the pointer, the other stays still, and nothing is larger than the usual size", arguments: [OverlayPull.Edge.left, .right], [nil, OverlayPlace(across: 0.5, inward: 0, isLow: true)])
    func pulling(edge: OverlayPull.Edge, place: OverlayPlace?) {
        let saved = Saved(), presenter = make(place: place, saved: saved)
        listen(presenter)
        say(400, on: presenter)
        let start = pool(presenter), stop = part(.stop, presenter), cross = part(.discard, presenter), at = take(edge, presenter)
        move(presenter, from: at, inward: 3, edge)
        #expect(pool(presenter) == start, "three points is a click")
        var lines: [Int] = []
        for inward in stride(from: CGFloat(5), through: 224, by: 1) {
            move(presenter, from: at, inward: inward, edge)
            let now = pool(presenter)
            #expect(now.width == start.width - inward)
            #expect(edge == .left ? now.maxX == start.maxX : now.minX == start.minX)
            #expect(place?.isLow == true ? now.minY == start.minY : now.maxY == start.maxY)
            if edge == .left { #expect(part(.stop, presenter) == stop && part(.discard, presenter) == cross) }
            #expect(newestWord(presenter) == "word400")
            let taken = presenter.view.words.visibleLines
            #expect(now.height == PoolLayout.wordsHeight(lines: taken, metrics: presenter.view.look.metrics))
            if lines.last != taken { lines.append(taken) }
        }
        #expect(lines == [6, 5, 4, 3])
        // Outward again, and past where it began.
        move(presenter, from: at, inward: -300, edge)
        #expect(pool(presenter) == start)
        #expect(saved.all.isEmpty, "nothing is kept until it is let go")
        move(presenter, from: at, inward: 100, edge)
        let there = pool(presenter)
        presenter.released(clicks: 1)
        #expect(pool(presenter) == there && saved.all.count == 1)
        presenter.restyle()
        #expect(pool(presenter) == there, "drawn again, it is still there")
        presenter.hide()
    }

    @Test("Text keeps its size and is never cut off; a long word or link breaks inside the pill", arguments: [13.0, 20, 26])
    func textIsWhole(points: Double) {
        let presenter = make(points: points)
        listen(presenter)
        let text = "See https://example.com/projects/2026/planning/quarterly-review/notes?version=12&view=full and Donaudampfschifffahrtsgesellschaftskapitän 明日の会議は午後三時からです please."
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(session: session, lastAcceptedRevision: 1, decodedAudioWatermark: 1_600, words: .init(recent: text)))
        presenter.hostedEvidenceFlushLiveTranscript()
        let font = presenter.view.words.lines.font, at = take(.left, presenter)
        for inward in stride(from: CGFloat(5), through: 420, by: 12) where !presenter.mover.size.isMini {
            move(presenter, from: at, inward: inward, .left)
            let lines = presenter.view.words.lines, width = lines.width
            guard !presenter.mover.size.isMini else { break }
            #expect(lines.font == font)
            for index in 0..<lines.count { #expect(PoolLayout.measure(lines[index], font) <= width + 1, "\(lines[index]) at \(width)") }
            #expect((0..<lines.count).map { lines[$0] }.joined().filter { $0 != " " } == text.filter { $0 != " " })
        }
        presenter.hide()
    }

    @Test("The narrowest fits about 26 letters at every text size", arguments: [13.0, 16, 20, 26])
    func narrowest(points: Double) {
        let m = OverlayMetrics(preferredBodyPointSize: points)
        let text = String(repeating: "Please ask the print shop whether the signs will be ready on Tuesday. ", count: 20)
        let lines = LiveWordsLayout.lines(of: text, width: m.narrowestWordsWidth, font: m.wordsFont)
        #expect((24...28).contains(text.count / lines))
        #expect(m.miniWidth < m.poolWidth(OverlaySize(width: 0)))
    }

    @Test("Reading back, the same words stay in view at every width, and no line is wrong afterwards")
    func readingBack() {
        let presenter = make()
        listen(presenter)
        say(5_000, on: presenter)
        presenter.view.words.scroll(byLines: -200)
        let held = presenter.view.words.shownLines[0].split(separator: " ")[0], at = take(.left, presenter)
        for inward in [20.0, 90, 150, 224, 140, 60, 5, 200] {
            move(presenter, from: at, inward: inward, .left)
            #expect(presenter.view.words.page.isReadingBack)
            #expect(presenter.view.words.shownLines[0].split(separator: " ").contains(held), "at \(inward)")
        }
        presenter.released(clicks: 1)
        let lines = presenter.view.words.lines
        var fresh = LiveWordsLayout(width: lines.width, font: lines.font)
        fresh.update(words(5_000))
        #expect(lines.count == fresh.count && (0..<lines.count).allSatisfy { lines[$0] == fresh[$0] })
        say(5_010, 2, on: presenter)
        #expect(presenter.view.words.page.isReadingBack)
        presenter.view.words.backToLive()
        #expect(newestWord(presenter) == "word5010")
        presenter.hide()
    }

    @Test("Every piece stays on screen at every size and place", arguments: displays, [13.0, 26])
    func staysOnScreen(display: OverlayDisplayDescriptor, points: Double) async {
        for place in Self.corners {
            for edge in [OverlayPull.Edge.left, .right] {
                await Task.yield()  // Other tests wait for the main thread.
                let presenter = make(display, points: points, place: place)
                listen(presenter)
                say(300, on: presenter)
                let at = take(edge, presenter), far = pool(presenter).width
                for inward in Array(stride(from: CGFloat(0), through: far, by: 83)) + [120, -200] {
                    move(presenter, from: at, inward: inward, edge)
                    expectOnScreen(presenter, display, "\(String(describing: place)), \(edge) at \(inward)")
                }
                presenter.released(clicks: 1)
                for _ in 0..<2 {
                    presenter.move(.fold)
                    expectOnScreen(presenter, display, "\(String(describing: place)), \(edge), \(presenter.mover.size)")
                }
                presenter.hide()
            }
        }
    }

    // MARK: Mini

    @Test("Pulled past the narrowest it folds, pulled out it opens, without fluttering between them")
    func folds() {
        let presenter = make(), m = OverlayMetrics()
        listen(presenter)
        say(400, on: presenter)
        let full = pool(presenter).width, at = take(.right, presenter)
        let middle = full - (m.miniWidth + m.poolWidth(OverlaySize(width: 0))) / 2
        move(presenter, from: at, inward: middle + 7, .right)
        #expect(!presenter.mover.size.isMini && pool(presenter).width == m.poolWidth(OverlaySize(width: 0)))
        move(presenter, from: at, inward: middle + 9, .right)
        #expect(presenter.mover.size.isMini && pool(presenter).size == CGSize(width: m.miniWidth, height: m.poolHeight))
        for inward in [middle + 1, middle - 7, middle + 3] {
            move(presenter, from: at, inward: inward, .right)
            #expect(presenter.mover.size.isMini)
        }
        move(presenter, from: at, inward: middle - 9, .right)
        #expect(!presenter.mover.size.isMini && newestWord(presenter) == "word400")
        move(presenter, from: at, inward: full, .right)
        presenter.released(clicks: 1)
        #expect(presenter.arrangement.size == OverlaySize(width: 1, isMini: true), "it opens to the size it had")
        // From mini, an edge pulled out brings the words back.
        let edge = take(.left, presenter)
        move(presenter, from: edge, inward: -200, .left)
        #expect(pool(presenter).width == m.miniWidth + 200 && newestWord(presenter) == "word400")
        presenter.released(clicks: 1)
        presenter.hide()
    }

    @Test("The button folds and opens without moving Stop, × or itself, and covers no word", arguments: [nil, OverlayPlace(across: 1, inward: 0, isLow: false), OverlayPlace(across: 0.4, inward: 0.1, isLow: true)])
    func button(place: OverlayPlace?) throws {
        let presenter = make(size: OverlaySize(width: 0.5), place: place)
        listen(presenter)
        say(400, on: presenter)
        let start = pool(presenter), stop = part(.stop, presenter), cross = part(.discard, presenter), time = part(.time, presenter)
        let fold: CGRect = try #require(presenter.hostedEvidenceLayout().fold)
        let button = onScreen(fold, presenter)
        for piece in [start, stop, cross, time] { #expect(!button.intersects(piece)) }
        presenter.view.fold.pressAction?()
        #expect(presenter.mover.size == OverlaySize(width: 0.5, isMini: true))
        #expect(part(.stop, presenter) == stop && part(.discard, presenter) == cross && part(.time, presenter) == time)
        #expect(presenter.view.words.isHidden && pool(presenter).maxX == start.maxX)
        if place?.isLow != true { #expect(onScreen(presenter.hostedEvidenceLayout().fold, presenter) == button) }
        say(500, 2, on: presenter)
        #expect(pool(presenter).width == OverlayMetrics().miniWidth, "new words don't open it")
        presenter.view.fold.pressAction?()
        #expect(pool(presenter) == start && part(.stop, presenter) == stop)
        #expect(newestWord(presenter) == "word500", "nothing said meanwhile is missing")
        presenter.hide()
    }

    @Test("Folded, the captions go on and every word is kept")
    func miniKeepsWords() {
        let presenter = make(size: OverlaySize(isMini: true), captions: true)
        listen(presenter)
        for count in 1...30 { say(count * 10, UInt64(count), on: presenter) }
        #expect(presenter.hostedEvidenceCaptionLines().last?.contains("word300") == true)
        #expect(presenter.hostedEvidenceVisibleTranscript().isEmpty && presenter.view.words.layerCount == 0)
        presenter.move(.fold)
        #expect(presenter.view.words.words.text.contains("word1 ") && newestWord(presenter) == "word300")
        presenter.hide()
    }

    @Test("Folded, a preview that stops says nothing until it is opened, and then says so in full", arguments: [13.0, 26], [1.0, 0.0])
    func stoppedWhileFolded(points: Double, width: Double) {
        let presenter = make(points: points, size: OverlaySize(width: width, isMini: true))
        listen(presenter)
        say(300, on: presenter)
        presenter.showLiveTranscriptUnavailable()
        let stopped = "Live preview stopped. Still recording."
        #expect(!presenter.hostedEvidenceUserFacingStrings().contains(stopped))
        presenter.move(.fold)
        #expect(presenter.hostedEvidenceUserFacingStrings().contains(stopped))
        let layout = presenter.hostedEvidenceLayout()
        #expect(layout.frames[.title].map { layout.pool.contains($0) } == true)
        expectOnScreen(presenter, OverlayTestDisplays.external, "stopped, opened at \(width)")
        presenter.hide()
    }

    @Test("At the narrowest and folded, the last minute's countdown is whole and clear of Stop and ×",
          arguments: [OverlayTestDisplays.external, OverlayTestDisplays.small], [13.0, 20, 26])
    func lastMinute(display: OverlayDisplayDescriptor, points: Double) async throws {
        for place in Self.corners {
            for size in [OverlaySize(width: 0), OverlaySize(width: 0, isMini: true)] {
                await Task.yield()
                let presenter = make(display, points: points, size: size, place: place)
                listen(presenter)
                say(300, on: presenter)
                presenter.showRecordingLimitWarning(limitSeconds: 60)
                let note = "\(String(describing: place)), \(size)", layout = presenter.hostedEvidenceLayout()
                let time = try #require(layout.frames[.time]), text = try #require(presenter.hostedEvidenceContent()?.time)
                #expect(text.hasSuffix(" left"))
                #expect(time.width >= PoolLayout.measure(text, presenter.view.look.metrics.labelFont) - 0.5, "\(note): \(text) in \(time)")
                for part in [PoolLayout.Part.stop, .discard] { #expect(layout.frames[part]?.intersects(time) == false, "\(note): \(part)") }
                expectOnScreen(presenter, display, note)
                presenter.hide()
            }
        }
    }

    // MARK: Messages

    nonisolated private static let messages: [OverlayState] = [
        .result(.transcriptionFailed(recordingKept: true), showsWords: true), .result(.failed(savedInHistory: true), showsWords: true),
        .result(.failed(savedInHistory: false), showsWords: true), .result(.notPasted, showsWords: true), .result(.unconfirmed, showsWords: true),
        .result(.microphoneAccessOff, showsWords: true), .result(.microphoneDisconnected(insertedPartial: true), showsWords: true),
        .result(.shortcutsUnavailable, showsWords: true), .result(.speechModelMissing, showsWords: true),
        .result(.copied(.secureField), showsWords: true), .result(.copied(.appChanged), showsWords: true), .noSpeechDetected,
        .discarded(undoUntil: .distantFuture), .busy(.stillFinishing), .busy(.modelLoading), .busy(.microphoneStarting),
        .failure(message: "The audio device “Shure MV7+ Podcast Microphone (USB Audio Device)” stopped responding."),
    ]

    @Test("A problem, its reason and its button can be read in full at every size", arguments: [13.0, 20, 26], [OverlayTestDisplays.external, OverlayTestDisplays.small])
    func messages(points: Double, display: OverlayDisplayDescriptor) async {
        for state in Self.messages {
            await Task.yield()  // Other tests wait for the main thread.
            var layouts: [CGSize] = []
            for size in [OverlaySize(), OverlaySize(isMini: true)] {
                let presenter = make(display, points: points, size: size)
                presenter.onCopyResult = {}
                presenter.onTryAgain = {}
                presenter.onUndoDiscard = {}
                presenter.onOpenSettings = { _ in }
                listen(presenter)
                presenter.show(state: state)
                let layout = presenter.hostedEvidenceLayout(), m = presenter.view.look.metrics, content = presenter.hostedEvidenceContent()
                layouts.append(layout.pool.size)
                for (part, text, font) in [(PoolLayout.Part.title, content?.title, m.messageFont), (.secondary, content?.appName ?? content?.secondary, m.detailFont)] {
                    guard let text, let frame = layout.frames[part] else { continue }
                    let line = ceil(font.ascender - font.descender)
                    #expect(LiveWordsLayout.lines(of: text, width: frame.width, font: font) <= Int((frame.height / line).rounded()), "\(state): “\(text)” in \(frame)")
                }
                expectOnScreen(presenter, display, "\(state)")
                #expect(presenter.arrangement.size == size)
                presenter.hide()
            }
            #expect(Set(layouts.map(\.width)).count == 1, "\(state)")
        }
    }

    // MARK: Kept

    @Test("The size stays for later dictations; a pill nobody moved is centred at its size from the next one")
    func remembered() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        let at = take(.left, presenter)
        move(presenter, from: at, inward: 160, .left)
        presenter.released(clicks: 1)
        #expect(saved.all.count == 1 && saved.all[0].places.isEmpty && saved.all[0].size == presenter.arrangement.size)
        let width = pool(presenter).width
        // How it ends stays where it was left.
        presenter.show(state: .transcribing)
        #expect(abs(pool(presenter).midX - (at.x + 156 + width / 2)) < 100)
        presenter.hide()
        listen(presenter)
        #expect(pool(presenter).width == width)
        #expect(abs((pool(presenter).minX + part(.discard, presenter).maxX) / 2 - OverlayTestDisplays.external.frame.midX) <= 1)
        // A double-click puts the place back, not the size.
        presenter.pressed(at: CGPoint(x: pool(presenter).midX, y: pool(presenter).midY))
        presenter.released(clicks: 2)
        #expect(pool(presenter).width == width)
        // Settings puts both back, at once.
        presenter.arrangement = OverlayArrangement()
        #expect(pool(presenter).width == OverlayMetrics().poolWidth(OverlaySize()))
        presenter.hide()
    }

    @Test("A pill that was moved keeps its place through a change of size")
    func movedAndResized() {
        let saved = Saved(), presenter = make(place: OverlayPlace(across: 0.8, inward: 0.3, isLow: false), saved: saved)
        listen(presenter)
        let at = take(.right, presenter)
        move(presenter, from: at, inward: 120, .right)
        let there = pool(presenter)
        presenter.released(clicks: 1)
        #expect(saved.all.count == 1)
        presenter.hide()
        listen(presenter)
        #expect(pool(presenter) == there)
        presenter.hide()
    }

    @Test("A recording that ends in the middle of a pull keeps the size it had reached")
    func endsUnderAPull() {
        let saved = Saved(), presenter = make(saved: saved)
        listen(presenter)
        let at = take(.left, presenter)
        move(presenter, from: at, inward: 100, .left)
        presenter.show(state: .transcribing)
        let size = presenter.arrangement.size
        #expect(saved.all.map(\.size) == [size] && size.width < 1)
        move(presenter, from: at, inward: 200, .left)
        presenter.released(clicks: 1)
        #expect(presenter.arrangement.size == size && saved.all.count == 1)
        presenter.hide()
    }

    @Test("VoiceOver can do all of it, and is offered only what there is to do")
    func voiceOver() {
        func names(_ presenter: WaveformOverlayPresenter) -> [String] { presenter.view.accessibilityCustomActions()?.map(\.name).filter { !$0.hasSuffix("position") && !$0.hasPrefix("Move") } ?? [] }
        let presenter = make()
        listen(presenter)
        say(400, on: presenter)
        #expect(names(presenter) == ["Make smaller", "Minimize"])
        var lines: [Int] = []
        for _ in 0..<4 {
            lines.append(presenter.view.words.visibleLines)
            presenter.move(.smaller)
        }
        #expect(lines == [6, 5, 4, 3] && presenter.mover.size.isMini)
        #expect(names(presenter) == ["Make larger", "Show words"])
        presenter.move(.larger)
        #expect(names(presenter) == ["Make smaller", "Make larger", "Minimize"])
        for _ in 0..<5 { presenter.move(.larger) }
        #expect(presenter.arrangement.size == OverlaySize())
        presenter.hide()

        let without = make(words: false)
        listen(without)
        #expect(names(without).isEmpty && without.hostedEvidenceLayout().fold == nil, "nothing to resize without words")
        without.hide()
    }

    @Test("A size that can't be read is not taken")
    func decoding() throws {
        func read(_ json: String) throws -> OverlaySize { try JSONDecoder().decode(OverlaySize.self, from: Data(json.utf8)) }
        #expect(try read(#"{"width":0.25,"isMini":true}"#) == OverlaySize(width: 0.25, isMini: true))
        for bad in [#"{"width":1.5,"isMini":false}"#, #"{"width":-1,"isMini":false}"#, #"{"isMini":true}"#, "3"] {
            #expect(throws: (any Error).self) { try read(bad) }
        }
    }
}
#endif
