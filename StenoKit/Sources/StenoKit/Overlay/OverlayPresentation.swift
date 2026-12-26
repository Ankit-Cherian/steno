import CoreGraphics
import Foundation

/// What the recording overlay says for one `OverlayState`: its kind, words, controls, how long it
/// stays and what VoiceOver hears. Pure, so every state can be checked without drawing;
/// `PoolContent` turns it into what the overlay draws.
struct OverlayPresentation: Equatable {
    enum Kind: Equatable {
        case listening
        case transcribing
        /// The words are in the field.
        case inserted
        /// The words were sent and the app gave no answer.
        case sent
        case copied
        case problem
        case microphoneProblem
        case noSpeech
        case discarded
        /// A short message over whatever was showing.
        case notice
    }

    /// The one action a result can offer.
    enum Action: Equatable {
        case copy
        case openSettings
        case undo
        case tryAgain

        var title: String {
            switch self {
            case .copy: "Copy"
            case .openSettings: "Open Settings"
            case .undo: "Undo"
            case .tryAgain: "Try Again"
            }
        }
    }

    var kind: Kind
    var label: String
    /// Only the result's word, for a moment.
    var isBrief = false
    /// The time left before the recording stops by itself.
    var isCountdown = false
    /// Elapsed time shown beside the label, already formatted.
    var time: String? = nil
    /// A key the label refers to, drawn as a keycap ("⌘V").
    var keyHint: String? = nil
    var action: Action? = nil
    var showsStop = false
    var showsDiscard = false
    /// How long the state stays before the overlay fades. Nil stays until the next state.
    var duration: TimeInterval? = nil
    /// A notice that gives way to whatever was showing before it, rather than hiding.
    var restoresPrevious = false
    /// What VoiceOver announces when the state appears.
    var announcement: String? = nil

    var isTimed: Bool { duration != nil }
}

extension OverlayPresentation {
    enum Durations {
        static let briefInserted: TimeInterval = 0.6
        static let insertedWithWords: TimeInterval = 2
        static let copied: TimeInterval = 4
        static let noSpeech: TimeInterval = 2
        static let problem: TimeInterval = 6
        static let discarded: TimeInterval = 5
        static let busy: TimeInterval = 1.6
        /// The confirmation after the Copy button.
        static let copyConfirmation: TimeInterval = 0.8
    }

    /// A hold shows no time until it passes this many seconds.
    static let holdTimerThreshold = 10

    /// The words for a recording in progress.
    static func listeningLine(
        handsFree: Bool,
        elapsedSeconds: Int,
        limitSeconds: Int? = nil
    ) -> (label: String, time: String?, countdown: Bool) {
        let elapsed = max(0, elapsedSeconds)
        if let limitSeconds {
            return (handsFree ? "Hands-free" : "Listening", "\(clock(max(0, limitSeconds - elapsed))) left", true)
        }
        if handsFree {
            return ("Hands-free", clock(elapsed), false)
        }
        return ("Listening", elapsed >= holdTimerThreshold ? clock(elapsed) : nil, false)
    }

