#if os(macOS)
import Foundation
@testable import StenoKit

/// A made-up Mac with made-up players. The real media service and its real driver run against it.
/// Commands, sessions, audio streams and sleep assertions behave the way they were measured on a
/// real Mac: a pause takes a moment to work, a stream stays open after it, and a command for an
/// app without a session goes to the app that the system thinks is playing.
///
/// Time is simulated. It moves to the next thing anybody waits for, so nothing really waits.
@MainActor
final class SimulatedMediaMac {
    /// What the system can tell about a player.
    enum Kind: CaseIterable {
        case sessionAndAssertion
        case sessionOnly
        case assertionOnly
        /// A game or a call: sound, and no session of its own.
        case noSession
    }

    struct Player {
        let id: String
        let kind: Kind
        var pid: Int32
        var startTime: UInt64
        var isRunning = true
        var isPlaying: Bool
        var streamOpenUntil: TimeInterval = 0
        var assertion: UInt64 = 0
        var assertionHeldUntil: TimeInterval = 0
        var stoppedAt: Date
        /// Steno's Pause stopped it, and nobody has touched it since.
        var isPausedBySteno = false
        /// The listener played it again after Steno's Pause, so what happens next is up to them.
        var isTakenBack = false
        /// How long after a stop its audio stream closes and its assertion goes.
        var streamTail: TimeInterval
        var assertionTail: TimeInterval
        /// How long a command takes to work.
        var commandLag: TimeInterval
        var pending: (command: SemanticMediaCommand, at: TimeInterval)?
    }

    private(set) var players: [String: Player] = [:]
    private(set) var time: TimeInterval = 1_000
    private(set) var log: [String] = []
    /// Commands that no app should have received.
    private(set) var violations: [String] = []
    /// Apps that Steno started although the listener had played and paused them during the
    /// dictation. Kept apart because today's app does this.
    private(set) var startedAfterTakenBack: [String] = []
    private(set) var commandCount = 0
    /// Whether the system says anything about the app it thinks is playing.
    var electedSessionIsReadable = true
    /// Processes making sound that belong to no app the system can name, such as a system sound.
    var namelessSounds = 0
    /// Waited for before a player answers a command it has already begun to follow.
    var beforeAnswering: ((SemanticMediaCommand) async -> Void)?
    /// Called whenever simulated time has moved.
    var whenTimeMoves: (() -> Void)?

