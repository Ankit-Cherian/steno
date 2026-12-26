#if os(macOS)
import AppKit

enum OverlayAnnouncement: Equatable {
    case sessionStarted
    case inserted
    case copiedOnly
    case failure
    case noSpeech
    case cancelled
}

struct OverlayAnnouncementGate: Equatable {
    private(set) var sessionIsActive = false
    private(set) var terminalAnnouncementWasSent = false

    mutating func beginSession() {
        sessionIsActive = true
        terminalAnnouncementWasSent = false
    }

    mutating func accept(_ announcement: OverlayAnnouncement) -> Bool {
        switch announcement {
        case .sessionStarted:
            guard sessionIsActive, !terminalAnnouncementWasSent else { return false }
            return true

        case .cancelled:
            guard sessionIsActive, !terminalAnnouncementWasSent else { return false }
            terminalAnnouncementWasSent = true
            sessionIsActive = false
            return true

        case .inserted, .copiedOnly, .failure, .noSpeech:
            // One outcome per session. An outcome shown with no session, such as a problem
            // before recording could start, is announced once too.
            guard !terminalAnnouncementWasSent else { return false }
            terminalAnnouncementWasSent = true
            sessionIsActive = false
            return true
        }
    }

    /// The overlay hid: whatever comes next is a new outcome.
    mutating func endPresentation() {
        sessionIsActive = false
        terminalAnnouncementWasSent = false
    }
}

/// Speaks what the overlay shows, each outcome once.
@MainActor
final class OverlayAnnouncer {
    private var gate = OverlayAnnouncementGate()
    private var last: OverlayAnnouncement?
    /// Set in tests that draw offscreen.
    var isSilent = false
    #if DEBUG
    private(set) var log: [String] = []
    #endif

    func beginSession() {
        gate.beginSession()
        last = nil
    }

    func endPresentation() {
        gate.endPresentation()
        last = nil
    }

    func once(_ announcement: OverlayAnnouncement, _ message: String) {
        guard gate.accept(announcement), last != announcement else { return }
        last = announcement
        say(message)
    }

    func say(_ message: String?, priority: NSAccessibilityPriorityLevel = .medium) {
        guard let message else { return }
        #if DEBUG
        log.append(message)
        #endif
        guard !isSilent else { return }
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: priority.rawValue]
        )
    }

    /// What a state says when it appears.
    func say(_ state: OverlayState, _ presentation: OverlayPresentation) {
        guard let message = presentation.announcement else { return }
        switch state {
        case .transcribing, .discarded: say(message)
        case .inserted, .result(.inserted, _): once(.inserted, message)
        case .copiedOnly, .result(.copied, _): once(.copiedOnly, message)
        case .noSpeechDetected: once(.noSpeech, message)
        case .failure, .result: once(.failure, message)
        case .listening, .busy: break
        }
    }
}
#endif