    /// `m:ss`, as the boards write times ("0:14", "2:10").
    static func clock(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    /// The presentation for `state`.
    ///
    /// - Parameters:
    ///   - limitSeconds: the recording's length limit, once it is close.
    ///   - now: the current time, for the Undo window of a discarded recording.
    static func make(
        for state: OverlayState,
        limitSeconds: Int? = nil,
        now: Date = Date()
    ) -> OverlayPresentation {
        switch state {
        case .listening(let handsFree, let elapsedSeconds):
            let line = listeningLine(handsFree: handsFree, elapsedSeconds: elapsedSeconds, limitSeconds: limitSeconds)
            return OverlayPresentation(
                kind: .listening, label: line.label, isCountdown: line.countdown, time: line.time,
                showsStop: handsFree, showsDiscard: true,
                announcement: handsFree ? "Listening, hands-free" : "Listening"
            )
        case .transcribing:
            return OverlayPresentation(
                kind: .transcribing, label: "Transcribing", showsDiscard: true, announcement: "Transcribing"
            )
        case .inserted:
            return make(for: .result(.inserted(appName: nil, method: .typed), showsWords: false))
        case .copiedOnly:
            return make(for: .result(.copied(.other), showsWords: true))
        case .failure(let message):
            return problem(message, announcement: message)
        case .noSpeechDetected:
            return OverlayPresentation(
                kind: .noSpeech, label: "No speech detected", duration: Durations.noSpeech,
                announcement: "No speech detected"
            )
        case .result(let result, let showsWords):
            return make(for: result, showsWords: showsWords)
        case .busy(let reason):
            let label: String
            let announcement: String
            switch reason {
            case .stillFinishing:
                label = "Still finishing the last one"
                announcement = label
            case .handsFreeDeferred:
                label = "Starts when the last one finishes"
                announcement = "Hands-free starts when the last one finishes"
            case .modelLoading:
                label = "Still loading the speech model"
                announcement = label
            case .microphoneStarting:
                label = "Starting microphone\u{2026}"
                announcement = "Starting microphone"
            case .pasteWaitsForDictation:
                label = "Finish this dictation first"
                announcement = "Finish this dictation, then paste the last one"
            case .nothingToPaste:
                label = "No dictation to paste yet"
                announcement = label
            }
            return OverlayPresentation(
                kind: .notice, label: label, showsDiscard: reason == .microphoneStarting,
                duration: reason == .microphoneStarting ? nil : Durations.busy,
                restoresPrevious: true, announcement: announcement
            )
        case .discarded(let undoUntil):
            let remaining = min(Durations.discarded, max(0, undoUntil.timeIntervalSince(now)))
            return OverlayPresentation(
                kind: .discarded, label: "Recording discarded", action: remaining > 0 ? .undo : nil,
                duration: remaining > 0 ? remaining : Durations.copyConfirmation,
                announcement: remaining > 0 ? "Recording discarded. Undo available." : "Recording discarded"
            )
        }
    }

    private static func make(for result: OverlayResult, showsWords: Bool) -> OverlayPresentation {
        switch result {
        case .inserted(let appName, let method):
            let announcement = method.announcement(appName: appName)
            let brief = method != .pasted && !showsWords
            return OverlayPresentation(
                kind: method == .accessibility ? .inserted : .sent,
                label: brief ? method.announcement() : announcement, isBrief: brief,
                duration: brief ? Durations.briefInserted : Durations.insertedWithWords, announcement: announcement
            )
        case .copied(let reason):
            let label = copiedLabel(reason)
            return OverlayPresentation(
                kind: .copied, label: label, keyHint: "\u{2318}V", duration: Durations.copied,
                announcement: "\(label) Press Command V."
            )
        case .unconfirmed:
            return problem(DictationResultPresentation.unconfirmed, action: .copy)
        case .notPasted:
            return problem(DictationResultPresentation.clipboardChanged, action: .copy)
        case .failed(let savedInHistory):
            return savedInHistory
                ? problem("Couldn\u{2019}t insert. Saved in History.", action: .copy)
                : problem("Couldn\u{2019}t insert or save. Copy it now.", action: .copy)
        case .microphoneDisconnected(let insertedPartial):
            return insertedPartial
                ? problem("Mic disconnected. Earlier text sent.",
                          kind: .microphoneProblem,
                          announcement: "Microphone disconnected. Earlier text sent to the app.")
                : problem("Mic disconnected. Earlier words copied.",
                          kind: .microphoneProblem,
                          announcement: "Microphone disconnected. Copied what you said before that.")
        case .transcriptionFailed(let recordingKept):
            return recordingKept
                ? problem("Couldn\u{2019}t transcribe. Recording kept.", action: .tryAgain,
                          announcement: "Couldn\u{2019}t transcribe. Steno kept the recording.")
                : problem("Couldn\u{2019}t transcribe this recording")
        case .microphoneAccessOff:
            return problem("Microphone access is off", kind: .microphoneProblem, action: .openSettings)
        case .shortcutsUnavailable:
            return problem("Hands-free key unavailable. Open Steno.")
        case .speechModelMissing:
            return problem("Speech model not found. Open Steno.")
        }
    }

    static func copiedLabel(_ reason: CopyReason) -> String {
        switch reason {
        case .secureField: "Password field. Copied."
        case .fieldChanged: "Field changed. Copied."
        case .appChanged: "App changed. Copied."
        case .appNotResponding: "App didn\u{2019}t respond. Copied."
        case .accessibilityOff: "Accessibility is off. Copied."
        case .noTextField: "No text field. Copied."
        case .other: "Copied."
        }
    }

    /// Shown for a moment after the Copy button.
    static var copyConfirmation: OverlayPresentation {
        OverlayPresentation(
            kind: .copied, label: "Copied.", keyHint: "\u{2318}V", duration: Durations.copyConfirmation,
            announcement: "Copied. Press Command V."
        )
    }

    private static func problem(
        _ label: String,
        kind: Kind = .problem,
        action: Action? = nil,
        announcement: String? = nil
    ) -> OverlayPresentation {
        OverlayPresentation(
            kind: kind, label: label, action: action, duration: Durations.problem, announcement: announcement ?? label
        )
    }
}

/// The dismissal clock of a timed overlay state. Pointer hover holds it; leaving resumes
/// the remaining time, never less than `minimumAfterHover`. A hover counts only once the
/// pointer moves inside the overlay after the state appeared, so a pointer already resting
/// there does not freeze the overlay.
struct OverlayResultTimer: Equatable {
    static let minimumAfterHover: TimeInterval = 1

    private(set) var deadline: TimeInterval?
    private(set) var heldRemaining: TimeInterval?

    init() {}

    init(duration: TimeInterval, now: TimeInterval) {
        deadline = now + max(0, duration)
    }

    var isRunning: Bool { deadline != nil || heldRemaining != nil }
    var isHeld: Bool { heldRemaining != nil }

    /// The pointer moved inside the overlay.
    mutating func hold(now: TimeInterval) {
        guard let deadline else { return }
        heldRemaining = max(0, deadline - now)
        self.deadline = nil
    }

    /// The pointer left the overlay.
    mutating func release(now: TimeInterval) {
        guard let heldRemaining else { return }
        deadline = now + max(heldRemaining, Self.minimumAfterHover)
        self.heldRemaining = nil
    }

    mutating func cancel() {
        deadline = nil
        heldRemaining = nil
    }

    func isExpired(now: TimeInterval) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }

    /// Seconds until expiry, or nil while held or stopped.
    func delay(now: TimeInterval) -> TimeInterval? {
        deadline.map { max(0, $0 - now) }
    }
}