    private var electedID: String?
    private var nextNumber: UInt64 = 100
    private var sleepers: [(until: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
    private var clockIsRunning = false

    // MARK: Players and the person listening

    func addPlayer(
        _ id: String,
        kind: Kind,
        isPlaying: Bool,
        commandLag: TimeInterval = 0.05,
        streamTail: TimeInterval = 3,
        assertionTail: TimeInterval = 0
    ) {
        nextNumber += 1
        players[id] = Player(
            id: id, kind: kind, pid: Int32(nextNumber), startTime: nextNumber, isPlaying: isPlaying,
            assertion: nextNumber, stoppedAt: .distantPast,
            streamTail: streamTail, assertionTail: assertionTail, commandLag: commandLag
        )
        // One that isn't playing was paused a moment ago: its stream is still open.
        if !isPlaying { players[id]?.streamOpenUntil = time + streamTail }
        if isPlaying, kind != .noSession { electedID = id }
        note("\(id) (\(kind)) \(isPlaying ? "plays" : "was paused a moment ago")")
    }

    func listenerPlays(_ id: String) {
        guard let player = players[id], player.isRunning, !player.isPlaying else { return }
        note("listener plays \(id)")
        players[id]?.pending = nil
        start(id)
        players[id]?.isTakenBack = player.isPausedBySteno || player.isTakenBack
    }

    func listenerPauses(_ id: String) {
        guard let player = players[id], player.isRunning, player.isPlaying else { return }
        note("listener pauses \(id)")
        // Steno's own Pause got there first and simply hadn't worked yet.
        let stenoWasFirst = player.pending?.command == .pause
        players[id]?.pending = nil
        stop(id)
        players[id]?.isPausedBySteno = stenoWasFirst
    }

    func quit(_ id: String) {
        guard players[id]?.isRunning == true else { return }
        note("\(id) quits")
        players[id]?.pending = nil
        stop(id)
        players[id]?.isRunning = false
        players[id]?.isPausedBySteno = false
        players[id]?.isTakenBack = false
        players[id]?.streamOpenUntil = 0
        players[id]?.assertionHeldUntil = 0
        if electedID == id { electedID = nil }
    }

    /// The same app again, as a new process.
    func openAgain(_ id: String) {
        guard players[id]?.isRunning == false else { return }
        nextNumber += 1
        players[id]?.pid = Int32(nextNumber)
        players[id]?.startTime = nextNumber
        players[id]?.isRunning = true
        note("\(id) opens again")
    }

    /// The apps that Steno paused and never played again.
    var leftPaused: [String] {
        players.values.filter { $0.isRunning && $0.isPausedBySteno }.map(\.id).sorted()
    }

    /// What stays paused if Steno is gone now. A player does what it was told a moment later.
    var pausedIfStenoIsGone: [String] {
        players.values.filter {
            $0.isRunning && ($0.pending?.command == .pause || $0.isPausedBySteno && $0.pending?.command != .play)
        }.map(\.id).sorted()
    }

    func isPlaying(_ id: String) -> Bool { players[id]?.isPlaying == true }

    private func start(_ id: String) {
        nextNumber += 1
        players[id]?.isPlaying = true
        players[id]?.isPausedBySteno = false
        players[id]?.assertion = nextNumber
        if players[id]?.kind != .noSession { electedID = id }
    }

    private func stop(_ id: String) {
        guard let player = players[id], player.isPlaying else { return }
        players[id]?.isPlaying = false
        players[id]?.isPausedBySteno = false
        // Compared with the moment the service sent Play, which it reads from the real clock.
        players[id]?.stoppedAt = Date()
        players[id]?.streamOpenUntil = time + player.streamTail
        players[id]?.assertionHeldUntil = time + player.assertionTail
    }

    func note(_ line: String) {
        log.append(String(format: "%.2f ", time - 1_000) + line)
    }

    // MARK: Time

    func wait(_ seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            sleepers.append((time + seconds, continuation))
            runClock()
        }
    }

    private func runClock() {
        guard !clockIsRunning else { return }
        clockIsRunning = true
        Task { @MainActor in
            while !sleepers.isEmpty {
                // Whoever is about to wait gets the chance to say so before time moves.
                for _ in 0..<40 { await Task.yield() }
                guard let next = sleepers.map(\.until).min() else { continue }
                move(to: next)
                let due = sleepers.filter { $0.until <= time }
                sleepers.removeAll { $0.until <= time }
                for sleeper in due { sleeper.continuation.resume() }
            }
            clockIsRunning = false
        }
    }

    private func move(to newTime: TimeInterval) {
        for id in players.keys.sorted() {
            guard let pending = players[id]?.pending, pending.at <= newTime else { continue }
            time = max(time, pending.at)
            players[id]?.pending = nil
            switch pending.command {
            case .play:
                if !isPlaying(id) { start(id); note("\(id) plays again") }
            case .pause:
                if isPlaying(id) {
                    stop(id)
                    players[id]?.isPausedBySteno = true
                    players[id]?.isTakenBack = false
                    note("\(id) stops")
                }
            }
        }
        time = max(time, newTime)
        whenTimeMoves?()
    }

    // MARK: The real service on this Mac

    func makeService() -> MacMediaInterruptionService {
        let resolver = AudioProcessApplicationResolver(
            processPath: { [weak self] pid in
                MainActor.assumeIsolated {
                    self?.runningPlayer(pid: pid).map { "/Applications/\($0.id).app/Contents/MacOS/player" }
                }
            },
            bundleIdentifierAtURL: { $0.deletingPathExtension().lastPathComponent },
            processStartTimeMicroseconds: { [weak self] pid in
                MainActor.assumeIsolated { self?.runningPlayer(pid: pid)?.startTime }
            }
        )
        return MacMediaInterruptionService(
            driver: MacMediaInterruptionDriver(
                bridge: self,
                playbackDetector: MultiSignalMediaPlaybackStateDetector(bridge: self),
                audioOutputMonitor: self,
                playbackActivityMonitor: self,
                applicationResolver: resolver
            ),
            verificationDelays: MacMediaInterruptionService.defaultVerificationDelays,
            // One more look than after a Pause, as in the app.
            resumeVerificationDelays: MacMediaInterruptionService.defaultVerificationDelays + [800_000_000],
            now: { [weak self] in MainActor.assumeIsolated { self?.time ?? 0 } },
            sleep: { [weak self] in await self?.wait(TimeInterval($0) / 1_000_000_000) }
        )
    }

    private func runningPlayer(pid: Int32) -> Player? {
        players.values.first { $0.isRunning && $0.pid == pid }
    }

    private var elected: Player? {
        electedSessionIsReadable ? electedID.flatMap { players[$0] } : nil
    }
}

extension SimulatedMediaMac: MediaRemoteBridging {
    func activate() {}
    func deactivate() {}
    func anyApplicationIsPlaying() async -> Bool? { elected?.isPlaying }
    func nowPlayingApplicationIsPlaying() async -> Bool? { elected?.isPlaying }
    func nowPlayingPlaybackState() async -> Int? { nil }
    func nowPlayingPlaybackRate() async -> Double? { elected.map { $0.isPlaying ? 1 : 0 } }
    func nowPlayingApplicationPID() async -> Int32? { elected?.pid }
    func nowPlayingApplicationDisplayID() async -> String? { elected?.id }
    func nowPlayingContentIdentifier() async -> String? { elected?.id }
    func isPlaybackStateAdvancing(_ playbackState: Int) -> Bool? { nil }

