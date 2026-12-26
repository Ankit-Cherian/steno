import AppKit
import SwiftUI
@testable import Steno
@testable import StenoKit

/// The app's own screens, drawn with the sample day.
@MainActor
enum PictureScreens {
    // MARK: Windows

    enum Window { case today, todayListening, history, insights, settings(SettingsSection) }

    static func window(_ kind: Window, size: CGSize, dark: Bool, color: StenoColor = .forest, scale: CGFloat) async throws -> NSBitmapImageRep {
        let controller = PictureSampleData.controller(dark: dark, color: color)
        let clock = { PictureSampleData.now }
        let view: AnyView
        switch kind {
        case .today, .todayListening:
            if case .todayListening = kind {
                controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
                controller.recordingStartedAt = Date().addingTimeInterval(-14)
                controller.stageIsolatedPreviewRecording(targetApp: PictureSampleData.App.letters.rawValue, words: .init(stable: PictureSampleData.spoken, tail: ""))
            }
            view = AnyView(GroveRenderHarness.window(.today, controller: controller) { GroveTodayView(clock: clock) })
        case .history:
            view = AnyView(GroveRenderHarness.window(.history, controller: controller) {
                GroveHistoryView(initialSelectedEntryID: PictureSampleData.entries[0].id, clock: clock)
            })
        case .insights:
            view = AnyView(GroveRenderHarness.window(.insights, controller: controller) {
                GroveInsightsView(snapshot: PictureSampleData.usage, isLoading: false, loadError: nil, onRetry: nil, now: PictureSampleData.now)
            })
        case .settings(let section):
            let session = SettingsSession(previewDraft: SettingsDraftState(saved: controller.preferences), section: section,
                                          microphone: .preview(devices: SettingsPreviewData.devices, testingAt: nil))
            view = AnyView(SettingsView(session: session).overlay(alignment: .topLeading) { GroveInlineTrafficLights().padding(18) })
        }
        let picture = try await PictureCanvas.picture(of: view, controller: controller, size: size, dark: dark, scale: scale, finish: { view, context in
            tintSwitches(in: view, context, GroveTheme.resolve(color: color, scheme: dark ? .dark : .light, increaseContrast: false).accentColor)
        })
        await controller.teardownAndWait()
        return picture
    }

