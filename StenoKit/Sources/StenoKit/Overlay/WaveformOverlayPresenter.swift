#if os(macOS)
import AppKit
import QuartzCore

/// The recording overlay: a pool of ink with the feather standing in it, under the menu bar unless
/// someone moved it.
///
/// This type decides what shows, for how long, and on which display. `PoolContent` and
/// `PoolLayout` say what that looks like, `OverlayMover` where, and `PoolView` draws it. The panel is
/// made once, never becomes key and passes clicks through everywhere except its pieces.
@MainActor
public final class WaveformOverlayPresenter: OverlayPresenter {
    public var onUndoDiscard: (() -> Void)?
    public var onTryAgain: (() -> Void)?
    public var onCopyResult: (() -> Void)?
    /// Opens the settings that fix a problem result, such as the Microphone privacy pane.
    public var onOpenSettings: ((OverlayResult) -> Void)?
    private var stopAction: (() -> Void)?
    private var cancelAction: (() -> Void)?

    /// The color the overlay is drawn in. A change shows at once.
    public var color = StenoColor.forest {
        didSet { if color != oldValue { restyle() } }
    }

    // What draws.
    private(set) var panel: OverlayPanel?
    let view = PoolView(frame: .zero)
    let mover = OverlayMover()
    let drop = FallingDrop()
    let feed = OverlayLiveFeed()
    let captions = Captions()
    let announcer = OverlayAnnouncer()
    private var windowAppearance: NSAppearance?

    // Where it goes.
    private(set) var display: OverlayDisplayDescriptor?
    /// The one with the front app. Captions stay there wherever the overlay was dragged.
    private var frontDisplay: OverlayDisplayDescriptor?
    /// The point the next recording's display is chosen by, until the overlay hides.
    private var pinnedPoint: CGPoint?
    private(set) var targetPoint: CGPoint?

    // What shows.
    private(set) var state: OverlayState?
    private(set) var presentation: OverlayPresentation?
    private var result: OverlayResult?
    /// The first line of the inserted words, while a result that may show them is up.
    private(set) var insertedLine: String?
    /// The text cursor showed that the words are in the field.
    private var arrived = false
    private(set) var isHidden = true
    private(set) var isFadingOut = false
    /// Looks for where the words landed, while the drop is still gathered.
    private var landingCheck: Task<Void, Never>?
    private var landingLimit: Timer?
    /// Moves on with every change, so a timer never overwrites something newer.
    private var generation: UInt64 = 0
    /// What a notice gives way to when its time is up. `nil` inside means it hides.
    private var underNotice: (presentation: OverlayPresentation, timer: OverlayResultTimer)?

    /// Waiting for the microphone: the overlay is up, and becomes the pool once a recording starts.
    private var isStarting: Bool { state == .busy(.microphoneStarting) }

    // The recording.
    private(set) var isListening = false
    private var isHandsFree = false
    private var showsWordsInPool = true
    private var captionsEnabled = false
    /// Whether this recording's live words show as captions. Can change while it goes on.
    private var showsCaptions = false
    /// Whether this recording's live words go in the pool. Fixed when it begins, and separate from
    /// captions.
    private var poolHoldsWords = true
    private var startedAt: Date?
    /// Set once the recording nears its limit: the time then counts down.
    private var limitSeconds: Int?
    /// Lines the pool has grown to. It never shrinks while listening.
    private var grownLines = 1
    /// The drops the recording began with: the pool stays where they put it.
    private var startContent: PoolContent?

    // Time.
    private var elapsedTimer: Timer?
    private var resultTimer = OverlayResultTimer()
    private var resultTimerTask: Timer?
    /// Finds the icon of the app a result went to; replaceable in tests.
    var appIconProvider: (String) -> NSImage? = AppIcons.icon(named:)
    /// Monotonic seconds; replaceable in tests.
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var displayChange: Task<Void, Never>?

    #if DEBUG
    var testing = Testing()
    #endif

