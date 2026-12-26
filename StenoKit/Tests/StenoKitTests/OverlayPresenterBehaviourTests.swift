#if os(macOS)
import AppKit
import Testing
@testable import StenoKit

@MainActor
private final class ManualClock {
    var now: TimeInterval = 1_000
}

@MainActor
private func makePresenter(clock: ManualClock? = nil) -> WaveformOverlayPresenter {
    let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
    presenter.hostedEvidencePrepareOffscreen()
    presenter.setHostedAccessibilityPreferences(.init(
        reduceMotion: false, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13
    ))
    if let clock { presenter.clock = { clock.now } }
    return presenter
}

@Suite("Overlay presenter behaviour", .serialized)
@MainActor
struct OverlayPresenterBehaviourTests {
    @Test("Changing state inside a mode never resizes or moves the panel")
    func panelIsStableAcrossStates() {
        let presenter = makePresenter()
        presenter.setLiveTranscriptEnabled(false)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let panel = presenter.hostedEvidencePanelSize()
        for state in [OverlayState.transcribing, .result(.notPasted, showsWords: true), .noSpeechDetected] {
            presenter.show(state: state)
            #expect(presenter.hostedEvidencePanelSize() == panel)
        }
        presenter.hide()
    }

    @Test("A timed result fades when its time is up, held while the pointer rests on it")
    func hoverHoldsTheResult() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        presenter.show(state: .result(.copied(.secureField), showsWords: true))
        #expect(presenter.hostedEvidenceIsVisible())

