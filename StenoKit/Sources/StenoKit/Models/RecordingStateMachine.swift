import Foundation

public enum RecordingMode: String, Sendable, Codable, Equatable {
    case pressToTalk
    case handsFree
}

public enum RecordingLifecycleState: String, Sendable, Codable, Equatable {
    case idle
    case recordingPressToTalk
    case recordingHandsFree
    case transcribing
}

public enum RecordingTransition: Sendable, Equatable {
    case start(mode: RecordingMode)
    case stop(mode: RecordingMode)
    case cancel(mode: RecordingMode)
    case cancelTranscription
    case ignore(reason: String)
}

public struct RecordingStateMachine: Sendable, Equatable {
    public private(set) var state: RecordingLifecycleState

    public init(initialState: RecordingLifecycleState = .idle) {
        self.state = initialState
    }

    public mutating func handleOptionKeyDown() -> RecordingTransition {
        switch state {
        case .idle:
            state = .recordingPressToTalk
            return .start(mode: .pressToTalk)
        case .recordingPressToTalk:
            return .ignore(reason: "Already recording with Option hold-to-talk.")
        case .recordingHandsFree:
            return .ignore(reason: "Hands-free recording is active.")
        case .transcribing:
            return .ignore(reason: "Still transcribing the previous session.")
        }
    }

    public mutating func handleOptionKeyUp() -> RecordingTransition {
        switch state {
        case .recordingPressToTalk:
            state = .transcribing
            return .stop(mode: .pressToTalk)
        case .idle:
            return .ignore(reason: "No active Option recording.")
        case .recordingHandsFree:
            return .ignore(reason: "Hands-free recording is active.")
        case .transcribing:
            return .ignore(reason: "Still transcribing the previous session.")
        }
    }

    /// An Option press turned out to be part of a keyboard shortcut. Only an
    /// Option recording is canceled; hands-free recording and a transcription
    /// already in progress are left alone.
    public mutating func handleOptionShortcut() -> RecordingTransition {
        switch state {
        case .recordingPressToTalk:
            state = .idle
            return .cancel(mode: .pressToTalk)
        case .idle:
            return .ignore(reason: "No active Option recording.")
        case .recordingHandsFree:
            return .ignore(reason: "Hands-free recording is active.")
        case .transcribing:
            return .ignore(reason: "Still transcribing the previous session.")
        }
    }

    public mutating func handleHandsFreeToggle() -> RecordingTransition {
        switch state {
        case .idle:
            state = .recordingHandsFree
            return .start(mode: .handsFree)
        case .recordingHandsFree:
            state = .transcribing
            return .stop(mode: .handsFree)
        case .recordingPressToTalk:
            return .ignore(reason: "Option hold-to-talk is active.")
        case .transcribing:
            return .ignore(reason: "Still transcribing the previous session.")
        }
    }

    public mutating func handleCancel() -> RecordingTransition {
        switch state {
        case .recordingHandsFree:
            state = .idle
            return .cancel(mode: .handsFree)
        case .recordingPressToTalk:
            state = .idle
            return .cancel(mode: .pressToTalk)
        case .idle:
            return .ignore(reason: "No active recording to cancel.")
        case .transcribing:
            state = .idle
            return .cancelTranscription
        }
    }

    /// Work that finishes like a dictation without recording: Undo restoring
    /// a discarded recording, or Paste Last Dictation inserting earlier text.
    /// A press meanwhile is refused as still finishing, and Cancel ends it.
    /// Only possible while idle.
    public mutating func beginWorkWithoutRecording() -> Bool {
        guard state == .idle else { return false }
        state = .transcribing
        return true
    }

    public mutating func markTranscriptionCompleted() {
        state = .idle
    }

    public mutating func markTranscriptionFailed() {
        state = .idle
    }
}

/// The longest a single recording may run. Reaching it stops the recording
/// normally, so the audio is still transcribed; it is never discarded.
public struct RecordingDurationLimit: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case none
        case warn(remainingSeconds: Int)
        case stop
    }

    public var maximumSeconds: Int
    public var warningLeadSeconds: Int

    /// Thirty minutes, with the warning at 29.
    public static let standard = RecordingDurationLimit(maximumSeconds: 30 * 60, warningLeadSeconds: 60)

    /// The length is checked once a second, so a check up to this late is an ordinary one.
    static let ordinaryCheckDelay: TimeInterval = 2

    public init(maximumSeconds: Int, warningLeadSeconds: Int) {
        self.maximumSeconds = maximumSeconds
        self.warningLeadSeconds = warningLeadSeconds
    }

    public func action(forElapsed elapsed: TimeInterval) -> Action {
        let remaining = TimeInterval(maximumSeconds) - elapsed
        if remaining <= 0 { return .stop }
        if remaining <= TimeInterval(warningLeadSeconds) {
            return .warn(remainingSeconds: Int(remaining.rounded(.up)))
        }
        return .none
    }

    /// When a recording whose warning shows at `elapsed` stops: at the limit. Only if the check
    /// that shows it is late, because the Mac slept or the timer stalled, does the recording run
    /// on, for one full warning lead after that check, so it never stops unannounced.
    public func stopTime(warnedAt elapsed: TimeInterval) -> TimeInterval {
        let maximum = TimeInterval(maximumSeconds), lead = TimeInterval(warningLeadSeconds)
        return elapsed <= maximum - lead + Self.ordinaryCheckDelay ? maximum : elapsed + lead
    }
}