    func applicationSessionPlayback(
        forApplicationBundleIdentifier id: String
    ) async -> MediaSessionPlayback? {
        guard let player = players[id], player.isRunning else { return .noSession }
        switch player.kind {
        case .noSession: return .noSession
        case .assertionOnly: return nil
        case .sessionAndAssertion, .sessionOnly:
            return player.isPlaying ? .playing : .stopped(at: player.stoppedAt)
        }
    }

    func send(_ command: SemanticMediaCommand, toApplicationBundleIdentifier id: String) async -> Bool {
        commandCount += 1
        note("Steno sends \(command) to \(id)")
        let hasSession = players[id].map { $0.isRunning && $0.kind != .noSession } ?? false
        guard let receiver = hasSession ? id : electedID, let player = players[receiver] else { return false }
        if receiver != id {
            violations.append("\(command) for \(id), which has no session, reached \(receiver)")
        }
        switch command {
        case .pause where !player.isPlaying && !player.isPausedBySteno && player.pending == nil:
            violations.append("Pause went to \(receiver), which wasn’t playing")
        case .play where !player.isPlaying && player.isTakenBack:
            startedAfterTakenBack.append(receiver)
            players[receiver]?.isTakenBack = false
            players[receiver]?.isPausedBySteno = true
        case .play where !player.isPlaying && !player.isPausedBySteno:
            violations.append("Play went to \(receiver), which Steno hadn’t paused")
        default:
            break
        }
        // Asking again doesn't delay what was already asked.
        if player.pending?.command != command {
            players[receiver]?.pending = (command, time + player.commandLag)
        }
        await beforeAnswering?(command)
        return true
    }
}

extension SimulatedMediaMac: AudioOutputMonitoring, PlaybackActivityMonitoring {
    func observeActiveAudioOutputs(excludingProcessID: Int32) -> MediaAudioOutputObservation? {
        MediaAudioOutputObservation(
            targets: players.values
                .filter { $0.isRunning && ($0.isPlaying || $0.streamOpenUntil > time) }
                .map {
                    MediaAudioOutputTarget(
                        processID: $0.pid,
                        applicationBundleIdentifier: $0.id,
                        processStartTimeMicroseconds: $0.startTime
                    )
                }
                .sorted { $0.applicationBundleIdentifier < $1.applicationBundleIdentifier },
            unresolvedProcessCount: namelessSounds
        )
    }

    func observePlaybackActivity(forApplications ids: Set<String>) -> MediaPlaybackActivityObservation? {
        MediaPlaybackActivityObservation(
            observedApplications: ids,
            assertions: Set(players.values
                .filter {
                    ids.contains($0.id) && $0.isRunning && $0.kind != .sessionOnly
                        && ($0.isPlaying || $0.assertionHeldUntil > time)
                }
                .map { MediaPlaybackAssertion(applicationBundleIdentifier: $0.id, identifier: $0.assertion) })
        )
    }
}
#endif
