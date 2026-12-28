import AppKit
import Testing
@testable import Steno
@testable import StenoKit

/// Drives the Grove overlay through real transitions on a real window and records what the
/// window server shows, frame by frame (see `WindowFrameRecorder`).
///
/// The survey writes contact sheets to `STENO_FRAME_OUTPUT` and runs only when that is set.
@Suite("Grove overlay transitions, frame by frame", .serialized)
@MainActor
struct OverlayTransitionFrameTests {
    nonisolated static var frameOutput: URL? {
        ProcessInfo.processInfo.environment["STENO_FRAME_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static let words = "Move the planning meeting from Thursday to Friday and send the updated agenda before lunch"
    static let inserted = OverlayState.result(.inserted(appName: "Mail", method: .typed), showsWords: true)

    /// One step of a sequence: wait, then act. With `marks`, the wait also lasts until the
    /// presenter has traced one of them, so the step lands in the phase it names however late
    /// a busy machine runs the animation.
    struct Step {
        let after: Duration
        var marks: [String] = []
        /// Acts only once a picture has been taken of what the steps before this one left. The
        /// window server can hand back nothing for a second or more on a busy Mac.
        var seenFirst = false
        let label: String
        let action: @MainActor (WaveformOverlayPresenter) -> Void
    }

    static func listen(_ after: Duration = .zero) -> Step {
        Step(after: after, label: "call show(listening)") { $0.show(state: .listening(handsFree: false, elapsedSeconds: 0)) }
    }
    static func transcribe(_ after: Duration) -> Step {
        Step(after: after, label: "call show(transcribing)") { $0.show(state: .transcribing) }
    }
    static func insert(_ after: Duration) -> Step {
        Step(after: after, label: "call show(inserted)") { $0.show(state: inserted, insertedWords: words) }
    }
    static func wait(_ after: Duration) -> Step { Step(after: after, label: "wait") { _ in } }
    /// Waits until the presenter traces one of `marks`, then `after` more.
    static func wait(for marks: [String], then after: Duration = .zero) -> Step {
        Step(after: after, marks: marks, label: "wait") { _ in }
    }
    /// Waits, then until a picture has been taken after that.
    static func waitUntilSeen(_ after: Duration) -> [Step] {
        [wait(after), Step(after: .zero, seenFirst: true, label: "seen") { _ in }]
    }
    /// The trace a result writes when it starts to leave.
    static let leaving = ["fade begin"]

    @Test("Survey: live words on and off, through a result and a restart",
          .enabled(if: frameOutput != nil),
          .enabled("the window server must be drawing") { await WindowFrameRecorder.canCaptureWindows })
    func survey() async throws {
        let root = try #require(Self.frameOutput)
        for live in [true, false] {
            let tag = live ? "live" : "nolive"
            // (a) A result that leaves on its own.
            try await record(live: live, name: "\(tag)-a-result-hides", to: root, steps: [
                Self.listen(), Self.transcribe(.milliseconds(700)), Self.insert(.milliseconds(400)), Self.wait(.milliseconds(3_000)),
            ])
            // (b) A new dictation while the result shows: just after it appears, mid-hold and as it leaves.
            for (moment, delay) in [("appear", 60), ("hold", 1_000), ("leaving", 2_060), ("leaving-late", 2_200)] {
                try await record(live: live, name: "\(tag)-b-restart-\(moment)", to: root, steps: [
                    Self.listen(), Self.transcribe(.milliseconds(700)), Self.insert(.milliseconds(400)),
                    Self.listen(.milliseconds(delay)), Self.wait(.milliseconds(800)),
                ])
            }
        }
        // (c) A notice over nothing, a notice over the result, and a copied result.
        try await record(live: true, name: "c-notice-hidden", to: root, steps: [
            Step(after: .zero, label: "call show(busy)") { $0.show(state: .busy(.nothingToPaste)) }, Self.wait(.milliseconds(2_300)),
        ])
        try await record(live: true, name: "c-notice-over-result", to: root, steps: [
            Self.listen(), Self.transcribe(.milliseconds(500)), Self.insert(.milliseconds(300)),
            Step(after: .milliseconds(300), label: "call show(busy)") { $0.show(state: .busy(.nothingToPaste)) },
            Self.wait(.milliseconds(2_800)),
        ])
        try await record(live: true, name: "c-copied-restart", to: root, steps: [
            Self.listen(), Self.transcribe(.milliseconds(500)),
            Step(after: .milliseconds(300), label: "call show(copied)") {
                $0.show(state: .result(.copied(.secureField), showsWords: true), insertedWords: Self.words)
            },
            Self.listen(.milliseconds(1_200)), Self.wait(.milliseconds(800)),
        ])
    }

    // MARK: - Regression

    /// A result leaves once: after its fade begins it only grows
    /// fainter, and once the panel is ordered out nothing of it is drawn again.
    @Test("A result that leaves on its own never comes back on screen",
          .enabled("the window server must be drawing; it is not while the displays sleep") { await WindowFrameRecorder.canCaptureWindows })
    func resultLeavesOnce() async throws {
        let recording = try await record(live: true, name: "regression-a", to: Self.frameOutput, steps: [
            Self.listen(), Self.transcribe(.milliseconds(300)), Self.insert(.milliseconds(300)),
            Self.wait(for: ["orderOut"]),
        ] + Self.waitUntilSeen(.milliseconds(300)))
        let leaving = try #require(recording.time(of: "fade begin"), "the result left")
        let orderedOut = try #require(recording.time(of: "orderOut"), "the panel was ordered out")
        let pictures = Self.inOrder(recording.visibleFrames.filter { $0.time > leaving }.map { (time: $0.time, opacity: $0.opacity) })
        let whole: (time: CFTimeInterval, opacity: Double) = (leaving, 1)
        for (before, picture) in zip([whole] + pictures, pictures) {
            #expect(picture.opacity <= before.opacity + 0.05,
                    "opacity rose from \(before.opacity) to \(picture.opacity) at \(Int((picture.time - leaving) * 1000)) ms into leaving")
        }
        // The window server can go on showing the faded panel for a moment after the order-out. Once
        // it has gone, it stays gone.
        let gone = recording.frames.filter { $0.time > orderedOut }.drop { $0.isOnscreen && $0.alpha > 0.01 }
        #expect(!gone.isEmpty, "the panel was still on screen 300 ms after the order-out")
        let after = gone.filter { $0.isOnscreen && $0.alpha > 0.01 }
        #expect(after.isEmpty, "\(after.count) frames drawn after the order-out, up to \(Int(((after.last?.time ?? orderedOut) - orderedOut) * 1000)) ms, alpha up to \(after.map(\.alpha).max() ?? 0)")
    }

    /// Two pictures begun within one display frame can come back in either order, and the fade starts
    /// fast. Puts the first such pair right, and no other, when they are no further apart than the fade
    /// goes in that time.
    private static func inOrder(_ pictures: [(time: CFTimeInterval, opacity: Double)]) -> [(time: CFTimeInterval, opacity: Double)] {
        var ordered = pictures
        let pair = pictures.indices.dropFirst().first {
            pictures[$0].time - pictures[$0 - 1].time < 1.0 / 60 && (0.05...0.25).contains(pictures[$0].opacity - pictures[$0 - 1].opacity)
        }
        if let pair { ordered.swapAt(pair - 1, pair) }
        return ordered
    }

    @Test("Only two pictures that changed places are put right", arguments: [
        ([1, 0.918, 0.976, 0.7, 0], true),
        ([1, 0.9, 0.1, 0.9, 0.1, 0], false),
        ([1, 0.6, 0.8, 0.6, 0.8, 0], false),
        ([1, 0.8, 1, 0.6, 0.8, 0.4], false),
        ([0.5, 0, 1], false),
    ])
    func swappedPictures(opacities: [Double], areFine: Bool) {
        let ordered = Self.inOrder(opacities.enumerated().map { (time: Double($0) * 0.005, opacity: $1) }).map(\.opacity)
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $1 <= $0 + 0.05 } == areFine, "\(ordered)")
    }

    struct Restart: Sendable, CustomTestStringConvertible {
        let name: String
        /// After the result shows.
        let milliseconds: Int
        /// Restart once the result has begun to leave, rather than at a time.
        var whileLeaving = false
        var testDescription: String { name }
    }

    nonisolated static let restarts: [Restart] = [
        Restart(name: "holding", milliseconds: 900),
        Restart(name: "leaving", milliseconds: 200, whileLeaving: true),
    ]

    /// A new dictation while a result is up starts from nothing, as one from a hidden overlay
    /// does: the result's words never show inside the listening island, and the panel appears
    /// afresh rather than morphing out of the card.
    @Test("A new dictation over a result appears fresh, without the result's words",
          .enabled("the window server must be drawing; it is not while the displays sleep") { await WindowFrameRecorder.canCaptureWindows },
          arguments: restarts)
    func restartAppearsFresh(restart: Restart) async throws {
        // Again when the restart came too late or no picture shows the card. A Mac that is slow to hand
        // back a picture can let the result leave first, and that is another test.
        let deadline = ContinuousClock.now + hangGuardCeiling
        while ContinuousClock.now < deadline {
            if try await restartWasSeen(restart, isLast: false) { return }
        }
        _ = try await restartWasSeen(restart, isLast: true)
    }

    /// Returns false, with nothing judged, when no picture shows the card before the restart or the end.
    private func restartWasSeen(_ restart: Restart, isLast: Bool) async throws -> Bool {
        final class Box { var rect: CGRect? }
        let label = Box()
        let recording = try await record(live: false, name: "regression-\(restart.testDescription)-b", to: Self.frameOutput, steps: [
            Self.listen(),
        ] + Self.waitUntilSeen(.milliseconds(1_000)) + [
            Self.transcribe(.zero), Self.insert(.milliseconds(300)),
            Step(after: .milliseconds(200), label: "measure the result's words") { label.rect = $0.hostedEvidenceLayout().frames[.title] },
        ] + (restart.whileLeaving
            ? [Step(after: .zero, marks: Self.leaving, label: "call show(listening)") { $0.show(state: .listening(handsFree: false, elapsedSeconds: 0)) }]
            // The full card has to be in a picture, or one shown a moment too long can't be told from a fault.
            : Self.waitUntilSeen(.milliseconds(restart.milliseconds - 200)) + [Self.listen()])
        + Self.waitUntilSeen(.milliseconds(1_200)))
        let words = try #require(label.rect, "the result showed words")
        let restarted = try #require(recording.marks.last { $0.label == "call show(listening)" }?.time)
        let inserted = try #require(recording.time(of: "call show(inserted)"))
        // The window server can go on showing the card, at its full size, for a moment after the restart.
        // The card is the widest picture of the result: the last one before the restart is stamped when
        // it was begun, and can already show the new island.
        let results = recording.visibleFrames.filter { $0.time > inserted && $0.time < restarted }.map { (frame: $0, box: $0.opaqueBox()) }
        let seen = results.compactMap(\.box).max { $0.width < $1.width }
        let hadLeft = recording.marks(after: inserted, upTo: restarted).contains { mark in Self.leaving.contains { mark.label.contains($0) } }
        if seen == nil || hadLeft != restart.whileLeaving, !isLast {
            print("\(restart): no restart over a card in a picture, again")
            return false
        }
        let card = try #require(seen, "\(restart): the result showed before the restart")
        try #require(hadLeft == restart.whileLeaving, "\(restart): the restart came at the wrong moment")
        let presented = recording.marks.filter { $0.time >= restarted && $0.label.hasPrefix("present") }
        #expect(presented.first?.label.contains("visible=false") == true,
                "\(restart): presented as \(presented.first?.label ?? "nothing")")
        // Frames are judged from the moment the presenter showed the new island, which a busy
        // main thread can delay well past the call.
        let shown = presented.first?.time ?? restarted
        // What a fresh listening island draws where the result's words were: the first session's,
        // from its appearance until it stopped.
        let started = try #require(recording.marks.first { $0.label == "call show(listening)" }?.time)
        let stopped = try #require(recording.time(of: "call show(transcribing)"))
        let settled = recording.visibleFrames.filter { $0.time > started && $0.time < stopped }
        let listening = try #require(settled.last, "\(restart): the first listening island showed")
        let result = try #require(results.last { $0.box == card }?.frame)
        let fresh = settled.map { $0.brightness(in: words) }.max() ?? 0
        let frames = Array(recording.visibleFrames.filter { $0.time > shown + 0.02 }.drop { $0.opaqueBox() == card })
        let wrong = frames.filter { $0.brightness(in: words) > fresh + 0.03 }
        if !wrong.isEmpty { Self.keepPictures(of: recording, wrong, "restart-\(restart.name)") }
        // Noise from the Mac is not the result's words. Any other wrong picture is judged below.
        if !wrong.isEmpty, !isLast, wrong.allSatisfy({ $0.isNoise(over: result, then: listening, words: words) }) {
            print("\(restart): \(wrong.count) pictures with something in them that Steno never drew, again")
            return false
        }
        // Only a picture with nothing in it says nothing. The words showing before it is a fault already.
        if wrong.isEmpty, !isLast, frames.last?.opaqueBox() == nil {
            print("\(restart): no picture of what came after, again")
            return false
        }
        // It shows, and stays: a show during the result's fade must not be faded with it.
        #expect(frames.last.map { $0.opacity > 0.9 } == true,
                "\(restart): the listening island showed (last opacity \(frames.last?.opacity ?? 0))")
        for frame in frames {
            let ink = frame.brightness(in: words)
            #expect(ink <= fresh + 0.03,
                    "\(restart): the result's words showed at \(Int((frame.time - shown) * 1000)) ms (brightness \(ink), fresh \(fresh)), drawn at \(frame.opaqueBox() ?? .zero); the card was at \(card)")
        }
        return true
    }

    struct Collapse: Sendable, CustomTestStringConvertible {
        let reduceMotion: Bool
        var testDescription: String { reduceMotion ? "reduce-motion" : "motion" }
    }

    nonisolated static let collapses = [Collapse(reduceMotion: false), Collapse(reduceMotion: true)]

    /// Stopping a dictation folds the live words away with the same motion that grew them: the
    /// shell springs from the words panel up to the Transcribing row, or under Reduce Motion
    /// cross-fades between the two shapes. It never snaps in one frame.
    @Test("Stopping with live words folds the panel to the row, never in one frame",
          .enabled("the window server must be drawing; it is not while the displays sleep") { await WindowFrameRecorder.canCaptureWindows },
          arguments: collapses)
    func liveWordsCollapse(collapse: Collapse) async throws {
        // Again when no picture shows the short fold. A Mac too busy to draw it looks the same as an
        // overlay that snaps, so only a fold that is missing every time is a fault.
        let deadline = ContinuousClock.now + hangGuardCeiling
        while ContinuousClock.now < deadline {
            if try await collapseWasSeen(collapse, isLast: false) { return }
        }
        _ = try await collapseWasSeen(collapse, isLast: true)
    }

    /// Returns false, with nothing judged, when no picture shows the fold.
    private func collapseWasSeen(_ collapse: Collapse, isLast: Bool) async throws -> Bool {
        let speak = Step(after: .milliseconds(150), label: "speak") { presenter in
            let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
            presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
                session: session, stablePrefix: OverlayRenderingTests.longText, revisableTail: "", lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
            presenter.hostedEvidenceFlushLiveTranscript()
        }
        let recording = try await record(
            live: true, name: "regression-\(collapse.testDescription)-collapse", to: Self.frameOutput,
            steps: [Self.listen(), speak] + Self.waitUntilSeen(.milliseconds(900))
                + [Self.transcribe(.zero)] + Self.waitUntilSeen(.milliseconds(900))
        ) { presenter in
            presenter.setHostedAccessibilityPreferences(.init(
                reduceMotion: collapse.reduceMotion, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13
            ))
        }
        let released = try #require(recording.time(of: "call show(transcribing)"))
        // A slow Mac can hand back a picture with nothing in it.
        let isPictured = recording.visibleFrames.contains { $0.time < released && $0.time > released - 0.3 && $0.opaqueBox() != nil }
            && recording.visibleFrames.last.map { $0.time > released + 0.4 && $0.opaqueBox() != nil } == true
        if !isPictured, !isLast {
            print("\(collapse): no picture of the panel or the row, again")
            return false
        }
        // A capture is stamped when it starts and may show what was drawn a moment later, so the
        // panel is the tallest picture of the moments before the release, not the last.
        let before = try #require(
            recording.visibleFrames.filter { $0.time < released && $0.time > released - 0.3 }.suffix(12).compactMap { $0.opaqueBox() }
                .max { $0.height < $1.height },
            "\(collapse): the words panel showed before the release")
        let after = recording.visibleFrames.filter { $0.time > released }
        let row = try #require(after.last?.opaqueBox(), "\(collapse): the row showed after the release")
        try #require(before.height > row.height + 20,
                     "\(collapse): the panel (\(before.height) pt) is taller than the row (\(row.height) pt)")
        // A point in the words area, below the row, which the panel covers and the row does not.
        let probe = CGPoint(x: before.midX, y: (row.maxY + before.maxY) / 2)
        let fading = after.map { $0.alpha(at: probe) }.filter { $0 > 0.15 && $0 < 0.85 }
        let heights = after.compactMap { $0.opaqueBox()?.height }
        // A spring walks the shell through many sizes; a cross-fade blends two shapes, where a
        // capture mid-fade can catch at most a passing edge.
        let between = Set(heights.filter { $0 > row.height + 2 && $0 < before.height - 2 }.map { Int($0) })
        let trace = heights.map { Int($0) }.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }
            .map(String.init).joined(separator: " ")
        if collapse.reduceMotion {
            #expect(between.count < 3, "\(collapse): under Reduce Motion the shell moved through \(between.count) sizes: \(trace)")
        }
        let isSeen = collapse.reduceMotion ? !fading.isEmpty : between.count >= 3
        if !isSeen, isLast { Self.keepPictures(of: recording, Array(after.prefix(1)), "collapse-\(collapse.testDescription)") }
        if !isSeen, !isLast {
            print("\(collapse): no picture of the fold, again")
            return false
        }
        if collapse.reduceMotion, !isSeen, ProcessInfo.processInfo.environment["STENO_MAY_MISS_THE_FADE"] != nil {
            // GitHub's Macs can leave a fade this short out of every picture. `wordsFade` makes sure of it
            // there, and the test before a merge still has to see it.
            print("\(collapse): this Mac never showed the fade")
        } else if collapse.reduceMotion {
            #expect(!fading.isEmpty, "\(collapse): the words area went from the panel to nothing without a cross-fade")
        } else {
            #expect(between.count >= 3,
                    "\(collapse): the shell went from \(Int(before.height)) to \(Int(row.height)) pt through \(between.count) sizes: \(trace)")
        }
        return true
    }

    // MARK: - Harness

    /// Puts what a failed test saw with the other pictures, which GitHub keeps. A slow Mac shows
    /// things that can't be made to happen again on another one.
    ///
    /// All of them on one sheet, and as they were taken: each wrong one and the two on either side of it.
    private static func keepPictures(of recording: WindowFrameRecorder.Recording, _ wrong: [WindowFrameRecorder.Frame], _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["STENO_UI_RENDER_OUTPUT"] else { return }
        let output = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("failed-transitions/\(name)", isDirectory: true)
        do {
            _ = try FrameContactSheet.write(recording, title: name, to: output.appendingPathComponent("all.png"))
            let times = Set(wrong.map(\.time)), frames = recording.frames
            for index in frames.indices where frames[max(0, index - 2)...min(frames.count - 1, index + 2)].contains(where: { times.contains($0.time) }) {
                let label = times.contains(frames[index].time) ? "wrong" : "beside"
                let milliseconds = Int((frames[index].time - recording.start) * 1_000)
                let picture = frames[index].image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                try picture?.write(to: output.appendingPathComponent("\(milliseconds)-ms-\(index)-\(label).png"))
            }
        } catch {
            print("\(name): its pictures were not kept: \(error)")
        }
    }

    /// A presenter with a real window on the main display, with motion on.
    static func makePresenter(live: Bool) -> WaveformOverlayPresenter {
        RealPointer.ignore()
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.updateAppearance(NSAppearance(named: .darkAqua))
        presenter.setHostedAccessibilityPreferences(.init(
            reduceMotion: false, reduceTransparency: false, increaseContrast: false, preferredBodyPointSize: 13
        ))
        presenter.setLiveTranscriptEnabled(live)
        presenter.setStopAction {}
        presenter.onCopyResult = {}
        presenter.onUndoDiscard = {}
        presenter.onOpenSettings = { _ in }
        presenter.pinNextSessionToDisplay(containing: NSScreen.main.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) })
        presenter.prepareWindow()
        return presenter
    }

    /// Runs `steps` on a fresh presenter while recording its window, writes the contact sheet
    /// `name`.png under `directory` when given, and returns the recording.
    @discardableResult
    func record(live: Bool, name: String, to directory: URL?, steps: [Step],
                configure: ((WaveformOverlayPresenter) -> Void)? = nil) async throws -> WindowFrameRecorder.Recording {
        try #require(WindowFrameRecorder.isAvailable)
        if directory != nil, let filter = ProcessInfo.processInfo.environment["STENO_FRAME_FILTER"],
           !filter.split(separator: ",").contains(where: { name.contains($0) }) {
            return WindowFrameRecorder.Recording(start: 0, frames: [], marks: [])
        }
        let presenter = Self.makePresenter(live: live)
        configure?(presenter)
        let window = try #require(presenter.hostedEvidenceWindowNumber().flatMap { NSApp.window(withWindowNumber: $0) })
        let recorder = WindowFrameRecorder(window: window)
        presenter.setHostedTraceHandler { recorder.mark($0) }
        recorder.start()
        for step in steps {
            if !step.marks.isEmpty {
                try #require(await eventuallyOnMain { recorder.hasMark(containing: step.marks) }, "no \(step.marks) traced")
            }
            if step.after > .zero { try await Task.sleep(for: step.after) }
            if step.seenFirst {
                let settled = CACurrentMediaTime()
                try #require(await eventuallyOnMain { recorder.pictures(after: settled) > 0 }, "no picture was taken before \(step.label)")
            }
            recorder.mark(step.label)
            step.action(presenter)
        }
        let recording = recorder.stop()
        presenter.setHostedTraceHandler(nil)
        presenter.hide()
        if let directory {
            try FrameContactSheet.write(recording, title: name, to: directory.appendingPathComponent(name + ".png"))
            let log = recording.marks.map { String(format: "%7.1f ms  %@", ($0.time - recording.start) * 1000, $0.label) }
            try log.joined(separator: "\n").write(to: directory.appendingPathComponent(name + ".log"), atomically: true, encoding: .utf8)
            let rows = recording.frames.map { frame -> String in
                let box = frame.opaqueBox().map { "\(Int($0.width))x\(Int($0.height))@\(Int($0.minX)),\(Int($0.minY))" } ?? "-"
                return String(format: "%7.1f\t%@\t%.2f\t%@\t%@", (frame.time - recording.start) * 1000,
                              frame.isOnscreen ? "on" : "off", frame.alpha, NSStringFromRect(frame.bounds), box)
            }
            try rows.joined(separator: "\n").write(to: directory.appendingPathComponent(name + ".frames.tsv"), atomically: true, encoding: .utf8)
        }
        return recording
    }
}