    public init(observeAccessibilityChanges: Bool = true) {
        feed.deliver = { [weak self] in self?.showWords($0) }
        view.pointerChanged = { [weak self] inside in self?.pointerChanged(inside: inside) }
        view.stop.pressAction = { [weak self] in self?.pressStop() }
        view.discard.pressAction = { [weak self] in self?.pressDiscard() }
        view.action.pressAction = { [weak self] in self?.pressAction() }
        view.fold.pressAction = { [weak self] in self?.move(.fold) }
        view.pressed = { [weak self] in self?.pressed(at: $0, edge: $1) }
        view.dragged = { [weak self] in self?.mover.dragged(to: $0) }
        view.released = { [weak self] in self?.released(clicks: $0) }
        view.moveAsked = { [weak self] in self?.move($0) }
        view.offersSize = { [weak self] in ($0 == .larger ? self?.mover.size.larger : self?.mover.size.smaller) != nil }
        mover.redraw = { [weak self] in self?.draw(moving: $0) }
        mover.displays = { [weak self] in self?.displays ?? [] }
        mover.crossed = { [weak self] in
            self?.display = $0
            self?.draw(moving: false)
        }
        mover.arrived = { [weak self] in self?.view.checkPointer() }
        mover.animates = { [weak self] in self.map { !$0.isOffscreen && !$0.accessibility.reduceMotion } ?? false }
        setEscapeDiscards(false)
        guard observeAccessibilityChanges else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) { $0.restyle() }
        // Where the overlay goes is decided again when the displays change and after sleep.
        observe(.default, NSApplication.didChangeScreenParametersNotification) { $0.displaysChanged() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.displaysChanged() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysChanged() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, of object: AnyObject? = nil, _ act: @escaping @MainActor (WaveformOverlayPresenter) -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }
        observers.append((center, token))
    }

    isolated deinit {
        elapsedTimer?.invalidate()
        resultTimerTask?.invalidate()
        displayChange?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
    }

    // MARK: - Settings

    public func prepareWindow() { ensurePanel() }

    public func setStopAction(_ action: (() -> Void)?) {
        stopAction = action
        if isListening { draw(moving: false) }
    }

    public func setCancelAction(_ action: (() -> Void)?) { cancelAction = action }

    /// Follows the app's explicit appearance; nil follows the system's. The ink itself looks the
    /// same in light and dark.
    public func updateAppearance(_ appearance: NSAppearance?) {
        windowAppearance = appearance
        panel?.appearance = appearance
    }

    /// Shows the live words in the overlay. Takes effect at the next recording.
    public func setLiveTranscriptEnabled(_ isEnabled: Bool) {
        showsWordsInPool = isEnabled
        feed.setEnabled(showsWordsInPool || captionsEnabled)
    }

    /// Shows the live words large at the bottom of the screen, whether or not the overlay shows them
    /// too. A recording that has live words gains or loses its captions at once; one that began
    /// without any gets them next time.
    public func setCaptionsEnabled(_ isEnabled: Bool) {
        captionsEnabled = isEnabled
        feed.setEnabled(showsWordsInPool || captionsEnabled)
        guard isEnabled != showsCaptions else { return }
        if !isEnabled {
            showsCaptions = false
            captions.hide(fading: !isOffscreen)
        } else if isListening, feed.isShowing {
            showsCaptions = true
            placeCaptions()
            captions.show(feed.isUnavailable ? LiveTranscriptWords(recent: noWordsLine) : feed.words, offscreen: isOffscreen)
        }
    }

    /// Where someone put the overlay and how large they made it.
    public var arrangement: OverlayArrangement {
        get { mover.arrangement }
        set {
            mover.take(newValue)
            moveToCurrentDisplay()
        }
    }

    /// Someone moved the overlay, put it back or made it another size.
    public var onArrangementChanged: ((OverlayArrangement) -> Void)? {
        get { mover.arrangementChanged }
        set { mover.arrangementChanged = newValue }
    }

    private func placeCaptions() {
        guard showsCaptions, let frontDisplay else { return }
        captions.place(on: frontDisplay, color: color, preferences: accessibility)
    }

    public func pinNextSessionToDisplay(containing targetPoint: CGPoint?) {
        if !isListening, !isStarting { pinnedPoint = targetPoint }
    }

    /// Whether Escape discards the recording now, which the × says in its tooltip and to VoiceOver.
    public func setEscapeDiscards(_ discards: Bool) {
        view.discard.toolTip = discards ? "Discard (Esc)" : "Discard"
        view.discard.setAccessibilityHelp(discards ? "You can also press Escape to discard." : nil)
    }

    // MARK: - Recording

    /// 0 to 1, already smoothed by the meter. Writes layers only.
    public func updateInputLevel(_ level: Float) {
        if isListening { view.setLevel(level, now: clock()) }
    }

    public func updateLiveTranscript(_ snapshot: LiveTranscriptionSnapshot) {
        let accepted = feed.receive(snapshot)
        #if DEBUG
        if accepted { testing.handler?(.previewAccepted(queueDepth: feed.hasPending ? 1 : 0, totalCoalesced: feed.coalescedCount)) }
        #else
        _ = accepted
        #endif
    }

    public func showLiveTranscriptUnavailable(_ reason: LiveTranscriptUnavailableReason = .streamFailed) {
        guard feed.markUnavailable() else { return }
        noWordsLine = reason == .passwordField ? "Password field. Words stay hidden." : "Live preview stopped. Still recording."
        if showsCaptions {
            captions.view.clear()
            captions.show(LiveTranscriptWords(recent: noWordsLine), offscreen: isOffscreen)
        }
        guard poolHoldsWords else { return }
        view.words.clear()
        grownLines = 1
        draw(moving: true)
    }

    private func showWords(_ snapshot: LiveTranscriptionSnapshot) {
        guard isListening, feed.isShowing, !feed.isUnavailable else { return }
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        defer {
            testing.handler?(.previewRendered(
                mainActorWorkMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1_000,
                renderStartedMonotonicMilliseconds: started * 1_000,
                sessionID: snapshot.session.sessionID, revision: snapshot.lastAcceptedRevision
            ))
        }
        #endif
        if showsCaptions { captions.show(snapshot.words, offscreen: isOffscreen) }
        guard poolHoldsWords else { return }
        let wasEmpty = view.words.isEmpty
        view.words.show(snapshot.words)
        guard !mover.size.isMini else { return }
        let lines = view.words.visibleLines
        if lines > grownLines || wasEmpty {
            grownLines = max(grownLines, lines)
            draw(moving: true)
        }
    }

    /// The recording stops by itself at `limitSeconds`: the time becomes a countdown.
    public func showRecordingLimitWarning(limitSeconds: Int) {
        guard isListening, self.limitSeconds == nil else { return }
        self.limitSeconds = limitSeconds
        refreshListening(moving: false)
        scheduleElapsedTimer()
        announcer.say("Recording stops in one minute", priority: .high)
    }

    // MARK: - Showing

    public func show(state: OverlayState) { show(state: state, insertedWords: nil) }

    public func show(state: OverlayState, insertedWords: String?) {
        show(state: state, insertedWords: insertedWords, caret: nil)
    }

    /// Shows an insertion once `landing` says where the words went, which takes up to 150 ms and
    /// holds up nothing else: the words are already in. When the text cursor shows that they
    /// arrived, the gathered drop falls to it. Otherwise nothing falls.
    public func show(state: OverlayState, insertedWords: String?, landing: InsertionLanding?) {
        guard let landing, case .result(.inserted, _) = state, canFall else { return show(state: state, insertedWords: insertedWords) }
        generation &+= 1
        let current = generation
        endLandingCheck()
        landingCheck = Task { [weak self] in
            let caret = await landing.caret()
            guard let self, self.generation == current else { return }
            self.show(state: state, insertedWords: insertedWords, caret: caret)
        }
        // An app that doesn't answer holds that question open, but not the result.
        landingLimit = after(Self.landingPatience) {
            if $0.generation == current { $0.show(state: state, insertedWords: insertedWords, caret: nil) }
        }
    }

    /// Only a gathered drop can fall, and nothing falls when motion is reduced.
    private var canFall: Bool { dropStart != nil && !accessibility.reduceMotion && !isOffscreen }

    private static let landingPatience: TimeInterval = 0.18

    private func endLandingCheck() {
        landingLimit?.invalidate()
        landingLimit = nil
        landingCheck?.cancel()
        landingCheck = nil
    }

    /// - Parameter caret: the text cursor on screen, when it shows that the words arrived.
    func show(state newState: OverlayState, insertedWords: String?, caret: CGRect?) {
        #if DEBUG
        testing.shown.append(newState)
        testing.offeredWords.append(insertedWords)
        let started = ProcessInfo.processInfo.systemUptime
        #endif
        let wasStarting = isStarting
        if case .listening = newState, !isListening, !isHidden, state != .transcribing, !wasStarting {
            // A recording that starts over a result starts from nothing, as over a hidden overlay.
            let point = pinnedPoint
            hide()
            pinnedPoint = point
        }
        endLandingCheck()
        ensurePanel()
        resolveDisplay(startsSession: {
            switch newState {
            case .listening: !isListening && !wasStarting
            case .busy(.microphoneStarting): !wasStarting
            default: false
            }
        }())

        if case .listening(let handsFree, _) = newState, isListening {
            isHandsFree = handsFree
            state = newState
            refreshListening(moving: true)
            scheduleElapsedTimer()
            present()
            return
        }

        let previous = presentation
        let wasShowing = !isHidden && !isFadingOut
        generation &+= 1
        cancelFadeOut()
        cancelResultTimer()
        drop.stop()
        isHidden = false

        if newState == .busy(.microphoneStarting) {
            showStarting(moving: wasShowing)
        } else if case .busy = newState {
            showNotice(.make(for: newState), over: wasShowing ? previous : nil)
        } else if case .listening(let handsFree, let elapsedSeconds) = newState {
            beginListening(handsFree: handsFree, elapsedSeconds: elapsedSeconds)
            state = newState
            presentation = .make(for: newState)
            draw(moving: wasStarting && wasShowing)
            scheduleElapsedTimer()
            announcer.once(.sessionStarted, presentation?.announcement ?? "Listening")
        } else {
            if case .discarded = state, newState == .transcribing {
                // Undo brought the recording back, so how it ends is still to be said.
                announcer.beginSession()
            }
            let start = dropStart
            endListening()
            if newState != .transcribing { captions.hide(fading: !isOffscreen) }
            underNotice = nil
            state = newState
            result = if case .result(let result, _) = newState { result } else { nil }
            insertedLine = PoolContent.insertedLine(for: newState, offered: insertedWords)
            let next = OverlayPresentation.make(for: newState)
            presentation = next
            arrived = caret != nil
            if let start, let caret, fall(from: start, to: caret), next.isBrief {
                view.release()
            } else {
                draw(moving: wasShowing)
            }
            announcer.say(newState, next)
            startResultTimer(for: next)
        }
        present()
        #if DEBUG
        if case .listening = newState { testing.handler?(.listeningPresented(elapsedMilliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1_000)) }
        #endif
    }

    /// Says how a dictation ended without showing anything, when the overlay is set to show nothing.
    public func announce(result: OverlayResult) {
        announcer.say(OverlayPresentation.make(for: .result(result, showsWords: true)).announcement)
    }

    /// The controller has nothing more to show for a dictation. A timed result keeps its own time,
    /// and stays while the pointer rests on it; anything else hides now.
    public func finishResultPresentation() {
        if landingCheck != nil { return }
        if !isHidden, presentation?.isTimed == true, resultTimer.isRunning || isFadingOut { return }
        hide()
    }

    public func hide() {
        generation &+= 1
        if isListening || isStarting { announcer.once(.cancelled, "Steno dictation canceled") }
        endLandingCheck()
        endListening()
        captions.hide(fading: false)
        cancelResultTimer()
        drop.stop()
        mover.leave()
        isFadingOut = false
        isHidden = true
        underNotice = nil
        state = nil
        presentation = nil
        result = nil
        insertedLine = nil
        arrived = false
        pinnedPoint = nil
        announcer.endPresentation()
        view.rest()
        panel?.orderOut(nil)
        #if DEBUG
        testing.trace?("orderOut")
        #endif
        // Only once off screen: a faded panel made opaque while still up shows its last state again.
        view.layer?.removeAnimation(forKey: Self.leaveKey)
    }

    // MARK: Listening

    private func beginListening(handsFree: Bool, elapsedSeconds: Int) {
        isListening = true
        isHandsFree = handsFree
        startContent = nil
        startedAt = Date().addingTimeInterval(-TimeInterval(max(0, elapsedSeconds)))
        limitSeconds = nil
        grownLines = 1
        insertedLine = nil
        result = nil
        arrived = false
        underNotice = nil
        view.words.clear()
        captions.hide(fading: false)
        showsCaptions = captionsEnabled
        poolHoldsWords = showsWordsInPool
        feed.begin()
        announcer.beginSession()
    }

    private func endListening() {
        isListening = false
        limitSeconds = nil
        startedAt = nil
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        feed.end()
        view.words.clear()
        #if DEBUG
        testing.handler?(.previewCleared)
        #endif
    }

    private func refreshListening(moving: Bool) {
        guard isListening else { return }
        let elapsed = startedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let next = OverlayPresentation.make(
            for: .listening(handsFree: isHandsFree, elapsedSeconds: elapsed), limitSeconds: limitSeconds
        )
        if underNotice != nil {
            underNotice?.presentation = next
            return
        }
        // The time joining, or its drop getting wider, moves the others along.
        let reshapes = next.time?.count != presentation?.time?.count || next.showsStop != presentation?.showsStop
        presentation = next
        draw(moving: moving || reshapes)
    }

    /// The time ticks only while it shows: always in hands-free and in the last minute, and after
    /// 10 seconds of a hold.
    private func scheduleElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard isListening, let startedAt else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        let threshold = Double(OverlayPresentation.holdTimerThreshold)
        let ticks = isHandsFree || limitSeconds != nil || elapsed >= threshold
        elapsedTimer = after(max(0.05, ticks ? 1 - elapsed.truncatingRemainder(dividingBy: 1) : threshold - elapsed)) {
            $0.refreshListening(moving: false)
            $0.scheduleElapsedTimer()
        }
    }

    // MARK: Starting

    /// The microphone isn't on yet. Looks like a notice, so nobody takes it for listening, and stays
    /// until the recording starts, fails or is called off.
    private func showStarting(moving: Bool) {
        endListening()
        captions.hide(fading: !isOffscreen)
        underNotice = nil
        result = nil
        insertedLine = nil
        arrived = false
        state = .busy(.microphoneStarting)
        presentation = .make(for: .busy(.microphoneStarting))
        draw(moving: moving)
        announcer.beginSession()
        announcer.say(presentation?.announcement)
    }

    // MARK: Notices

    /// Shows a message over what is up now, which returns afterwards.
    private func showNotice(_ notice: OverlayPresentation, over previous: OverlayPresentation?) {
        if underNotice == nil, let previous { underNotice = (previous, resultTimer) }
        presentation = notice
        draw(moving: previous != nil)
        announcer.say(notice.announcement)
        startResultTimer(for: notice)
    }

    private func endNotice() {
        generation &+= 1
        let under = underNotice
        underNotice = nil
        if isListening {
            presentation = under?.presentation
            refreshListening(moving: true)
        } else if state == .transcribing {
            presentation = .make(for: .transcribing)
            draw(moving: true)
        } else if isStarting {
            presentation = .make(for: .busy(.microphoneStarting))
            draw(moving: true)
        } else if let under, under.timer.isRunning {
            presentation = under.presentation
            draw(moving: true)
            resultTimer = under.timer
            scheduleResultTimer()
        } else {
            fadeOut()
        }
    }

    // MARK: Results

    private func startResultTimer(for presentation: OverlayPresentation) {
        guard let duration = presentation.duration else { return }
        // A drop that falls is given the time to land.
        let least = drop.isFalling ? InkMotion.fall + InkMotion.landing : 0
        resultTimer = OverlayResultTimer(duration: max(duration, least), now: clock())
        if mover.isPressed { resultTimer.hold(now: clock()) }
        scheduleResultTimer()
    }

    private func scheduleResultTimer() {
        resultTimerTask?.invalidate()
        resultTimerTask = nil
        guard let delay = resultTimer.delay(now: clock()) else { return }
        let current = generation
        resultTimerTask = after(max(0.01, delay)) { if $0.generation == current { $0.resultTimerFired() } }
    }

    private func cancelResultTimer() {
        resultTimer.cancel()
        resultTimerTask?.invalidate()
        resultTimerTask = nil
    }

    func resultTimerFired() {
        guard resultTimer.isExpired(now: clock()) else { return scheduleResultTimer() }
        cancelResultTimer()
        presentation?.restoresPrevious == true ? endNotice() : fadeOut()
    }

    /// A pointer that moves over a timed result holds it; leaving lets the rest of its time run. One
    /// that was already resting there sends no movement, so it holds nothing.
    func pointerChanged(inside: Bool) {
        if inside {
            guard resultTimer.deadline != nil else { return }
            resultTimer.hold(now: clock())
            resultTimerTask?.invalidate()
            resultTimerTask = nil
        } else if resultTimer.isHeld, !mover.isPressed {
            resultTimer.release(now: clock())
            scheduleResultTimer()
        }
    }

    // MARK: Moving

    func pressed(at pointer: CGPoint, edge: OverlayPull.Edge? = nil) {
        guard !isHidden, !isFadingOut else { return }
        mover.pressed(at: pointer, edge: edge)
        // Nothing leaves from under a drag.
        pointerChanged(inside: true)
    }

    func released(clicks: Int) {
        guard mover.isPressed else { return }
        if !mover.released(), clicks == 2 { mover.move(.reset) }
        // Folded on purpose, it opens to the newest words.
        if mover.size.isMini { view.words.backToLive() }
        pointerChanged(inside: view.isPointerInside)
    }

    func move(_ move: OverlayMover.Move) {
        guard !isHidden, !isFadingOut else { return }
        mover.move(move)
        if mover.size.isMini { view.words.backToLive() }
        let said = switch move {
        case .top: "Moved to the top"
        case .bottom: "Moved to the bottom"
        case .reset: "Back at the top center"
        case .smaller, .larger, .fold: mover.size.isMini ? "Minimized" : "\(view.words.capacity) lines of words"
        }
        announcer.say(said)
    }

    private func after(_ delay: TimeInterval, _ act: @escaping @MainActor (WaveformOverlayPresenter) -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self { act(self) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: Leaving

    private static let leaveKey = "leave"

    func fadeOut() {
        guard !isHidden else { return }
        guard !isOffscreen, let layer = view.layer else { return hide() }
        isFadingOut = true
        #if DEBUG
        testing.trace?("fade begin")
        #endif
        let current = generation
        // The content fades, not the window: a window's alpha animation keeps running after its
        // alpha is set again, so a show during the fade could end transparent.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isFadingOut, self.generation == current else { return }
                self.hide()
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = InkMotion.leave
        fade.timingFunction = CALayer.easeOut
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: Self.leaveKey)
        CATransaction.commit()
    }

    private func cancelFadeOut() {
        guard isFadingOut else { return }
        isFadingOut = false
        view.layer?.removeAnimation(forKey: Self.leaveKey)
    }

    // MARK: - Drawing

    private var accessibility: OverlayAccessibilityPreferences {
        #if DEBUG
        if let preferences = testing.accessibility { return preferences }
        #endif
        return .current
    }

    /// Why a recording that should show live words has none. Set when they become unavailable.
    private var noWordsLine = ""

    private var isOffscreen: Bool {
        #if DEBUG
        testing.isOffscreen
        #else
        false
        #endif
    }

    private func draw(moving: Bool) {
        guard let presentation, let display else { return }
        let preferences = accessibility
        let look = PoolView.Look(
            color: color, metrics: OverlayMetrics(preferredBodyPointSize: preferences.preferredBodyPointSize),
            reduceMotion: preferences.reduceMotion, reduceTransparency: preferences.reduceTransparency,
            increaseContrast: preferences.increaseContrast
        )
        var content = PoolContent.make(for: presentation, result: result, words: insertedLine, arrived: arrived)
        // Only what works is offered.
        if let action = presentation.action, !isWired(action) { content.action = nil }
        content.showsStop = content.showsStop && stopAction != nil
        let icon = content.appName.flatMap(appIconProvider)
        content.showsAppIcon = icon != nil
        content.resizes = content.shape == .voice && feed.isShowing && poolHoldsWords
        content.isMini = content.resizes && mover.size.isMini
        if mover.isPulling, !content.resizes { mover.released() }
        let holdsWords = content.resizes && !content.isMini
        if holdsWords {
            content.title = feed.isUnavailable ? noWordsLine
                : view.words.isEmpty ? "Words appear here as you speak" : nil
        }

        if content.shape == .voice, startContent == nil { startContent = content }
        let start = content.shape == .voice ? startContent : nil

        let size = PoolLayout.panelSize(metrics: look.metrics, display: display)
        if holdsWords {
            let capacity = PoolLayout.lineCapacity(metrics: look.metrics, display: display, size: mover.size)
            let width = PoolLayout.wordsWidth(mover.size, panelSize: size, metrics: look.metrics)
            if !feed.isUnavailable, PoolLayout.titleLines(content, width: width, metrics: look.metrics) > 1 { content.title = "Words appear here" }
            let isReset = view.words.configure(width: width, font: look.metrics.wordsFont, lineHeight: look.metrics.wordsLineHeight,
                                               capacity: capacity, color: NSColor(hex: InkColors(color).text))
            // Set again, the words need more lines or fewer. Otherwise the pool only grows.
            if isReset || view.words.isHidden { grownLines = view.words.visibleLines }
            grownLines = max(grownLines, PoolLayout.titleLines(content, width: width, metrics: look.metrics))
        }
        let layout = PoolLayout.make(
            content, lines: holdsWords ? grownLines : nil, size: mover.size, start: start,
            growsUp: mover.place(on: display)?.isLow == true, panelSize: size, metrics: look.metrics
        )
        let placed = mover.arrange(layout, metrics: look.metrics, on: display)
        placeCaptions()
        view.apply(look)
        view.show(content, icon: icon, layout: placed.layout, moving: moving && !placed.jumped && !isOffscreen,
                  resizing: mover.isPulling && !isOffscreen)
        view.setAccessibilityLabel(presentation.announcement ?? presentation.label)
    }

    private func isWired(_ action: OverlayPresentation.Action) -> Bool {
        switch action {
        case .copy: onCopyResult != nil
        case .undo: onUndoDiscard != nil
        case .tryAgain: onTryAgain != nil
        case .openSettings: onOpenSettings != nil
        }
    }

    /// Draws what is up now again, after a setting that changes how it looks.
    func restyle() {
        if !isHidden { draw(moving: false) }
    }

    // MARK: The drop

    /// The middle of the gathered drop on screen, while there is one.
    private var dropStart: CGPoint? {
        guard state == .transcribing, underNotice == nil, !isHidden, let panel else { return nil }
        let pool = view.placement.pool
        return CGPoint(x: panel.frame.minX + pool.midX, y: panel.frame.maxY - pool.midY)
    }

    private func fall(from start: CGPoint, to target: CGRect) -> Bool {
        // Ink falls down. Words above the overlay finish in place, and so does a drop being dragged.
        guard target.midY < start.y - view.look.metrics.gatheredSize / 2, !mover.isPressed else { return false }
        // A window can't cross displays, so the drop falls only on the overlay's own.
        guard !accessibility.reduceMotion, !isOffscreen, let display, display.frame.contains(CGPoint(x: target.midX, y: target.midY)) else { return false }
        let isDark = (windowAppearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        drop.fall(from: start, to: target, colors: InkColors(color), ring: isDark ? color.palette.accentDark : color.palette.accent)
        return true
    }

    // MARK: - Window and display

    private func ensurePanel() {
        guard panel == nil else { return }
        resolveDisplay(startsSession: false)
        let metrics = OverlayMetrics(preferredBodyPointSize: accessibility.preferredBodyPointSize)
        let size = PoolLayout.panelSize(metrics: metrics, display: display ?? .fallback)
        let panel = OverlayPanel(contentView: view, size: size)
        panel.appearance = windowAppearance
        self.panel = panel
        mover.panel = panel
        observe(.default, NSWindow.didMoveNotification, of: panel) { $0.mover.windowMoved() }
        panel.setFrame(PoolLayout.panelFrame(size: size, metrics: metrics, display: display ?? .fallback), display: false)
    }

    private func present() {
        #if DEBUG
        testing.trace?("present visible=\(panel?.isVisible == true)")
        #endif
        if !isOffscreen { panel?.orderFrontRegardless() }
    }

    /// Decides the display afresh at every show. No screen object is ever kept.
    private func resolveDisplay(startsSession: Bool) {
        if isHidden || startsSession || targetPoint == nil { targetPoint = pinnedPoint ?? NSEvent.mouseLocation }
        (display, frontDisplay) = currentDisplays
    }

    private var displays: [OverlayDisplayDescriptor] {
        #if DEBUG
        if let displays = testing.displays { return displays }
        #endif
        return OverlayDisplayDescriptor.current
    }

    /// Where the overlay goes, and where the front app is.
    private var currentDisplays: (overlay: OverlayDisplayDescriptor, front: OverlayDisplayDescriptor) {
        let displays = displays
        let front = OverlayPlacementPolicy.resolve(displays: displays, targetPoint: targetPoint) ?? .fallback
        return (OverlayPlacementPolicy.resolve(displays: displays, chosen: mover.chosenDisplay, targetPoint: targetPoint) ?? front, front)
    }

    /// The displays changed or the Mac woke: decide again, once the burst of notifications ends.
    private func displaysChanged() {
        displayChange?.cancel()
        displayChange = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { self?.moveToCurrentDisplay() }
        }
    }

    func moveToCurrentDisplay() {
        let now = currentDisplays
        guard !isHidden, display != now.overlay || frontDisplay != now.front else { return }
        (display, frontDisplay) = now
        drop.stop()
        draw(moving: false)
    }

    // MARK: - Buttons

    private func pressStop() {
        guard isListening else { return }
        view.stop.setShown(false)
        view.discard.setShown(false)
        stopAction?()
    }

    private func pressDiscard() {
        guard isListening || isStarting || (state == .transcribing && landingCheck == nil) else { return }
        view.stop.setShown(false)
        view.discard.setShown(false)
        announcer.once(.cancelled, "Steno dictation canceled")
        cancelAction?()
    }

    /// Escape during a hands-free recording: what × does, also while a notice covers the ×.
    public func discardRecording() {
        if isListening || isStarting { pressDiscard() }
    }

    private func pressAction() {
        guard let action = presentation?.action else { return }
        switch action {
        case .copy:
            onCopyResult?()
            generation &+= 1
            cancelResultTimer()
            result = nil
            presentation = .copyConfirmation
            draw(moving: true)
            announcer.say(OverlayPresentation.copyConfirmation.announcement)
            startResultTimer(for: .copyConfirmation)
        case .undo:
            onUndoDiscard?()
        case .tryAgain:
            onTryAgain?()
        case .openSettings:
            if let result { onOpenSettings?(result) }
            fadeOut()
        }
    }
}
#endif
