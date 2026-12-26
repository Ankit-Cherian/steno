#if os(macOS) && DEBUG
import AppKit

enum WaveformOverlayHostedEvidenceEvent: Equatable {
    case listeningPresented(elapsedMilliseconds: Double)
    case previewAccepted(queueDepth: Int, totalCoalesced: UInt64)
    case previewRendered(
        mainActorWorkMilliseconds: Double, renderStartedMonotonicMilliseconds: Double, sessionID: UUID, revision: UInt64?
    )
    case previewCleared
}

/// What tests set, and what they read back. Debug builds only.
extension WaveformOverlayPresenter {
    struct Testing {
        var handler: ((WaveformOverlayHostedEvidenceEvent) -> Void)?
        /// Hears when the window appears, starts to fade and leaves.
        var trace: ((String) -> Void)?
        var accessibility: OverlayAccessibilityPreferences?
        var displays: [OverlayDisplayDescriptor]?
        /// Draws without a window on screen, and without motion or sound.
        var isOffscreen = false
        var shown: [OverlayState] = []
        var offeredWords: [String?] = []
    }

    func setHostedEvidenceHandler(_ handler: ((WaveformOverlayHostedEvidenceEvent) -> Void)?) { testing.handler = handler }

    func setHostedTraceHandler(_ handler: ((String) -> Void)?) { testing.trace = handler }

    func setHostedAccessibilityPreferences(_ preferences: OverlayAccessibilityPreferences?) {
        testing.accessibility = preferences
        restyle()
    }

    func hostedEvidencePrepareOffscreen() {
        testing.isOffscreen = true
        announcer.isSilent = true
    }

    func hostedEvidenceSetDisplay(_ display: OverlayDisplayDescriptor?) { testing.displays = display.map { [$0] } }
    func hostedEvidenceSetDisplays(_ displays: [OverlayDisplayDescriptor]) { testing.displays = displays }
    func hostedEvidenceDisplaysChanged() { moveToCurrentDisplay() }
    func hostedEvidenceDisplay() -> OverlayDisplayDescriptor? { display }

    // What was asked for.
    func hostedEvidenceShownStates() -> [OverlayState] { testing.shown }
    func hostedEvidenceRequestedStates() -> [OverlayState] { testing.shown }
    func hostedEvidenceRequestedWords() -> [String?] { testing.offeredWords }
    func hostedEvidenceAnnouncementLog() -> [String] { announcer.log }

    // What shows.
    func hostedEvidenceIsVisible() -> Bool { !isHidden }
    func hostedEvidencePresentation() -> OverlayPresentation? { presentation }
    func hostedEvidenceContent() -> PoolContent? { view.content }
    func hostedEvidenceLayout() -> PoolLayout { view.placement }
    func hostedEvidencePanelSize() -> CGSize { panel?.frame.size ?? .zero }
    func hostedEvidenceWindowFrame() -> CGRect? { panel?.frame }
    func hostedEvidenceWindowNumber() -> Int? { panel?.windowNumber }
    func hostedEvidenceWindowLevel() -> NSWindow.Level? { panel?.level }
    func hostedEvidenceCollectionBehavior() -> NSWindow.CollectionBehavior? { panel?.collectionBehavior }
    func hostedEvidenceWindowCanBecomeKey() -> Bool? { panel?.canBecomeKey }
    func hostedEvidenceIsAnimating() -> Bool { view.inkIsMoving }
    func hostedEvidenceVisibleTranscript() -> String { view.words.isHidden ? "" : view.words.shownLines.joined(separator: "\n") }
    func hostedEvidenceFlushLiveTranscript() { feed.flush() }

    func hostedEvidenceCaptionLines() -> [String] { captions.isShown ? captions.view.shownLines : [] }
    func hostedEvidenceCaptionsFrame() -> CGRect? { captions.frame }

    /// Every word on screen or read by VoiceOver.
    func hostedEvidenceUserFacingStrings() -> [String] {
        guard !isHidden else { return [] }
        return view.fieldTexts + [view.timeText].compactMap { $0 } + view.shownControls.map(\.title).filter { !$0.isEmpty }
            + [presentation?.label, hostedEvidenceVisibleTranscript()].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// No dictated word is kept anywhere in the overlay.
    func hostedEvidenceTextSurfacesAreEmpty() -> Bool {
        view.words.isEmpty && captions.view.isEmpty && (view.words.accessibilityValue() as? String ?? "").isEmpty && !hostedEvidenceHoldsInsertedWords()
    }

    func hostedEvidenceInsertDetail() -> String? { view.content?.detail }
    func hostedEvidenceHoldsInsertedWords() -> Bool { insertedLine != nil || view.content?.detail != nil }

    // Buttons.
    func hostedEvidenceStopIsAvailable() -> Bool { !isHidden && !view.stop.isHidden && view.stop.isEnabled }
    func hostedEvidenceCancelIsAvailable() -> Bool { !isHidden && !view.discard.isHidden && view.discard.isEnabled }
    func hostedEvidenceActionTitle() -> String? { view.action.isHidden ? nil : view.action.title }
    func hostedEvidencePressStop() { view.stop.performClick(nil) }
    func hostedEvidencePressCancel() { view.discard.performClick(nil) }
    func hostedEvidencePressAction() { view.action.performClick(nil) }
    func hostedEvidenceDiscardHelp() -> (toolTip: String?, help: String?) {
        (view.discard.toolTip, view.discard.accessibilityHelp())
    }
    func hostedEvidenceControlScreenFrames() -> [CGRect] {
        guard let panel else { return [] }
        return view.shownControls.filter(\.style.isButton).map { panel.convertToScreen($0.convert($0.bounds, to: nil)) }
    }

    // Time.
    func hostedEvidencePointer(inside: Bool) { pointerChanged(inside: inside) }
    func hostedEvidenceFireResultTimer() { resultTimerFired() }
    func hostedEvidenceFinishPresentation() { fadeOut() }

    // MARK: Pictures

    func hostedEvidenceRenderCurrentPNG(backdrop: NSColor? = nil, scale: CGFloat? = nil) -> Data? {
        let scale = scale ?? 2
        let size = view.bounds.size
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        guard size.width > 0, let layer = view.layer,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        context.scaleBy(x: scale, y: scale)
        if let backdrop {
            context.setFillColor(backdrop.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
        }
        if layer.contentsAreFlipped() {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        layer.render(in: context)
        return bitmap.representation(using: .png, properties: [:])
    }
}
#endif