        clock.now += 1
        presenter.hostedEvidencePointer(inside: true)
        clock.now += 30
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceIsVisible(), "held while hovered")

        presenter.hostedEvidencePointer(inside: false)
        clock.now += 2.9
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceIsVisible(), "3 s were left when the pointer arrived")
        clock.now += 0.2
        presenter.hostedEvidenceFireResultTimer()
        #expect(!presenter.hostedEvidenceIsVisible())
    }

    @Test("The brief check leaves after 0.6 s")
    func briefCheck() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        presenter.show(state: .inserted)
        clock.now += 0.59
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceIsVisible())
        clock.now += 0.02
        presenter.hostedEvidenceFireResultTimer()
        #expect(!presenter.hostedEvidenceIsVisible())
    }

    @Test("Finishing the dictation leaves a timed result to its own clock, and hides anything else")
    func finishResultPresentation() {
        let presenter = makePresenter(clock: ManualClock())
        presenter.show(state: .result(.failed(savedInHistory: true), showsWords: true))
        presenter.finishResultPresentation()
        #expect(presenter.hostedEvidenceIsVisible())
        presenter.show(state: .transcribing)
        presenter.finishResultPresentation()
        #expect(!presenter.hostedEvidenceIsVisible())
    }

    @Test("A busy notice gives way to the state it covered")
    func busyRestoresTranscribing() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        presenter.show(state: .transcribing)
        presenter.show(state: .busy(.stillFinishing))
        #expect(presenter.hostedEvidenceUserFacingStrings().first == "Still finishing the last one")
        clock.now += 1.6
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceUserFacingStrings().first == "Transcribing")
        #expect(presenter.hostedEvidenceCancelIsAvailable())
        #expect(presenter.hostedEvidenceIsVisible())
    }

    @Test("Cancel still cancels once a notice has given way to Transcribing")
    func cancelWorksAfterBusyNotice() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
            var cancels = 0
        presenter.setCancelAction { cancels += 1 }
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        presenter.show(state: .transcribing)
        presenter.show(state: .busy(.stillFinishing))
        clock.now += 1.6
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceUserFacingStrings().first == "Transcribing")
        #expect(presenter.hostedEvidenceCancelIsAvailable())
        presenter.hostedEvidencePressCancel()
        #expect(cancels == 1)
    }

    @Test("A busy notice over nothing hides again")
    func busyOverNothingHides() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        presenter.show(state: .busy(.modelLoading))
        clock.now += 1.7
        presenter.hostedEvidenceFireResultTimer()
        #expect(!presenter.hostedEvidenceIsVisible())
    }

    @Test("Starting the microphone stays until recording starts, comes back after a notice, and × cancels it")
    func startingMicrophone() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        var cancels = 0
        presenter.setCancelAction { cancels += 1 }
        presenter.show(state: .busy(.microphoneStarting))
        clock.now += 60
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceIsVisible())
        presenter.show(state: .busy(.pasteWaitsForDictation))
        clock.now += 1.7
        presenter.hostedEvidenceFireResultTimer()
        #expect(presenter.hostedEvidenceUserFacingStrings().first == "Starting microphone\u{2026}")
        // Nothing about it looks like listening.
        presenter.updateInputLevel(1)
        let content = presenter.hostedEvidenceContent()
        #expect(content?.shape == .message && content?.showsFeather == false && content?.time == nil && content?.showsStop == false)
        #expect(!presenter.hostedEvidenceIsAnimating())
        #expect(presenter.hostedEvidenceLayout().frames[.discard]?.midY == presenter.hostedEvidenceLayout().pool.midY)
        presenter.hostedEvidencePressCancel()
        #expect(cancels == 1)
        presenter.hide()

        presenter.show(state: .busy(.microphoneStarting))
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        #expect(presenter.hostedEvidenceContent()?.shape == .voice)
        #expect(presenter.hostedEvidenceCancelIsAvailable())
        presenter.hide()
    }

    @Test("The microphone turning on changes the same overlay in place: it never leaves the screen or its display")
    func startingBecomesListening() {
        let presenter = makePresenter(clock: ManualClock())
        presenter.pinNextSessionToDisplay(containing: CGPoint(x: 100, y: 100))
        presenter.show(state: .busy(.microphoneStarting))
        var left = 0
        presenter.setHostedTraceHandler { if $0 == "orderOut" { left += 1 } }
        // The app in front is on another display by now.
        presenter.pinNextSessionToDisplay(containing: CGPoint(x: 5_000, y: 100))
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        #expect(left == 0)
        #expect(presenter.targetPoint == CGPoint(x: 100, y: 100))
        #expect(presenter.hostedEvidenceLayout().pool.minY == PoolLayout.rest(in: presenter.hostedEvidencePanelSize(), metrics: OverlayMetrics()).top)
        presenter.hide()
        #expect(left == 1)
    }

    @Test("Starting over an older result replaces it, and × or Escape says it was canceled once")
    func startingOverResult() {
        let presenter = makePresenter(clock: ManualClock())
        presenter.setCancelAction { presenter.hide() }
        presenter.show(state: .noSpeechDetected)
        presenter.show(state: .busy(.microphoneStarting))
        presenter.discardRecording()
        #expect(!presenter.hostedEvidenceIsVisible())
        #expect(presenter.hostedEvidenceAnnouncementLog().filter { $0.contains("canceled") }.count == 1)
    }

    @Test("Copy calls the copy hook, then confirms briefly")
    func copyAction() {
        let presenter = makePresenter(clock: ManualClock())
        var copies = 0
        presenter.onCopyResult = { copies += 1 }
        presenter.show(state: .result(.failed(savedInHistory: true), showsWords: true))
        #expect(presenter.hostedEvidenceActionTitle() == "Copy")
        presenter.hostedEvidencePressAction()
        #expect(copies == 1)
        #expect(presenter.hostedEvidenceUserFacingStrings().first == "Copied")
        #expect(presenter.hostedEvidenceActionTitle() == nil)
        presenter.hide()
    }

    @Test("Undo calls the undo hook; an action without a hook is not drawn")
    func undoAction() {
        let presenter = makePresenter(clock: ManualClock())
        presenter.show(state: .discarded(undoUntil: Date().addingTimeInterval(5)))
        #expect(presenter.hostedEvidenceActionTitle() == nil)
        var undos = 0
        presenter.onUndoDiscard = { undos += 1 }
        presenter.show(state: .discarded(undoUntil: Date().addingTimeInterval(5)))
        #expect(presenter.hostedEvidenceActionTitle() == "Undo")
        presenter.hostedEvidencePressAction()
        #expect(undos == 1)
        presenter.hide()
    }

    @Test("Open Settings passes the problem to the settings hook")
    func openSettingsAction() {
        let presenter = makePresenter(clock: ManualClock())
        var opened: [OverlayResult] = []
        presenter.onOpenSettings = { opened.append($0) }
        presenter.show(state: .result(.microphoneAccessOff, showsWords: true))
        #expect(presenter.hostedEvidenceActionTitle() == "Open Settings")
        presenter.hostedEvidencePressAction()
        #expect(opened == [.microphoneAccessOff])
    }

    @Test("The voice moves the ink only while listening, and nothing moves once hidden")
    func inkMoves() {
        let presenter = makePresenter()
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        for _ in 0..<20 { presenter.updateInputLevel(0.7) }
        #expect(presenter.view.surfaceIsRaised)
        presenter.show(state: .result(.copied(.secureField), showsWords: true))
        presenter.updateInputLevel(0.9)
        #expect(!presenter.view.surfaceIsRaised)
        presenter.hide()
        #expect(!presenter.hostedEvidenceIsAnimating())
    }

    @Test("The feather listens, writes and rests with the state, and notices and problems have none", arguments: [false, true])
    func featherPoses(reduceMotion: Bool) {
        let presenter = makePresenter()
        presenter.setHostedAccessibilityPreferences(.init(
            reduceMotion: reduceMotion, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13))
        let poses: [(OverlayState, FeatherLayer.Pose?)] = [
            (.listening(handsFree: true, elapsedSeconds: 0), .listening),
            (.transcribing, .writing),
            (.result(.copied(.secureField), showsWords: true), .still),
            // Sent, but not seen to arrive.
            (.result(.inserted(appName: "Mail", method: .typed), showsWords: true), nil),
            (.result(.notPasted, showsWords: true), nil),
            (.noSpeechDetected, nil),
            (.busy(.stillFinishing), nil),
        ]
        for (state, pose) in poses {
            presenter.show(state: state)
            #expect(presenter.view.featherPose == pose, "\(state)")
        }
        presenter.hide()
        #expect(presenter.view.featherPose == nil)
    }

    @Test("Under Reduce Motion the surface stays flat and its line shows the level at most ten times a second")
    func reducedLevels() {
        let clock = ManualClock()
        let presenter = makePresenter(clock: clock)
        presenter.setHostedAccessibilityPreferences(.init(
            reduceMotion: true, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13))
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        var writes = 0
        var last = presenter.view.lineOpacity
        // A second of input at 100 levels a second, swinging between silence and speech.
        for step in 0..<100 {
            clock.now += 0.01
            presenter.updateInputLevel(step % 14 < 7 ? 0 : 0.9)
            if presenter.view.lineOpacity != last { writes += 1; last = presenter.view.lineOpacity }
        }
        #expect((2...10).contains(writes), "\(writes) changes in a second")
        #expect(!presenter.view.surfaceIsRaised)
        presenter.hide()
    }

    @Test("What the recording began with keeps the pool in place as the time, Stop and the countdown join")
    func poolHoldsStill() {
        for live in [false, true] {
            let presenter = makePresenter()
            presenter.hostedEvidenceSetDisplay(OverlayTestDisplays.notched)
            presenter.setStopAction {}
            presenter.setLiveTranscriptEnabled(live)
            presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
            let before = presenter.hostedEvidenceLayout()
            #expect(before.frames[.time] == nil && before.frames[.stop] == nil)
            presenter.show(state: .listening(handsFree: true, elapsedSeconds: 1_741))
            presenter.showRecordingLimitWarning(limitSeconds: 1_800)
            let after = presenter.hostedEvidenceLayout()
            #expect(after.frames[.time] != nil && after.frames[.stop] != nil)
            #expect(after.pool.minX == before.pool.minX && after.nib == before.nib)
            // The next recording starts centred again.
            presenter.hide()
            presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
            let next = presenter.hostedEvidenceLayout()
            #expect(abs((next.pool.minX + (next.frames[.discard]?.maxX ?? 0) - next.panelSize.width) / 2) <= 0.5)
            presenter.hide()
        }
    }

    @Test("A new color shows at once, in whatever is up")
    func colorChange() throws {
        let presenter = makePresenter()
        presenter.show(state: .transcribing)
        let green = try #require(presenter.hostedEvidenceRenderCurrentPNG())
        presenter.color = .garnet
        #expect(try #require(presenter.hostedEvidenceRenderCurrentPNG()) != green)
        #expect(presenter.hostedEvidencePresentation()?.kind == .transcribing)
        presenter.hide()
    }

    @Test("Stop works once and closes the way to a late discard; each works again next time")
    func stopAndDiscard() {
        let presenter = makePresenter()
        var stops = 0, discards = 0
        presenter.setStopAction { stops += 1 }
        presenter.setCancelAction { discards += 1 }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        presenter.hostedEvidencePressStop()
        presenter.hostedEvidencePressStop()
        presenter.hostedEvidencePressCancel()
        #expect(stops == 1 && discards == 0)
        presenter.show(state: .transcribing)
        #expect(!presenter.hostedEvidenceStopIsAvailable())
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        presenter.hostedEvidencePressCancel()
        presenter.hostedEvidencePressCancel()
        presenter.hostedEvidencePressStop()
        #expect(stops == 1 && discards == 1)
        #expect(presenter.hostedEvidenceWindowCanBecomeKey() == false)
        presenter.hide()
    }

    @Test("The last minute counts down, says so once, and keeps Stop and Discard", arguments: [false, true])
    func countdown(live: Bool) {
        let presenter = makePresenter()
        presenter.setStopAction {}
        presenter.setLiveTranscriptEnabled(live)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 1_741))
        presenter.showRecordingLimitWarning(limitSeconds: 1_800)
        presenter.showRecordingLimitWarning(limitSeconds: 1_800)
        #expect(presenter.hostedEvidenceContent()?.time?.hasSuffix(" left") == true)
        #expect(presenter.hostedEvidenceContent()?.isCountdown == true)
        #expect(presenter.hostedEvidenceStopIsAvailable() && presenter.hostedEvidenceCancelIsAvailable())
        #expect(presenter.hostedEvidenceAnnouncementLog().filter { $0.contains("one minute") }.count == 1)
        presenter.hide()
    }

    @Test("Each outcome is announced once with the board's words, including a silent success")
    func announcements() {
        let presenter = makePresenter()
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        presenter.show(state: .transcribing)
        presenter.show(state: .result(.inserted(appName: "Mail", method: .typed), showsWords: false))
        presenter.show(state: .result(.inserted(appName: "Mail", method: .typed), showsWords: false))
        presenter.hide()
        presenter.announce(result: .inserted(appName: "Notes", method: .typed))
        #expect(presenter.hostedEvidenceAnnouncementLog() == [
            "Listening, hands-free", "Transcribing", "Typed into Mail", "Typed into Notes",
        ])
    }

    @Test("Hold mode hides Stop; hands-free shows it and keeps Stop and Discard apart")
    func stopOnlyInHandsFree() {
        let presenter = makePresenter()
        var stops = 0
        presenter.setStopAction { stops += 1 }
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        #expect(!presenter.hostedEvidenceStopIsAvailable())
        #expect(presenter.hostedEvidenceCancelIsAvailable())
        presenter.hide()
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        #expect(presenter.hostedEvidenceStopIsAvailable())
        presenter.hostedEvidencePressStop()
        #expect(stops == 1)
        presenter.hide()
    }

    @Test("The pool of words shows a hint, then the words, never shrinks while listening, and keeps none after")
    func liveWords() {
        let presenter = makePresenter()
        presenter.setLiveTranscriptEnabled(true)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let empty = presenter.hostedEvidenceLayout().pool
        #expect(presenter.hostedEvidenceUserFacingStrings().contains("Words appear here as you speak"))
        let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
        func say(_ words: String, _ revision: UInt64) {
            presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
                session: session, stablePrefix: words, lastAcceptedRevision: revision, decodedAudioWatermark: revision * 1_600))
            presenter.hostedEvidenceFlushLiveTranscript()
        }
        say(String(repeating: "Move the planning meeting from Thursday to Friday. ", count: 12), 1)
        let full = presenter.hostedEvidenceLayout().pool
        #expect(full.height == empty.height + 5 * 21 && full.origin == empty.origin && full.width == empty.width)
        #expect(!presenter.hostedEvidenceUserFacingStrings().contains("Words appear here as you speak"))
        say("Short.", 2)
        #expect(presenter.hostedEvidenceLayout().pool == full)
        #expect(presenter.hostedEvidenceVisibleTranscript() == "Short.")
        presenter.show(state: .transcribing)
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        #expect(presenter.hostedEvidenceContent()?.shape == .gathered)
        presenter.hide()
    }

    @Test("When the live words stop, the overlay says the recording goes on")
    func wordsStop() {
        let presenter = makePresenter()
        presenter.setLiveTranscriptEnabled(true)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        presenter.showLiveTranscriptUnavailable()
        #expect(presenter.hostedEvidenceUserFacingStrings().contains("Live preview stopped. Still recording."))
        #expect(presenter.hostedEvidenceTextSurfacesAreEmpty())
        presenter.hide()
    }

    @Test("Inserted words are dropped with the state that showed them")
    func insertedWordsLeave() {
        let presenter = makePresenter()
        let state = OverlayState.result(.inserted(appName: "Mail", method: .accessibility), showsWords: true)
        for next in [OverlayState.listening(handsFree: false, elapsedSeconds: 0), .noSpeechDetected] {
            presenter.show(state: state, insertedWords: "Move the meeting.")
            #expect(presenter.hostedEvidenceInsertDetail() == "Move the meeting.")
            presenter.show(state: next)
            #expect(!presenter.hostedEvidenceHoldsInsertedWords())
        }
        presenter.show(state: state, insertedWords: "Move the meeting.")
        presenter.hide()
        #expect(!presenter.hostedEvidenceHoldsInsertedWords() && presenter.hostedEvidenceUserFacingStrings().isEmpty)
    }

    @Test("A display change moves what is up at once, and a hidden overlay decides at its next show")
    func displayChange() {
        let presenter = makePresenter()
        presenter.hostedEvidenceSetDisplay(OverlayTestDisplays.notched)
        presenter.show(state: .transcribing)
        presenter.hostedEvidenceSetDisplay(OverlayTestDisplays.external)
        presenter.hostedEvidenceDisplaysChanged()
        // The window's transparent part may reach past the top of the screen; the pool is on it.
        let window = presenter.hostedEvidenceWindowFrame() ?? .zero, pool = presenter.hostedEvidenceLayout().pool
        #expect(OverlayTestDisplays.external.frame.contains(pool.offsetBy(dx: window.minX, dy: window.maxY - pool.maxY - pool.minY)))
        presenter.hide()
        presenter.hostedEvidenceSetDisplay(OverlayTestDisplays.notched)
        presenter.hostedEvidenceDisplaysChanged()
        #expect(presenter.hostedEvidenceDisplay() == OverlayTestDisplays.external)
        presenter.show(state: .transcribing)
        #expect(presenter.hostedEvidenceDisplay() == OverlayTestDisplays.notched)
        presenter.hide()
    }
}

@MainActor
@Suite("VoiceOver after Undo", .serialized)
struct OverlayUndoAnnouncementTests {
    @Test("VoiceOver hears how a dictation restored with Undo ended", arguments: [false, true])
    func undoAnnouncesTheOutcome(discardedWithButton: Bool) {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
            presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        if discardedWithButton { presenter.hostedEvidencePressCancel() }
        presenter.show(state: .discarded(undoUntil: Date().addingTimeInterval(5)))
        presenter.show(state: .transcribing)
        let before = presenter.hostedEvidenceAnnouncementLog().count
        presenter.show(state: .inserted)
        let after = presenter.hostedEvidenceAnnouncementLog()
        presenter.hide()
        #expect(after.count == before + 1, "\(after)")
    }
}
#endif
