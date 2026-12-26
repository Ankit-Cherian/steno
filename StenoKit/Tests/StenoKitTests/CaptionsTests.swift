#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

@Suite("Captions")
@MainActor
struct CaptionsTests {
    private let session = LiveTranscriptionSession(
        sessionID: SessionID(), controllerGeneration: UUID(), runtimeGeneration: 1,
        runtimeIdentity: LiveTranscriptionRuntimeIdentity(
            protocolVersion: 2, runtimeIdentifier: "test", modelIdentifier: "test", vadIdentifier: nil,
            currentASRContextCount: 1, peakASRContextCount: 1))

    private func words(_ count: Int) -> LiveTranscriptWords {
        LiveTranscriptWords(recent: (1...count).map { "word\($0)" }.joined(separator: " "))
    }

    @Test("They sit above the Dock on the dictation's display, inside it on every size")
    func placement() {
        for display in [OverlayTestDisplays.notched, OverlayTestDisplays.external, .fallback] {
            for scale in [1.0, 1.5] {
                let layout = CaptionsLayout(display: display, textScale: scale)
                #expect(display.visibleFrame.contains(layout.frame), "\(display.id) \(scale)")
                #expect(abs(layout.frame.midX - display.visibleFrame.midX) <= 1)
            }
        }
        let narrow = OverlayDisplayDescriptor(id: 8, frame: CGRect(x: 0, y: 0, width: 640, height: 480),
                                              visibleFrame: CGRect(x: 0, y: 60, width: 640, height: 396), safeAreaTop: 0)
        #expect(CaptionsLayout(display: narrow, textScale: 1).pointSize == 22)
        #expect(narrow.visibleFrame.contains(CaptionsLayout(display: narrow, textScale: 1).frame))
        #expect(CaptionsLayout(display: OverlayTestDisplays.external, textScale: 1).pointSize == 27)
    }

    @Test("Two lines at most, and a line never changes once the next one starts")
    func steadyLines() {
        let view = CaptionsView(frame: CGRect(x: 0, y: 0, width: 664, height: 100))
        view.configure(CaptionsLayout(display: OverlayTestDisplays.external, textScale: 1), edge: 0x0F2419, reduceMotion: false)
        var finished: [String] = []
        for count in 1...120 {
            view.show(words(count))
            #expect(view.shownLines.count <= 2)
            let done = (0..<max(0, view.lines.count - 1)).map { view.lines[$0] }
            #expect(Array(done.prefix(finished.count)) == finished)
            finished = done
        }
        #expect(finished.count > 5)
    }

    @Test("White on its dark edge reads in every color", arguments: StenoColor.allCases)
    func contrast(color: StenoColor) {
        #expect(QuillColor.white.contrastRatio(on: QuillColor(hex: color.palette.pillLow)) >= 7)
    }

