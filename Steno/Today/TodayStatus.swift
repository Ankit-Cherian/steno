import StenoKit
import SwiftUI

/// The one line at the top of Today that says what state Steno is in and how to start.
enum TodayStatus: Equatable {
    case ready
    /// `startedHere`: dictating from Steno's own window copies the text instead of inserting.
    case recording(startedAt: Date?, startedHere: Bool)
    case transcribing
    case microphoneOff
    case microphoneNotAsked

    static func derive(lifecycle: RecordingLifecycleState, microphone: PermissionDiagnostics.AccessStatus,
                       recordingStartedAt: Date?, startedHere: Bool) -> TodayStatus {
        switch lifecycle {
        case .recordingPressToTalk, .recordingHandsFree:
            return .recording(startedAt: recordingStartedAt, startedHere: startedHere)
        case .transcribing:
            return .transcribing
        case .idle:
            switch microphone {
            case .denied: return .microphoneOff
            case .unknown, .granted: return .ready
            }
        }
    }
}

/// Only advertise shortcuts that can start a dictation. A failed hands-free
/// registration leaves Hold Option alone, and never changes the saved key.
enum DictationShortcuts: Equatable {
    case option(handsFree: String?)
    case handsFree(String)
    case off
    case needsInputMonitoring
    case unavailable

    init(_ hotkeys: AppPreferences.Hotkeys, inputMonitoring: PermissionDiagnostics.AccessStatus, handsFreeAvailable: Bool = true) {
        let key = hotkeys.handsFreeGlobalKeyCode.flatMap(HandsFreeKey.displayName(for:))
        if !hotkeys.optionPressToTalkEnabled && key == nil {
            self = .off
        } else if inputMonitoring == .denied {
            self = .needsInputMonitoring
        } else if hotkeys.optionPressToTalkEnabled {
            self = .option(handsFree: handsFreeAvailable ? key : nil)
        } else if let key, handsFreeAvailable {
            self = .handsFree(key)
        } else {
            self = .unavailable
        }
    }
}

extension DictationController {
    var dictationShortcuts: DictationShortcuts {
        DictationShortcuts(preferences.hotkeys, inputMonitoring: inputMonitoringPermissionStatus,
                            handsFreeAvailable: hotkeyRegistrationMessage.isEmpty)
    }
}

/// "1:42", updated once a second from the recording's start date. Only this text redraws.
struct ElapsedText: View {
    let startedAt: Date?

    var body: some View {
        if let startedAt {
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                Text(QuillStatusPillState.elapsed(Int(max(0, context.date.timeIntervalSince(startedAt)))))
                    .monospacedDigit()
            }
        } else {
            Text(QuillStatusPillState.elapsed(0)).monospacedDigit()
        }
    }
}
