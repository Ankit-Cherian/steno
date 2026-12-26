import AppKit
import Testing
@testable import Steno
@testable import StenoKit

/// Renders the recording overlay for every state, in all five colors, over a light and a dark
/// desktop, and in each accessibility setting. Output goes to `STENO_UI_RENDER_OUTPUT/overlay`:
/// one contact sheet per look. The states are drawn offscreen, as still frames.
@Suite("Overlay renders for every state", .serialized)
@MainActor
struct OverlayRenderingTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        let state: OverlayState
        var live = false
        var spoken = ""
        var limitSeconds: Int?
        var previewStopped = false
        var after: OverlayState?
        /// The first line of the inserted words, as the controller offers it.
        var words: String?
        var arrived = false
        var testDescription: String { name }
    }

    struct Look: Sendable, CustomTestStringConvertible {
        var color: StenoColor
        var dark = false
        var name = "standard"
        var preferences = OverlayAccessibilityPreferences()
        var display = OverlayRenderingTests.display
        var testDescription: String { "\(color.rawValue)-\(dark ? "dark" : "light")-\(name)" }
    }

    nonisolated static let longText = "The parties agree that the closing date will move from September 18 to September 25, and that the escrow instructions will be updated to reflect the new date. Please keep the exact wording of section four, and do not change the meaning of the indemnity clause. Send the revised draft to both counsel before Thursday so there is time for review, and note that the signature pages can be exchanged electronically. "

    static let cases: [Case] = {
        let long = OverlayState.listening(handsFree: true, elapsedSeconds: 271)
        func done(_ method: InsertionMethodKind, words: Bool = true) -> OverlayState {
            .result(.inserted(appName: method == .pasted ? "Terminal" : "Mail", method: method), showsWords: words)
        }
        return [
            Case(name: "Holding Option", state: .listening(handsFree: false, elapsedSeconds: 3)),
            Case(name: "Holding past 10 s", state: .listening(handsFree: false, elapsedSeconds: 14)),
            Case(name: "Hands-free", state: .listening(handsFree: true, elapsedSeconds: 130)),
            Case(name: "Last minute", state: .listening(handsFree: true, elapsedSeconds: 1_758), limitSeconds: 1_800),
            Case(name: "Live words: waiting", state: .listening(handsFree: true, elapsedSeconds: 9), live: true),
            Case(name: "Live words", state: .listening(handsFree: true, elapsedSeconds: 9), live: true,
                 spoken: "Move the planning meeting from Thursday to Friday. Send the updated agenda before lunch so every"),
            Case(name: "Live words: long", state: long, live: true, spoken: longText + "The second set of originals will follow"),
            Case(name: "Live words, last minute", state: .listening(handsFree: true, elapsedSeconds: 1_758), live: true,
                 spoken: longText, limitSeconds: 1_800),
            Case(name: "Live words: Hebrew", state: long, live: true, spoken: WindowSampleData.hebrew),
            Case(name: "Preview stopped", state: .listening(handsFree: true, elapsedSeconds: 72), live: true, previewStopped: true),
            Case(name: "Transcribing", state: long, after: .transcribing),
            Case(name: "Inserted, briefly", state: done(.accessibility, words: false)),
            Case(name: "Inserted", state: done(.accessibility)),
            Case(name: "Inserted with words", state: done(.accessibility),
                 words: "Move the planning meeting from Thursday to Friday and send the updated agenda before lunch"),
            Case(name: "Typed, not confirmed", state: done(.typed)),
            Case(name: "Paste sent", state: done(.pasted), words: "git log --oneline --since=yesterday"),
            Case(name: "Typed, seen in the field", state: done(.typed), arrived: true),
            Case(name: "Copied: password field", state: .result(.copied(.secureField), showsWords: true)),
            Case(name: "Copied: app changed", state: .result(.copied(.appChanged), showsWords: true)),
            Case(name: "No speech", state: .noSpeechDetected),
            Case(name: "Discarded, with Undo", state: .discarded(undoUntil: .distantFuture)),
            Case(name: "Couldn’t insert", state: .result(.failed(savedInHistory: true), showsWords: true)),
            Case(name: "Not pasted", state: .result(.notPasted, showsWords: true)),
            Case(name: "Unconfirmed", state: .result(.unconfirmed, showsWords: true)),
            Case(name: "Microphone off", state: .result(.microphoneAccessOff, showsWords: true)),
            Case(name: "Microphone disconnected", state: .result(.microphoneDisconnected(insertedPartial: true), showsWords: true)),
            Case(name: "Couldn’t transcribe", state: .result(.transcriptionFailed(recordingKept: true), showsWords: true)),
            Case(name: "Model missing", state: .result(.speechModelMissing, showsWords: true)),
            Case(name: "Shortcut unavailable", state: .result(.shortcutsUnavailable, showsWords: true)),
            Case(name: "Still finishing", state: .busy(.stillFinishing)),
            Case(name: "Starting microphone", state: .busy(.microphoneStarting)),
            Case(name: "Microphone was not on", state: .failure(message: DictationController.microphoneWasNotOn)),
            Case(name: "Microphone didn’t turn on", state: .failure(message: DictationController.microphoneNotResponding)),
        ]
    }()

    /// A 16-inch MacBook Pro at its default scaled resolution: a 185 x 32 camera, a 33 pt menu bar.
    nonisolated static let display = OverlayDisplayDescriptor(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visibleFrame: CGRect(x: 0, y: 56, width: 1728, height: 1028), safeAreaTop: 32
    )
    /// The same display with the menu bar hidden: only the camera's strip is left to clear.
    nonisolated static let displayWithoutMenuBar = OverlayDisplayDescriptor(
        id: 1, frame: display.frame, visibleFrame: CGRect(x: 0, y: 56, width: 1728, height: 1061), safeAreaTop: 32
    )
    nonisolated static let smallDisplay = OverlayDisplayDescriptor(
        id: 2, frame: CGRect(x: 0, y: 0, width: 1024, height: 640),
        visibleFrame: CGRect(x: 0, y: 0, width: 1024, height: 616), safeAreaTop: 0
    )

    nonisolated static let looks: [Look] = StenoColor.allCases.flatMap { color in
        [false, true].flatMap { dark in
            [Look(color: color, dark: dark), Look(color: color, dark: dark, name: "contrast", preferences: .init(increaseContrast: true))]
        }
    } + [
        Look(color: .midnight, name: "opaque", preferences: .init(reduceTransparency: true)),
        Look(color: .plum, dark: true, name: "less-motion", preferences: .init(reduceMotion: true)),
        Look(color: .forest, name: "large-text", preferences: .init(preferredBodyPointSize: 20)),
        Look(color: .garnet, dark: true, name: "large-text-small-display", preferences: .init(preferredBodyPointSize: 20), display: smallDisplay),
        Look(color: .forest, name: "menu-bar-hidden", display: displayWithoutMenuBar),
    ]

    @Test("Every state fits its window, clears the camera and is drawn in its color", arguments: looks)
    func everyState(look: Look) throws {
        var pictures: [(String, NSBitmapImageRep)] = []
        for item in Self.cases {
            let presenter = makePresenter(look, live: item.live)
            show(item, on: presenter)
            defer { presenter.hide() }
            let layout = presenter.hostedEvidenceLayout()
            let label = "\(item.name), \(look)"
            let panel = try #require(presenter.hostedEvidenceWindowFrame())
            let pieces = layout.frames.values.reduce(layout.pool) { $0.union($1) }
            let metrics = OverlayMetrics(preferredBodyPointSize: look.preferences.preferredBodyPointSize)
            let surface = panel.maxY - PoolLayout.rest(in: layout.panelSize, metrics: metrics).top
            #expect(surface + metrics.featherRise == look.display.clearTop - PoolLayout.topGap, "\(label)")
            #expect(CGRect(origin: .zero, size: layout.panelSize).contains(pieces), "\(label)")

            let png = try #require(presenter.hostedEvidenceRenderCurrentPNG())
            let rep = try #require(NSBitmapImageRep(data: png))
            #expect(rep.colorAt(x: 1, y: 1)?.alphaComponent == 0, "clicks pass through the corner: \(label)")
            let ink = try #require(rep.colorAt(x: Int(layout.pool.minX + 9) * 2, y: Int(layout.pool.midY) * 2)?.usingColorSpace(.sRGB))
            #expect(ink.alphaComponent > 0.9 && ink.brightnessComponent < 0.4, "\(label)")
            if presenter.hostedEvidenceContent()?.isNotice == true {
                #expect(ink.saturationComponent < 0.12, "a notice is gray in every color: \(label)")
            }
            pictures.append((item.name, try #require(compose(rep, panel: panel, look: look))))
            expectPiecesOnScreen(presenter, look.display, label)
        }
        try write(pictures, look: look)
    }

    @Test("With Increase Contrast, the transcribing drop has the outline every other piece has", arguments: StenoColor.allCases)
    func dropHasOutline(color: StenoColor) throws {
        func rim(_ contrast: Bool) throws -> CGFloat {
            let presenter = makePresenter(Look(color: color, dark: true, preferences: .init(increaseContrast: contrast)), live: false)
            defer { presenter.hide() }
            presenter.show(state: .transcribing)
            let drop = presenter.hostedEvidenceLayout().pool
            let png = try #require(presenter.hostedEvidenceRenderCurrentPNG())
            let rep = try #require(NSBitmapImageRep(data: png))
            // Across the drop's left edge, at its middle.
            let edge = Int(drop.minX * 2), row = Int(drop.midY) * 2
            let levels: [CGFloat] = (edge - 2...edge + 6).compactMap { (column: Int) -> CGFloat? in
                guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else { return nil }
                return color.brightnessComponent * color.alphaComponent
            }
            return levels.max() ?? 0
        }
        #expect(try rim(true) > 0.5)
        #expect(try rim(false) < 0.5)
    }

    @Test("An app without an icon leaves no gap before its name")
    func noIconNoGap() {
        func layout(_ icon: NSImage?) -> PoolLayout {
            let presenter = makePresenter(Look(color: .forest), live: false)
            defer { presenter.hide() }
            presenter.appIconProvider = { _ in icon }
            presenter.show(state: .result(.inserted(appName: "Mail", method: .accessibility), showsWords: true))
            return presenter.hostedEvidenceLayout()
        }
        let with = layout(NSImage(size: NSSize(width: 32, height: 32))), without = layout(nil)
        #expect(with.frames[.appIcon] != nil && without.frames[.appIcon] == nil)
        #expect(without.pool.width < with.pool.width)
    }

    // MARK: - Helpers

    private func makePresenter(_ look: Look, live: Bool) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.hostedEvidenceSetDisplay(look.display)
        presenter.color = look.color
        presenter.updateAppearance(NSAppearance(named: look.dark ? .darkAqua : .aqua))
        presenter.setHostedAccessibilityPreferences(look.preferences)
        presenter.setLiveTranscriptEnabled(live)
        presenter.setStopAction {}
        presenter.onCopyResult = {}
        presenter.onUndoDiscard = {}
        presenter.onTryAgain = {}
        presenter.onOpenSettings = { _ in }
        return presenter
    }

    private func show(_ item: Case, on presenter: WaveformOverlayPresenter) {
        presenter.show(state: item.state, insertedWords: item.words, caret: item.arrived ? CGRect(x: 1, y: 1, width: 0, height: 17) : nil)
        if let limit = item.limitSeconds { presenter.showRecordingLimitWarning(limitSeconds: limit) }
        if !item.spoken.isEmpty {
            let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
            presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
                session: session, stablePrefix: item.spoken, lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
        }
        if item.previewStopped { presenter.showLiveTranscriptUnavailable() }
        if let after = item.after { presenter.show(state: after) }
        for index in 0..<45 {
            let wave: Float = sin(Float(index) * 0.4)
            presenter.updateInputLevel(0.35 * abs(wave))
        }
    }

    /// The overlay where it sits on a stand-in desktop, with its menu bar and camera.
    private func compose(_ overlay: NSBitmapImageRep, panel: CGRect, look: Look) -> NSBitmapImageRep? {
        let size = CGSize(width: panel.width, height: look.display.frame.maxY - panel.minY)
        return draw(size) {
            (look.dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            let bar = look.display.frame.maxY - look.display.visibleFrame.maxY
            (look.dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.88, alpha: 1)).setFill()
            NSRect(x: 0, y: size.height - bar, width: size.width, height: bar).fill()
            if look.display.safeAreaTop > 0 {
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: size.width / 2 - 92, y: size.height - 32, width: 185, height: 50), xRadius: 9, yRadius: 9).fill()
            }
            overlay.draw(in: NSRect(origin: .zero, size: panel.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
    }

    private func write(_ pictures: [(String, NSBitmapImageRep)], look: Look) throws {
        let cell = try #require(pictures.first).1.size
        let columns = 3, rows = (pictures.count + columns - 1) / columns, caption: CGFloat = 20
        let size = CGSize(width: cell.width * CGFloat(columns), height: (cell.height + caption) * CGFloat(rows))
        let sheet = try #require(draw(size) {
            (look.dark ? NSColor.black : NSColor.white).setFill()
            NSRect(origin: .zero, size: size).fill()
            for (index, (name, picture)) in pictures.enumerated() {
                let column = CGFloat(index % columns), row = CGFloat(index / columns + 1), tall: CGFloat = cell.height + caption
                let x: CGFloat = column * cell.width, y: CGFloat = size.height - row * tall
                picture.draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
                (name as NSString).draw(at: NSPoint(x: x + 8, y: y + cell.height + 3), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: look.dark ? NSColor.white : .black,
                ])
            }
        })
        let root = ProcessInfo.processInfo.environment["STENO_UI_RENDER_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("StenoUIRendering", isDirectory: true)
        let directory = root.appendingPathComponent("overlay", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #require(sheet.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(look.testDescription).png"))
    }

    private func draw(_ size: CGSize, _ body: () -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        body()
        return rep
    }
}
