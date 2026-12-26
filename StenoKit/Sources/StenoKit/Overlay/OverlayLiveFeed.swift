#if os(macOS)
import Foundation

/// Content-free admission state for one overlay listening lifecycle.
///
/// Keeping this policy independent from AppKit makes identity, ordering, and
/// next-session preference behavior deterministic to test. The presenter uses
/// it before any provisional text reaches the visible view hierarchy.
struct OverlayLiveUpdateGate: Equatable {
    private(set) var configuredEnabled = true
    private(set) var sessionEnabled = true
    private(set) var isListening = false
    private(set) var isUnavailable = false
    private(set) var session: LiveTranscriptionSession?
    private(set) var lastRevision: UInt64?
    private(set) var lastAudioWatermark: UInt64?
    private(set) var lifecycleEpoch: UInt64 = 0

    mutating func setConfiguredEnabled(_ enabled: Bool) {
        configuredEnabled = enabled
        if !isListening {
            sessionEnabled = enabled
        }
    }

    mutating func beginListening() {
        guard !isListening else { return }
        lifecycleEpoch &+= 1
        sessionEnabled = configuredEnabled
        isListening = true
        isUnavailable = false
        session = nil
        lastRevision = nil
        lastAudioWatermark = nil
    }

    mutating func accept(_ snapshot: LiveTranscriptionSnapshot) -> Bool {
        guard isListening,
              sessionEnabled,
              !isUnavailable,
              snapshot.phase == .active,
              let revision = snapshot.lastAcceptedRevision,
              let audioWatermark = snapshot.decodedAudioWatermark
        else { return false }

        if let session, session != snapshot.session {
            return false
        }
        if let lastRevision, revision <= lastRevision {
            return false
        }
        if let lastAudioWatermark, audioWatermark < lastAudioWatermark {
            return false
        }

        session = snapshot.session
        lastRevision = revision
        lastAudioWatermark = audioWatermark
        return true
    }

    mutating func markUnavailable() -> Bool {
        guard isListening, sessionEnabled, !isUnavailable else { return false }
        isUnavailable = true
        return true
    }

    mutating func endListening() {
        guard isListening else { return }
        isListening = false
        isUnavailable = false
        session = nil
        lastRevision = nil
        lastAudioWatermark = nil
    }
}

/// Hands the newest live words to the overlay, a few times a second at most.
@MainActor
final class OverlayLiveFeed {
    nonisolated static let minimumInterval: TimeInterval = 0.25

    private(set) var gate = OverlayLiveUpdateGate()
    private var pending: LiveTranscriptionSnapshot?
    /// The words last handed over, for captions turned on in the middle of a recording. Dropped when
    /// listening ends or the live words stop.
    private(set) var words = LiveTranscriptWords()
    /// Snapshots a newer one replaced before they were drawn.
    private(set) var coalescedCount: UInt64 = 0
    private var lastDelivery: TimeInterval?
    private var timer: Timer?
    var deliver: (LiveTranscriptionSnapshot) -> Void = { _ in }

    var hasPending: Bool { pending != nil }
    var isShowing: Bool { gate.isListening && gate.sessionEnabled }
    var isUnavailable: Bool { gate.isUnavailable }

    nonisolated static func delay(lastDelivery: TimeInterval?, now: TimeInterval) -> TimeInterval {
        lastDelivery.map { max(0, minimumInterval - (now - $0)) } ?? 0
    }

    func setEnabled(_ enabled: Bool) { gate.setConfiguredEnabled(enabled) }

    func begin() {
        drop()
        gate.beginListening()
    }

    func end() {
        drop()
        gate.endListening()
    }

    func markUnavailable() -> Bool {
        guard gate.markUnavailable() else { return false }
        drop()
        return true
    }

    /// Returns whether the snapshot belongs to this session and is newer than the last.
    @discardableResult
    func receive(_ snapshot: LiveTranscriptionSnapshot) -> Bool {
        guard gate.accept(snapshot) else { return false }
        if pending != nil { coalescedCount &+= 1 }
        pending = snapshot
        guard timer == nil else { return true }
        let delay = Self.delay(lastDelivery: lastDelivery, now: ProcessInfo.processInfo.systemUptime)
        guard delay > 0 else {
            flush()
            return true
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    func flush() {
        timer?.invalidate()
        timer = nil
        guard let snapshot = pending else { return }
        pending = nil
        lastDelivery = ProcessInfo.processInfo.systemUptime
        words = snapshot.words
        deliver(snapshot)
    }

    private func drop() {
        timer?.invalidate()
        timer = nil
        pending = nil
        words = LiveTranscriptWords()
        lastDelivery = nil
    }

    isolated deinit { timer?.invalidate() }
}
#endif