    private func makePresenter(transcript: Bool, captions: Bool, display: OverlayDisplayDescriptor = OverlayTestDisplays.external,
                               points: CGFloat = 13) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.setHostedAccessibilityPreferences(.init(preferredBodyPointSize: points))
        presenter.hostedEvidenceSetDisplay(display)
        presenter.setLiveTranscriptEnabled(transcript)
        presenter.setCaptionsEnabled(captions)
        return presenter
    }

    private func say(_ text: String, _ revision: UInt64, on presenter: WaveformOverlayPresenter) {
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, stablePrefix: text, lastAcceptedRevision: revision, decodedAudioWatermark: revision * 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
    }

    private func numbered(_ count: Int) -> String { (1...count).map { "word\($0)" }.joined(separator: " ") }

    @Test("Each switch controls its own place", arguments: [false, true], [false, true])
    func fourCombinations(transcript: Bool, captions: Bool) {
        let presenter = makePresenter(transcript: transcript, captions: captions)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        #expect((presenter.hostedEvidenceLayout().words != nil) == transcript)
        #expect(presenter.hostedEvidenceCaptionLines().isEmpty, "nothing shows before the first words")
        say("Please call the venue", 1, on: presenter)
        #expect(presenter.hostedEvidenceVisibleTranscript() == (transcript ? "Please call the venue" : ""))
        #expect(presenter.hostedEvidenceCaptionLines() == (captions ? ["Please call the venue"] : []))
        #expect((presenter.hostedEvidenceLayout().words != nil) == transcript, "without its words the pool stays small")
        presenter.show(state: .transcribing)
        #expect(presenter.hostedEvidenceVisibleTranscript().isEmpty)
        #expect(presenter.hostedEvidenceCaptionLines() == (captions ? ["Please call the venue"] : []), "they stay while the words are worked out")
        presenter.show(state: .result(.inserted(appName: "Mail", method: .typed), showsWords: false))
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        presenter.hide()
    }

    @Test("Captions take no click and no keyboard")
    func passThrough() {
        let presenter = makePresenter(transcript: true, captions: true)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        #expect(presenter.captions.view.window?.ignoresMouseEvents == true)
        #expect(presenter.captions.view.window?.canBecomeKey == false)
        presenter.hide()
    }

    @Test("Turning captions on or off during a recording leaves the pool as it is and keeps the words", arguments: [false, true])
    func switchedWhileListening(transcript: Bool) {
        // Without words in the pool, the recording has live words only if it began with captions.
        let presenter = makePresenter(transcript: transcript, captions: !transcript)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(numbered(40), 1, on: presenter)
        let pool = presenter.hostedEvidenceLayout(), inPool = presenter.hostedEvidenceVisibleTranscript()
        #expect(inPool.isEmpty != transcript)
        func poolIsUntouched() -> Bool { presenter.hostedEvidenceLayout() == pool && presenter.hostedEvidenceVisibleTranscript() == inPool }

        presenter.setCaptionsEnabled(true)
        let lines = presenter.hostedEvidenceCaptionLines()
        #expect(lines.last?.hasSuffix("word40") == true && poolIsUntouched(), "the words already said show at once")
        presenter.setCaptionsEnabled(false)
        #expect(presenter.hostedEvidenceCaptionLines().isEmpty && poolIsUntouched())
        presenter.setCaptionsEnabled(true)
        #expect(presenter.hostedEvidenceCaptionLines() == lines && poolIsUntouched())

        say(numbered(41), 2, on: presenter)
        #expect(presenter.hostedEvidenceCaptionLines().last?.hasSuffix("word41") == true)
        #expect(presenter.hostedEvidenceVisibleTranscript().hasSuffix("word41") == transcript)
        presenter.hide()
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty() && presenter.feed.words.isEmpty)
    }

    @Test("The last minute and the finish at 30 minutes work with both on")
    func recordingLimit() {
        let presenter = makePresenter(transcript: true, captions: true)
        presenter.setStopAction {}
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 1_741))
        say(numbered(300), 1, on: presenter)
        let pool = presenter.hostedEvidenceLayout()
        presenter.showRecordingLimitWarning(limitSeconds: 1_800)
        #expect(presenter.hostedEvidenceContent()?.isCountdown == true && presenter.hostedEvidenceStopIsAvailable())
        #expect(presenter.hostedEvidenceLayout().pool == pool.pool)
        say(numbered(301), 2, on: presenter)
        #expect(presenter.hostedEvidenceVisibleTranscript().hasSuffix("word301"))
        #expect(presenter.hostedEvidenceCaptionLines().last?.hasSuffix("word301") == true)
        presenter.show(state: .transcribing)
        #expect(presenter.hostedEvidenceContent()?.shape == .gathered && presenter.hostedEvidenceVisibleTranscript().isEmpty)
        #expect(presenter.hostedEvidenceCaptionLines().last?.hasSuffix("word301") == true)
        presenter.show(state: .result(.inserted(appName: "Mail", method: .typed), showsWords: false))
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        presenter.hide()
    }

    @Test("With both on, captions follow the voice while the pool is read back, and a notice covers only the pool")
    func readingBack() {
        let presenter = makePresenter(transcript: true, captions: true)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say(numbered(300), 1, on: presenter)
        #expect(presenter.view.words.page.liveTop > 0, "a page was turned")
        presenter.view.words.scroll(byLines: -1_000)
        #expect(presenter.hostedEvidenceVisibleTranscript().hasPrefix("word1 "))
        say(numbered(301), 2, on: presenter)
        presenter.setCaptionsEnabled(false)
        presenter.setCaptionsEnabled(true)
        #expect(presenter.hostedEvidenceVisibleTranscript().hasPrefix("word1 "), "the reader keeps their place")
        #expect(presenter.hostedEvidenceCaptionLines().last?.hasSuffix("word301") == true)
        presenter.view.words.backToLive()
        #expect(presenter.hostedEvidenceVisibleTranscript().hasSuffix("word301"))

        let pool = presenter.hostedEvidenceLayout()
        var now: TimeInterval = 1_000
        presenter.clock = { now }
        presenter.show(state: .busy(.pasteWaitsForDictation))
        #expect(presenter.hostedEvidenceContent()?.shape == .message)
        say(numbered(302), 3, on: presenter)
        #expect(presenter.hostedEvidenceContent()?.shape == .message)
        #expect(presenter.hostedEvidenceCaptionLines().last?.hasSuffix("word302") == true)
        now += 60
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceContent()?.shape == .voice && presenter.hostedEvidenceLayout().words == pool.words)
        #expect(presenter.hostedEvidenceVisibleTranscript().hasSuffix("word302"))
        presenter.hide()
    }

    @Test("A discarded dictation leaves no words in either place, and Undo brings none back")
    func undo() {
        let presenter = makePresenter(transcript: true, captions: true)
        presenter.onUndoDiscard = {}
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say("Please call the venue", 1, on: presenter)
        presenter.show(state: .discarded(undoUntil: .distantFuture))
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        presenter.show(state: .transcribing)
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        presenter.hide()
    }

    /// The pool at its fullest, with the button for reading back, against the captions' window.
    @Test("Captions never touch a full pool, on a small display and in large text", arguments: [13.0, 17, 20, 26])
    func clearOfThePool(points: Double) throws {
        let small = OverlayDisplayDescriptor(id: 9, frame: CGRect(x: 0, y: 0, width: 1024, height: 640),
                                             visibleFrame: CGRect(x: 0, y: 70, width: 1024, height: 545), safeAreaTop: 0)
        for display in [small, OverlayTestDisplays.notched, OverlayTestDisplays.external] {
            let presenter = makePresenter(transcript: true, captions: true, display: display, points: points)
            presenter.setStopAction {}
            presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
            say(numbered(300), 1, on: presenter)
            let panel = try #require(presenter.hostedEvidenceWindowFrame()), layout = presenter.hostedEvidenceLayout()
            let bottom = panel.maxY - [layout.pool, layout.backToLive ?? .zero].map(\.maxY).max()!
            let captions = try #require(presenter.hostedEvidenceCaptionsFrame())
            #expect(bottom - captions.maxY >= 40, "display \(display.id): \(bottom - captions.maxY) pt between them")
            presenter.hide()
        }
    }

    @Test("Contrast is measured as the accessibility guidelines define it")
    func contrastMath() {
        #expect(QuillColor(hex: 0x000000).contrastRatio(on: .white) == 21)
        #expect(abs(QuillColor(hex: 0x767676).contrastRatio(on: .white) - 4.54) < 0.01)
    }

    @Test("A recording that began without live words shows no captions until the next one")
    func switchedOnWithoutWords() {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.setLiveTranscriptEnabled(false)
        presenter.setCaptionsEnabled(false)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let before = presenter.hostedEvidenceLayout()
        presenter.setCaptionsEnabled(true)
        #expect(presenter.hostedEvidenceLayout() == before && presenter.hostedEvidenceCaptionLines().isEmpty)
        presenter.hide()
    }

    @Test("When the live words stop, each place that shows them says the recording goes on", arguments: [false, true], [false, true])
    func wordsStop(transcript: Bool, captions: Bool) {
        guard transcript || captions else { return }
        let stopped = "Live preview stopped. Still recording."
        let presenter = makePresenter(transcript: transcript, captions: captions)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        say("Please call the venue", 1, on: presenter)
        presenter.showLiveTranscriptUnavailable()
        #expect((presenter.hostedEvidenceContent()?.title == stopped) == transcript)
        #expect(presenter.hostedEvidenceVisibleTranscript().isEmpty)
        #expect(presenter.hostedEvidenceCaptionLines() == (captions ? [stopped] : []))
        // Turned on or off after that, captions say the same and the pool doesn't change.
        for isOn in [!captions, captions] {
            presenter.setCaptionsEnabled(isOn)
            #expect(presenter.hostedEvidenceCaptionLines() == (isOn ? [stopped] : []))
            #expect((presenter.hostedEvidenceContent()?.title == stopped) == transcript)
        }
        presenter.hide()
    }

    @Test("In a password field, each place that shows words says they stay hidden, and shows none", arguments: [false, true], [false, true])
    func passwordField(transcript: Bool, captions: Bool) {
        guard transcript || captions else { return }
        let hidden = "Password field. Words stay hidden."
        let presenter = makePresenter(transcript: transcript, captions: captions)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        presenter.showLiveTranscriptUnavailable(.passwordField)
        say("Please call the venue", 1, on: presenter)
        #expect((presenter.hostedEvidenceContent()?.title == hidden) == transcript)
        #expect(presenter.hostedEvidenceVisibleTranscript().isEmpty)
        #expect(presenter.hostedEvidenceCaptionLines() == (captions ? [hidden] : []))
        // The next recording shows its words again.
        presenter.show(state: .transcribing)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        #expect(presenter.hostedEvidenceContent()?.title != hidden)
        #expect(!presenter.hostedEvidenceCaptionLines().contains(hidden))
        presenter.hide()
    }
}
#endif
