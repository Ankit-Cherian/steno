import AppKit
import os
import Testing
@testable import Steno
@testable import StenoKit

/// The falling drop and the captions, in the real windows they use, as the window server draws them.
@Suite("The falling drop and captions on screen", .serialized,
       .enabled("the window server must be drawing; it is not while the displays sleep") { await WindowFrameRecorder.canCaptureWindows })
@MainActor
struct OverlayWindowTests {
    private let inserted = OverlayState.result(.inserted(appName: "Mail", method: .typed), showsWords: false)

    private func presenter(reduceMotion: Bool = false) -> WaveformOverlayPresenter {
        let presenter = OverlayTransitionFrameTests.makePresenter(live: false)
        presenter.setHostedAccessibilityPreferences(.init(reduceMotion: reduceMotion))
        return presenter
    }

    private func gather(_ presenter: WaveformOverlayPresenter) async throws {
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        try await Task.sleep(for: .milliseconds(250))
        presenter.show(state: .transcribing)
        try await Task.sleep(for: .milliseconds(450))
    }

    @Test("The elapsed time moves on without anything fading", arguments: [false, true])
    func timeTicksInPlace(reduceMotion: Bool) async throws {
        let presenter = presenter(reduceMotion: reduceMotion)
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 5))
        func fading() -> [String] {
            func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
            let all = presenter.view.layer.map(layers) ?? []
            return all.flatMap { $0.animationKeys() ?? [] }.filter { ["transition", "fade", "opacity"].contains($0) }
        }
        func shown() -> String? { presenter.hostedEvidenceContent()?.time }
        #expect(await eventuallyOnMain { shown() != nil && fading().isEmpty }, "still arriving: \(fading())")
        for _ in 0..<2 {
            let before = shown()
            #expect(await eventuallyOnMain { shown() != before })
            #expect(fading().isEmpty, "\(before ?? "") to \(shown() ?? "")")
        }
    }

    @Test("The drop falls from the overlay to the text cursor, speeding up, and then its window is gone")
    func falls() async throws {
        let screen = try #require(NSScreen.main)
        let presenter = presenter()
        defer { presenter.hide() }
        let caret = CGRect(x: screen.frame.midX - 260, y: screen.frame.midY, width: 1, height: 18)
        // The first pictures of a window that has just appeared can take longer than the fall, and
        // every picture can on a busy Mac.
        var fallen: [CGPoint] = [], start = CGPoint.zero
        let deadline = ContinuousClock.now + hangGuardCeiling
        while fallen.count < 4, ContinuousClock.now < deadline {
            try await gather(presenter)
            presenter.show(state: inserted, insertedWords: nil, caret: caret)
            #expect(presenter.drop.isFalling)
            let panel = try #require(presenter.drop.panel), frame = panel.frame
            #expect(panel.ignoresMouseEvents && !panel.canBecomeKey)
            let drop = try #require(panel.contentView?.layer?.sublayers?.first)
            let lands = panel.convertPoint(toScreen: drop.position)
            #expect(abs(lands.x - caret.midX) < 1 && abs(lands.y - caret.midY) < 1, "lands at \(lands), cursor at \(caret)")
            let way = try #require((drop.animation(forKey: "position") as? CAKeyframeAnimation)?.values as? [CGPoint])
            #expect(way.last == drop.position)
            // Only the drop is judged. The ring that marks the landing is timed from before the window
            // is drawn, so on a busy Mac it can show first, and the pictures would then hold both.
            let ring = try #require(panel.contentView?.layer?.sublayers?.last)
            try #require(ring !== drop)
            ring.isHidden = true
            start = panel.convertPoint(toScreen: try #require(way.first))
            let recorder = WindowFrameRecorder(window: panel, interval: 1.0 / 120)
            recorder.start()
            #expect(await eventuallyOnMain { !presenter.drop.isFalling })
            #expect(!panel.isVisible)
            // Pictures are measured down from the window's top.
            fallen = recorder.stop().visibleFrames.compactMap { $0.opaqueBox() }.map { CGPoint(x: frame.minX + $0.midX, y: frame.maxY - $0.midY) }
        }
        try #require(fallen.count >= 4, "only \(fallen.count) pictures of the drop")
        #expect(zip(fallen, fallen.dropFirst()).allSatisfy { $1.y <= $0.y + 2 }, "it only goes down: \(fallen)")
        #expect(fallen.last!.y < fallen.first!.y - 10)
        // Every picture has it on the straight way from the overlay to the cursor.
        let across = caret.midX - start.x, down = caret.midY - start.y
        for point in fallen {
            let right: CGFloat = point.x - start.x, below: CGFloat = point.y - start.y
            let off: CGFloat = abs(right * down - below * across) / hypot(across, down)
            #expect(off < 8, "\(point) is \(off) points off the way from \(start) to \(caret)")
        }
    }

    @Test("Nothing falls with Reduce Motion, or to a cursor on another display")
    func staysPut() async throws {
        let screen = try #require(NSScreen.main)
        let still = presenter(reduceMotion: true)
        try await gather(still)
        still.show(state: inserted, insertedWords: nil, caret: CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 1, height: 18))
        #expect(!still.drop.isFalling)
        still.hide()
        let away = presenter()
        try await gather(away)
        away.show(state: inserted, insertedWords: nil, caret: CGRect(x: 90_000, y: 90_000, width: 1, height: 18))
        #expect(!away.drop.isFalling)

        // Moved below the words, the overlay finishes where it is.
        let low = presenter()
        low.arrangement.places = [try #require(low.hostedEvidenceDisplay() ?? OverlayPlacementPolicy.resolve(displays: OverlayDisplayDescriptor.current, targetPoint: NSEvent.mouseLocation)).key:
            OverlayPlace(across: 0.5, inward: 0, isLow: true)]
        try await gather(low)
        let on = try #require(low.hostedEvidenceDisplay()).frame
        low.show(state: inserted, insertedWords: nil, caret: CGRect(x: on.midX, y: on.midY, width: 1, height: 18))
        #expect(!low.drop.isFalling && low.hostedEvidenceIsVisible())
        low.hide()
        away.hide()
    }

    @Test("A new dictation during the fall takes the drop away at once")
    func interrupted() async throws {
        let screen = try #require(NSScreen.main)
        let presenter = presenter()
        defer { presenter.hide() }
        try await gather(presenter)
        presenter.show(state: inserted, insertedWords: nil, caret: CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 1, height: 18))
        #expect(presenter.drop.isFalling)
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))
        #expect(!presenter.drop.isFalling)
        #expect(presenter.drop.panel?.isVisible == false)
    }

    // MARK: Looking for where the words landed

    /// An app that says where its cursor is only once the test lets it.
    private final class HeldApp: Sendable {
        private let gate = DispatchSemaphore(value: 0)
        private let state = OSAllocatedUnfairLock(initialState: (isAsked: false, hasAnswered: false))
        var isAsked: Bool { state.withLock { $0.isAsked } }
        var hasAnswered: Bool { state.withLock { $0.hasAnswered } }

        func answer() { gate.signal() }

        func reading(_ caret: CGRect) -> CaretReading {
            state.withLock { $0.isAsked = true }
            _ = gate.wait(timeout: .now() + .seconds(Int(hangGuardCeiling.components.seconds)))
            state.withLock { $0.hasAnswered = true }
            return .arrived(caret)
        }
    }

    /// Shows a result while an app is being asked where its cursor is: again when the overlay gave up
    /// before a busy Mac got to ask.
    private func showResult(_ presenter: WaveformOverlayPresenter, at caret: CGRect) async throws -> HeldApp {
        let deadline = ContinuousClock.now + hangGuardCeiling
        while true {
            try await gather(presenter)
            let app = HeldApp()
            presenter.show(state: inserted, insertedWords: nil, landing: landing { app.reading(caret) })
            _ = await eventuallyOnMain { app.isAsked || presenter.state == inserted }
            if app.isAsked || ContinuousClock.now > deadline { return app }
        }
    }

    private func landing(_ reading: @escaping @Sendable () -> CaretReading) -> InsertionLanding { InsertionLanding(read: reading) }

    @Test("An app that never answers doesn't hold up the result, and nothing falls")
    func appHangs() async throws {
        let presenter = presenter()
        defer { presenter.hide() }
        let app = try await showResult(presenter, at: CGRect(x: 500, y: 500, width: 0, height: 17))
        #expect(await eventuallyOnMain { presenter.state == inserted })
        try #require(!app.hasAnswered, "before the app answers")
        #expect(!presenter.drop.isFalling)
        app.answer()
        #expect(await eventuallyOnMain { app.hasAnswered })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!presenter.drop.isFalling, "a late answer changes nothing")
    }

    @Test("A field that reports nothing, or a cursor elsewhere, leaves the drop where it is", arguments: [CaretReading.unknown, .waiting])
    func noLanding(reading: CaretReading) async throws {
        let presenter = presenter()
        defer { presenter.hide() }
        try await gather(presenter)
        presenter.show(state: inserted, insertedWords: nil, landing: landing { reading })
        #expect(await eventuallyOnMain { presenter.state == inserted })
        #expect(!presenter.drop.isFalling)
    }

    @Test("A dictation that starts during the check drops its answer")
    func newDictationDuringCheck() async throws {
        let screen = try #require(NSScreen.main)
        let presenter = presenter()
        defer { presenter.hide() }
        let app = try await showResult(presenter, at: CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 0, height: 17))
        let listening = OverlayState.listening(handsFree: false, elapsedSeconds: 0)
        presenter.show(state: listening)
        app.answer()
        #expect(await eventuallyOnMain { app.hasAnswered })
        try await Task.sleep(for: .milliseconds(400))
        #expect(presenter.state == listening && !presenter.drop.isFalling)
    }

    // MARK: One piece of ink

    /// A step in color, of 255, that counts as a line. Dithering alone reaches 2.0 across a strip in
    /// real windows; a line only 3 levels lighter than the ink reads 3.2 or more.
    private static let faintLine = 2.5

    /// The largest jump in color from one row to the next inside the ink, averaged over a strip without
    /// words, beyond what the ink's own gradient changes there. The ink is one gradient, so a jump is an
    /// edge between two layers. macOS dithers gradients by a level or two from pixel to pixel; across
    /// the strip that evens out, but not quite in the 8 pixels it has on a display that isn't Retina.
    /// `rows` narrows the search to ink that ends in a curve; otherwise the ink's own edges are left out.
    static func largestStep(in image: CGImage, columns: Range<Int>, rows searched: Range<Int>? = nil, scale: Int) -> (size: Double, row: Int) {
        let width = columns.count, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let strip = image.cropping(to: CGRect(x: columns.lowerBound, y: 0, width: width, height: height)) else { return (0, 0) }
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        // Each row's color, or nil where the ink doesn't cover the strip.
        let rows: [[Double]?] = (0..<height).map { y in
            var sum = [0.0, 0.0, 0.0]
            for x in 0..<width {
                let at = (y * width + x) * 4
                guard bytes[at + 3] > 252 else { return nil }
                for channel in 0..<3 { sum[channel] += Double(bytes[at + channel]) }
            }
            return sum.map { $0 / Double(width) }
        }
        var largest = (size: 0.0, row: 0), y = 0
        while y < height {
            guard rows[y] != nil else { y += 1; continue }
            let top = y
            while y < height, rows[y] != nil { y += 1 }
            // The bright surface line and the pool's own edges are meant to show.
            guard y - top > 16 * scale else { continue }
            let inner = (top + 7 * scale)..<(y - 3 * scale)
            for row in inner.clamped(to: searched ?? 0..<height) {
                guard let here = rows[row], let above = rows[row - 1] else { continue }
                let low = max(inner.lowerBound, row - 7), high = min(inner.upperBound - 1, row + 6)
                guard let first = rows[low], let last = rows[high], high > low else { continue }
                let step = (0..<3).map { channel in
                    let slope = (last[channel] - first[channel]) / Double(high - low)
                    return abs(here[channel] - above[channel] - slope)
                }.max() ?? 0
                if step > largest.size { largest = (step, row) }
            }
        }
        return largest
    }

    @Test("A line between two nearly equal colors is found")
    func seamsAreFound() throws {
        // The ink as the window server draws it: a gradient with a level or two of noise in every pixel.
        func picture(lineHeight: Int?) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 40, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for y in 0..<200 {
                for x in 0..<40 {
                    let step: Int = (x * 2 + y * 3) % 5
                    let noise: Double = Double(step) - 2
                    let onLine = y >= 70 && y < 70 + (lineHeight ?? 0)
                    let added: Double = noise + (onLine ? 3 : 0), depth: Double = Double(y) / 200
                    let level = { (high: Double, low: Double) -> CGFloat in
                        let value: Double = high + (low - high) * depth + added
                        return CGFloat(value / 255)
                    }
                    context.setFillColor(CGColor(srgbRed: level(31, 18), green: level(74, 40), blue: level(53, 29), alpha: 1))
                    context.fill(CGRect(x: x, y: 199 - y, width: 1, height: 1))
                }
            }
            return try #require(context.makeImage())
        }
        for (columns, scale) in [(10..<26, 2), (10..<18, 1)] {
            #expect(Self.largestStep(in: try picture(lineHeight: nil), columns: columns, scale: scale).size < Self.faintLine)
            for height in [1, 2] {
                let found = Self.largestStep(in: try picture(lineHeight: height), columns: columns, scale: scale)
                #expect(found.size > Self.faintLine, "a line \(height) high, 3 levels lighter, at \(scale)x")
                #expect([70, 70 + height].contains(found.row))
            }
        }
    }

    @Test("Live words, turning a page and folding show no line across the ink, and the shadow is never cut off, growing down and growing up",
          arguments: StenoColor.allCases, [false, true])
    func noSeams(color: StenoColor, growsUp: Bool) async throws {
        let presenter = OverlayTransitionFrameTests.makePresenter(live: true)
        defer { presenter.hide() }
        if growsUp {
            presenter.arrangement.places = [try #require(presenter.hostedEvidenceDisplay()).key: OverlayPlace(across: 0.5, inward: 0.1, isLow: true)]
        }
        presenter.color = color
        presenter.updateAppearance(NSAppearance(named: .aqua))
        // Again when no picture shows the short fold. A Mac too busy to draw it looks the same as an
        // overlay that snaps, so only a fold that is missing every time is a fault.
        let deadline = ContinuousClock.now + hangGuardCeiling
        repeat {
            if try await noSeams(presenter, growsUp: growsUp) { return }
            print("the fold was missed, again")
            presenter.hide()
        } while ContinuousClock.now < deadline
        Issue.record("no picture of the fold in any attempt")
    }

    /// Returns false when no picture caught the pool drawing together, or one that is needed is missing or blank.
    private func noSeams(_ presenter: WaveformOverlayPresenter, growsUp: Bool) async throws -> Bool {
        let color = presenter.color
        let window = try #require(presenter.hostedEvidenceWindowNumber().flatMap { NSApp.window(withWindowNumber: $0) })
        let recorder = WindowFrameRecorder(window: window, interval: 1.0 / 60)
        recorder.start()
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
        let words = OverlayRenderingTests.longText.split(separator: " ")
        for step in 1...8 {
            presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
                session: session, stablePrefix: words.prefix(words.count * step / 8).joined(separator: " "),
                lastAcceptedRevision: UInt64(step), decodedAudioWatermark: UInt64(step) * 1_600))
            presenter.hostedEvidenceFlushLiveTranscript()
            for tick in 0..<9 {
                let wave: Float = sin(Float(step * 9 + tick) * 0.5)
                presenter.updateInputLevel(0.4 * abs(wave))
                try await Task.sleep(for: .milliseconds(33))
            }
        }
        let pool = presenter.hostedEvidenceLayout().pool
        #expect(!presenter.hostedEvidenceVisibleTranscript().isEmpty && presenter.hostedEvidenceLayout().growsUp == growsUp)
        let folded = CACurrentMediaTime()
        presenter.show(state: .transcribing)
        let drop = presenter.hostedEvidenceLayout().pool
        #expect(await eventuallyOnMain { CACurrentMediaTime() - folded > 0.6 && recorder.pictures(after: folded) > 10 })
        let recording = recorder.stop()

        let frames = recording.visibleFrames
        // Two strips are checked in each picture before the fold and one after.
        let speaking = frames.count { $0.time < folded }, after = frames.count - speaking
        guard speaking >= 21, after >= 10 else { return false }
        // A picture is stamped when it is asked for and can show what was drawn a little later, so the
        // last one before the fold may show it. The first ones after can still show the full pool.
        let before = try #require(frames.last { $0.time < folded }).time
        // A busy window server can hand back a blank picture of a window it is showing.
        guard frames.allSatisfy({ $0.time < folded || $0.opaqueBox() != nil }),
              let tall = frames.last(where: { $0.time < before })?.opaqueBox()?.height,
              let small = frames.last?.opaqueBox()?.height else { return false }
        let began = try #require(frames.first { $0.time > folded && ($0.opaqueBox()?.height ?? tall) < tall - 2 }, "the pool never drew together").time
        let between = frames.count { $0.time >= began && ($0.opaqueBox()?.height ?? 0) > small + 2 }
        var checked = 0, folding = 0
        for frame in frames {
            guard let image = frame.image, frame.bounds.width > 0 else { continue }
            let scale = CGFloat(image.width) / frame.bounds.width
            // Left of the words, and between them and the scroll bar until the × slides through there.
            for x in frame.time < before ? [pool.minX + 6, pool.maxX - 17] : [pool.minX + 6] {
                let columns = Int(x * scale)..<Int((x + 8) * scale)
                let step = Self.largestStep(in: image, columns: columns, scale: Int(scale))
                #expect(step.size < Self.faintLine, "\(color), \(Int((frame.time - recording.start) * 1000)) ms: a line at row \(step.row)")
                checked += 1
            }
            // The pool draws together into the drop as one solid piece. Two pieces fading into each other
            // would let the screen through, and show the edge of one inside the other.
            if frame.time > folded {
                // Until it draws together the words are there, and cross the middle.
                if frame.time >= began {
                    let columns = Int(drop.midX * scale)..<Int((drop.midX + 8) * scale)
                    let rows = Int((drop.minY + 6) * scale)..<Int((drop.maxY - 5) * scale)
                    let step = Self.largestStep(in: image, columns: columns, rows: rows, scale: Int(scale))
                    #expect(step.size < Self.faintLine, "\(color), \(Int((frame.time - folded) * 1000)) ms into the fold: a line at row \(step.row)")
                }
                let solid = NSBitmapImageRep(cgImage: image).colorAt(x: Int(drop.midX * scale), y: Int(drop.midY * scale))?.alphaComponent ?? 0
                #expect(solid > 0.98, "\(color), \(Int((frame.time - folded) * 1000)) ms into the fold: the ink is \(solid) solid")
                folding += 1
            }
            // A shadow that reaches the window's edge would end in a straight line there.
            let rep = NSBitmapImageRep(cgImage: image)
            let rim = stride(from: 0, to: image.width, by: 4).flatMap { [($0, 0), ($0, image.height - 1)] }
                + stride(from: 0, to: image.height, by: 4).flatMap { [(0, $0), (image.width - 1, $0)] }
            let most = rim.map { rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 0 }.max() ?? 0
            #expect(most < 0.012, "\(color): the shadow reaches the edge at \(most)")
        }
        #expect(checked > 40 && folding >= 10)
        // There is a shadow to cut off: just under the pool, outside it.
        let still = try #require(frames.last { $0.time < folded - 0.05 }?.image, "the full pool showed")
        let scale = CGFloat(still.width) / presenter.hostedEvidencePanelSize().width
        let x = Int(pool.midX * scale), y = Int((pool.maxY + 5) * scale)
        let shadow: CGFloat = NSBitmapImageRep(cgImage: still).colorAt(x: x, y: y)?.alphaComponent ?? 0
        #expect(shadow > 0.05)
        return between > 0
    }

    /// Waits until the window server shows the words of the captions.
    private func areDrawn(_ captions: NSPanel) async {
        _ = await eventuallyOnMain { (WindowFrameRecorder.capture(CGWindowID(captions.windowNumber)).opaqueBox()?.width ?? 0) > 200 }
    }

    @Test("Captions show above the Dock, never take the keyboard, and let a click through")
    func captions() async throws {
        let screen = try #require(NSScreen.main)
        let presenter = presenter()
        defer { presenter.hide() }
        presenter.setCaptionsEnabled(true)
        let key = NSApp.keyWindow
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, stablePrefix: OverlayTransitionFrameTests.words, revisableTail: "", lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
        let panel = try #require(presenter.captions.panel)
        #expect(panel.isVisible && screen.visibleFrame.contains(panel.frame))
        #expect(NSApp.keyWindow === key && !panel.isKeyWindow)
        await areDrawn(panel)
        let box = try #require(WindowFrameRecorder.capture(CGWindowID(panel.windowNumber)).opaqueBox(), "the words are drawn")
        #expect(box.width > 200)

        // The window a click on the words would go to is not the captions'.
        let below = OverlayClickThroughTests.plainWindow(panel.frame, level: OverlayClickThroughTests.bottomLevel + 1)
        defer { below.orderOut(nil) }
        let words = CGPoint(x: panel.frame.minX + box.midX, y: panel.frame.maxY - box.midY)
        #expect(NSWindow.windowNumber(at: words, belowWindowWithWindowNumber: 0) != panel.windowNumber)

        presenter.show(state: .transcribing)
        presenter.show(state: inserted)
        #expect(await eventuallyOnMain { !panel.isVisible }, "gone with the result")
    }

    @Test("Captions switched off and on in the middle of a dictation fade and come back while the pool keeps its words")
    func captionsSwitched() async throws {
        let presenter = OverlayTransitionFrameTests.makePresenter(live: true)
        defer { presenter.hide() }
        presenter.setCaptionsEnabled(true)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 0))
        let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, stablePrefix: OverlayTransitionFrameTests.words, revisableTail: "", lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
        presenter.hostedEvidenceFlushLiveTranscript()
        let panel = try #require(presenter.captions.panel), pool = try #require(presenter.panel)
        let words = presenter.hostedEvidenceVisibleTranscript()
        #expect(!words.isEmpty && panel.isVisible && pool.isVisible)
        #expect(!panel.frame.intersects(pool.convertToScreen(presenter.view.convert(presenter.hostedEvidenceLayout().pool, to: nil))))

        presenter.setCaptionsEnabled(false)
        #expect(await eventuallyOnMain { !panel.isVisible })
        #expect(presenter.hostedEvidenceVisibleTranscript() == words)
        // On again in the middle of the next fade.
        presenter.setCaptionsEnabled(true)
        presenter.setCaptionsEnabled(false)
        try await Task.sleep(for: .milliseconds(40))
        presenter.setCaptionsEnabled(true)
        try await Task.sleep(for: .milliseconds(400))
        #expect(panel.isVisible && !presenter.hostedEvidenceCaptionLines().isEmpty)
        await areDrawn(panel)
        let box = try #require(WindowFrameRecorder.capture(CGWindowID(panel.windowNumber)).opaqueBox(), "the words are drawn")
        #expect(box.width > 200 && presenter.hostedEvidenceVisibleTranscript() == words)
    }
}