    /// macOS colors a switch that is on only in the window in front, and these windows never are.
    /// This fills in the track around the knob with the color the app gives it.
    private static func tintSwitches(in root: NSView, _ context: CGContext, _ color: Color) {
        func visit(_ view: NSView) {
            if let control = view as? NSSwitch, control.state == .on {
                var track = control.convert(control.bounds, to: root)
                if root.isFlipped { track.origin.y = root.bounds.height - track.maxY }
                // Measured from the switch macOS draws: 44 × 20 points with a 26 × 16 knob.
                let knob = CGRect(x: track.maxX - 28, y: track.minY + 2, width: 26, height: 16)
                context.addPath(Path(roundedRect: track, cornerRadius: track.height / 2, style: .continuous).cgPath)
                context.addPath(Path(roundedRect: knob, cornerRadius: knob.height / 2, style: .continuous).cgPath)
                context.setFillColor(NSColor(color).cgColor)
                context.fillPath(using: .evenOdd)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
    }

    // MARK: The overlay

    /// A piece of the overlay cut to what it draws, with where its shapes are.
    struct Overlay {
        var picture: NSBitmapImageRep
        /// The pool and the drops beside it, from the picture's top left corner.
        var shapes: [(rect: CGRect, radius: CGFloat)]
        /// The whole overlay without the room around it.
        var body: CGRect

        /// The overlay on nothing, cut to its shapes with a little room around them.
        @MainActor func alone(scale: CGFloat) -> NSBitmapImageRep {
            let room: CGFloat = 4
            let size = CGSize(width: body.width + 2 * room, height: body.height + 2 * room)
            return PictureCanvas.compose(size, scale: scale) {
                $0.place(picture, at: CGPoint(x: room - body.minX, y: room - body.minY))
            }
        }
    }

    static let display = OverlayDisplayDescriptor(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1280, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 1280, height: 772), safeAreaTop: 0)

    private static func presenter(color: StenoColor, words: Bool, captions: Bool) -> WaveformOverlayPresenter {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        presenter.hostedEvidenceSetDisplay(display)
        presenter.setHostedAccessibilityPreferences(OverlayAccessibilityPreferences())
        presenter.color = color
        presenter.setLiveTranscriptEnabled(words)
        presenter.setCaptionsEnabled(captions)
        presenter.setStopAction {}
        presenter.onTryAgain = {}
        return presenter
    }

    private static func say(_ text: String, to presenter: WaveformOverlayPresenter) {
        let session = LiveTranscriptionSession(sessionID: UUID(), controllerGeneration: UUID(), runtimeGeneration: 1, runtimeIdentity: .pending)
        presenter.updateLiveTranscript(LiveTranscriptionSnapshot(
            session: session, stablePrefix: text, lastAcceptedRevision: 1, decodedAudioWatermark: 1_600))
    }

    static func overlay(_ state: OverlayState = .listening(handsFree: true, elapsedSeconds: 14), saying text: String? = nil,
                        size chosen: OverlaySize = OverlaySize(), color: StenoColor = .forest, scale: CGFloat) async throws -> Overlay {
        let presenter = presenter(color: color, words: text != nil, captions: false)
        defer { presenter.hide() }
        presenter.arrangement = OverlayArrangement(size: chosen)
        presenter.show(state: state)
        if let text { say(text, to: presenter) }
        // A voice in the middle of a phrase.
        for index in 0..<45 { presenter.updateInputLevel(0.17 + 0.13 * sin(Float(index) * 0.21)) }
        let layout = presenter.hostedEvidenceLayout()
        let size = presenter.view.bounds.size
        let drops = presenter.view.shownControls.filter { [.time, .stop, .discard].contains($0.style) }.map(\.frame)
        let shapes = [(rect: layout.pool, radius: layout.radius)] + drops.map { (rect: $0, radius: $0.height / 2) }
        let picture = try await PictureCanvas.overlay(presenter.view, size: size, scale: scale)
        var body = shapes.reduce(layout.pool) { $0.union($1.rect) }
        let feather = OverlayMetrics().featherRise
        body = CGRect(x: body.minX, y: body.minY - feather, width: body.width, height: body.height + feather)
        return Overlay(picture: picture, shapes: shapes, body: body)
    }

    static func captions(saying text: String, color: StenoColor = .forest, scale: CGFloat) async throws -> NSBitmapImageRep {
        let presenter = presenter(color: color, words: false, captions: true)
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 14))
        say(text, to: presenter)
        return try await PictureCanvas.overlay(presenter.captions.view, size: presenter.captions.view.bounds.size, scale: scale)
    }

    /// A desktop with Today open and the overlay above it, in the middle of a dictation.
    static func desktop(dark: Bool, scale: CGFloat) async throws -> NSBitmapImageRep {
        let canvas = CGSize(width: 1280, height: 800)
        let overlay = try await overlay(saying: PictureSampleData.spoken, scale: scale)
        let bar = try await PictureCanvas.picture(of: MenuBar(state: .recording), size: CGSize(width: canvas.width, height: 28), dark: dark, scale: scale)
        let today = try await window(.todayListening, size: CGSize(width: 1120, height: 640), dark: dark, scale: scale)
        return PictureCanvas.compose(canvas, scale: scale) { page in
            page.desktop(dark: dark, radius: 20)
            page.menuBar(bar, dark: dark)
            page.window(today, at: CGPoint(x: 80, y: 204), dark: dark)
            page.overlay(overlay, at: CGPoint(x: ((canvas.width - overlay.body.width) / 2).rounded(), y: 40))
        }
    }

    // MARK: The menu bar

    static func menuPanel(scale: CGFloat) async throws -> NSBitmapImageRep {
        let state = GroveMenuState()
        state.reset(snapshot: MenuBarSnapshot(
            entries: Array(PictureSampleData.entries.prefix(4)), pasteShortcut: GlobalShortcut(keyCode: 9, modifiers: [.control, .option]),
            canPasteLast: true, devices: [InputDeviceOption(id: "built-in", name: "MacBook Pro Microphone", isDefault: true)], selectedDeviceID: nil
        ), targetAppName: nil, usesKeyboard: false)
        state.toggle(.earlier)
        let host = NSHostingView(rootView: GroveMenuView(state: state).groveTheme(color: .forest))
        return try await PictureCanvas.picture(of: GroveMenuView(state: state).groveTheme(color: .forest),
                                               size: CGSize(width: GroveMenuView.width, height: host.fittingSize.height.rounded(.up)), dark: true, scale: scale)
    }

    /// A menu bar with only Steno's icon and the time in it.
    struct MenuBar: View {
        var state: MenuBarIconState = .idle
        var isPressed = false

        var body: some View {
            HStack(spacing: 12) {
                Spacer()
                Image(nsImage: MenuBarIcon.image(for: state, frame: 2))
                    .renderingMode(.template)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(isPressed ? 0.14 : 0)))
                Text(PictureSampleData.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + "  "
                     + PictureSampleData.now.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: The share picture

    struct ShareTitle: View {
        var body: some View {
            VStack(spacing: 0) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 72, height: 72)
                Text("Steno").font(.system(size: 36, weight: .semibold))
                Text("Speak, and it’s typed. All on your Mac.").font(.system(size: 18))
            }
            .foregroundStyle(Color(red: 0.05, green: 0.16, blue: 0.13))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension PictureCanvas.Page {
    /// Puts the overlay with its pool, drops and feather at `origin`, and the shadow it has on screen.
    @MainActor
    func overlay(_ overlay: PictureScreens.Overlay, at origin: CGPoint) {
        let corner = CGPoint(x: origin.x - overlay.body.minX, y: origin.y - overlay.body.minY)
        for shape in overlay.shapes {
            shadow(shape.rect.offsetBy(dx: corner.x, dy: corner.y), radius: shape.radius, blur: 18, down: 4, opacity: 0.32)
        }
        place(overlay.picture, at: corner)
    }

    /// The menu bar's strip with Steno's icon and the time.
    @MainActor
    func menuBar(_ bar: NSBitmapImageRep, dark: Bool) {
        context.setFillColor(dark ? CGColor(gray: 0, alpha: 0.3) : CGColor(gray: 1, alpha: 0.45))
        context.fill(flipped(CGRect(origin: .zero, size: bar.size)))
        place(bar, at: .zero)
    }
}
