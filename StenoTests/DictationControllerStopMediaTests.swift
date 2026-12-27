import AppKit
import Foundation
import os
import Testing
@testable import Steno
@testable import StenoKit

// Drives the production MacMediaInterruptionService through the real
// DictationController with a scripted media driver.

@MainActor
@Test("Quitting right after key-up still resumes the media Steno paused", arguments: [0, 400] as [UInt64])
func quitRightAfterKeyUpReleasesMedia(holdMilliseconds: UInt64) async {
    let harness = MediaReleaseHarness(
        snapshots: Array(repeating: playingPodcasts(), count: 40),
        snapshotDelayMilliseconds: 0
    )
    let controller = harness.controller
    let events = harness.events
    // Quitting waits for the resume, so nothing may hold it here. It is held only when the Pause
    // was verified before key-up, as after the longer hold or on a slow Mac.
    await harness.resume.open()

    controller.pressToTalkStart()
    guard await events.waitForCount("media.begin.token", 1) else {
        Issue.record("No pause ownership: \(events.names())")
        await controller.teardownAndWait()
        return
    }
    try? await Task.sleep(nanoseconds: holdMilliseconds * 1_000_000)
    // Key-up and quit land in the same main-actor turn, before the stop
    // task has run.
    controller.pressToTalkStop()
    await controller.teardownAndWait()

    #expect(harness.media.begunTokens.count == 1)
    #expect(harness.media.endedTokens == harness.media.begunTokens)
    #expect(harness.driver.commands.first == .pause)
    #expect(harness.driver.commands.filter { $0 == .play }.count == 1)
}

@MainActor
@Test("Stopping does not wait for an unanswered media Pause, and the late Pause is still resumed")
func stopDoesNotWaitForUnansweredPause() async {
    let events = MediaReleaseEventLog()
    let acknowledgement = ShortcutGate()
    let driver = SlowPauseMediaDriver(events: events, pauseAcknowledgement: acknowledgement)
    let service = MacMediaInterruptionService(
        driver: driver,
        verificationDelays: MacMediaInterruptionService.defaultVerificationDelays,
        resumeVerificationDelays: productionResumeDelays,
        sleep: { try? await Task.sleep(nanoseconds: $0) },
        systemSupportsMediaPausing: true
    )
    let media = ObservedMediaService(inner: service, events: events)
    let controller = makeTestDictationController(
        hotkey: MediaReleaseHotkeyService(),
        mediaInterruption: media,
        coordinator: MediaReleaseCoordinator(events: events)
    )

    controller.pressToTalkStart()
    guard await events.waitForCount("media.command.pause", 1) else {
        Issue.record("Pause was never sent: \(events.names())")
        await controller.teardownAndWait()
        return
    }
    controller.pressToTalkStop()

    // The player has not answered, and only the test lets it answer, so
    // transcription starting proves stop did not wait for the Pause.
    #expect(await events.waitForCount("transcription.start", 1), "\(events.names())")
    #expect(events.count("media.pause.acknowledged") == 0)
    await acknowledgement.open()

    // Once the Pause is accepted, Steno owns that pause and resumes exactly
    // that app, once.
    #expect(await events.waitForCount("media.pause.acknowledged", 1))
    #expect(await events.waitForCount("media.release.end", 1))
    #expect(await events.waitForCount("media.command.play", 1))
    #expect(media.begunTokens.count == 1)
    #expect(media.endedTokens == media.begunTokens)
    #expect(driver.commands == [.pause, .play])
    #expect(driver.playedApplications == [["com.apple.podcasts"]])
    await controller.teardownAndWait()
}

@MainActor
@Test("Quitting after Stop, while the media Pause is still unanswered, still resumes that app")
func quitWhilePauseUnansweredAfterStopResumes() async {
    let events = MediaReleaseEventLog()
    let acknowledgement = ShortcutGate()
    let driver = SlowPauseMediaDriver(events: events, pauseAcknowledgement: acknowledgement)
    let service = MacMediaInterruptionService(
        driver: driver,
        verificationDelays: MacMediaInterruptionService.defaultVerificationDelays,
        resumeVerificationDelays: productionResumeDelays,
        sleep: { try? await Task.sleep(nanoseconds: $0) },
        systemSupportsMediaPausing: true
    )
    let media = ObservedMediaService(inner: service, events: events)
    let controller = makeTestDictationController(
        hotkey: MediaReleaseHotkeyService(),
        mediaInterruption: media,
        coordinator: MediaReleaseCoordinator(events: events)
    )

    controller.pressToTalkStart()
    guard await events.waitForCount("media.command.pause", 1) else {
        Issue.record("Pause was never sent: \(events.names())")
        await controller.teardownAndWait()
        return
    }
    controller.pressToTalkStop()
    #expect(await events.waitForCount("transcription.start", 1), "\(events.names())")
    #expect(events.count("media.pause.acknowledged") == 0)

    // The player answers 100 ms into the quit.
    Task {
        try? await Task.sleep(for: .milliseconds(100))
        await acknowledgement.open()
    }
    await controller.teardownAndWait()

    // The accepted Pause is resumed before the quit returns.
    #expect(driver.commands.filter { $0 == .pause }.count == 1)
    #expect(driver.commands.filter { $0 == .play }.count == 1, "\(events.names())")
    #expect(driver.playedApplications == [["com.apple.podcasts"]])
}

/// Answers Pause only once the test opens its gate, like a player that is slow to acknowledge.
/// Its playback stops once it has acknowledged, and restarts on Play.
@MainActor
final class SlowPauseMediaDriver: MediaInterruptionDriving {
    private let events: MediaReleaseEventLog
    private let pauseAcknowledgement: ShortcutGate
    private var pausedApplications: Set<String> = []
    private(set) var commands: [SemanticMediaCommand] = []
    private(set) var playedApplications: [[String]] = []

    init(events: MediaReleaseEventLog, pauseAcknowledgement: ShortcutGate) {
        self.events = events
        self.pauseAcknowledgement = pauseAcknowledgement
    }

    func snapshot() async -> MediaInterruptionSnapshot {
        productionSnapshot([podcastsOutput], pausedApplications: pausedApplications)
    }

    func sendPause(to destination: MediaPauseDestination) async -> MediaCommandDispatchResult {
        await acknowledgePause(destination.applicationBundleIdentifiers)
    }

    func sendPause(to destination: VerifiedMediaResumeDestination) async -> MediaCommandDispatchResult {
        await acknowledgePause(destination.applicationBundleIdentifiers)
    }

    func sendPlay(to destination: VerifiedMediaResumeDestination) async -> MediaCommandDispatchResult {
        commands.append(.play)
        pausedApplications.subtract(destination.applicationBundleIdentifiers)
        playedApplications.append(destination.applicationBundleIdentifiers)
        events.append("media.command.play")
        return MediaCommandDispatchResult(
            acceptedApplicationBundleIdentifiers: destination.applicationBundleIdentifiers
        )
    }

    private func acknowledgePause(_ applications: [String]) async -> MediaCommandDispatchResult {
        commands.append(.pause)
        events.append("media.command.pause")
        await pauseAcknowledgement.wait()
        events.append("media.pause.acknowledged")
        pausedApplications.formUnion(applications)
        return MediaCommandDispatchResult(acceptedApplicationBundleIdentifiers: applications)
    }
}

@MainActor
@Suite("Quitting while a media Pause is unanswered", .serialized)
struct QuitDuringMediaPauseTests {
    @Test("Quitting after a confirmed Option release, while the media Pause is unanswered, still resumes that app")
    func quitDuringUnansweredPauseResumes() async throws {
        let events = MediaReleaseEventLog()
        let acknowledgement = ShortcutGate()
        let driver = SlowPauseMediaDriver(events: events, pauseAcknowledgement: acknowledgement)
        let service = MacMediaInterruptionService(
            driver: driver,
            verificationDelays: MacMediaInterruptionService.defaultVerificationDelays,
            resumeVerificationDelays: productionResumeDelays,
            sleep: { try? await Task.sleep(nanoseconds: $0) },
            systemSupportsMediaPausing: true
        )
        let controller = makeTestDictationController(
            hotkey: ConfirmingHotkey(),
            mediaInterruption: ObservedMediaService(inner: service, events: events, settleLimit: hangGuardCeiling),
            coordinator: MediaReleaseCoordinator(events: events)
        )
        controller.pressToTalkStart()
        controller.pressToTalkConfirmed()
        let paused = await events.waitForCount("media.command.pause", 1)
        controller.pressToTalkStop()
        let transcribing = await events.waitForCount("transcription.start", 1)

        // The player answers 100 ms into the quit.
        let answer = Task {
            try? await Task.sleep(for: .milliseconds(100))
            await acknowledgement.open()
        }
        await controller.teardownAndWait()
        await answer.value
        try #require(paused && transcribing, "\(events.names())")

        #expect(driver.commands.filter { $0 == .pause }.count == 1)
        #expect(driver.commands.filter { $0 == .play }.count == 1, "\(events.names())")
    }

    @Test("Quitting never plays an app that was not seen to stop, and does not wait for it past the limit")
    func quitNeverPlaysAnUnconfirmedPause() async throws {
        let events = MediaReleaseEventLog()
        let driver = IgnoredPauseMediaDriver(events: events)
        // The waits Steno asks for are added up, because a slow Mac can take longer over them.
        let asked = OSAllocatedUnfairLock(initialState: Duration.zero)
        let service = MacMediaInterruptionService(
            driver: driver,
            verificationDelays: MacMediaInterruptionService.defaultVerificationDelays,
            resumeVerificationDelays: productionResumeDelays,
            sleep: { nanoseconds in
                asked.withLock { $0 += .nanoseconds(Int64(nanoseconds)) }
                try? await Task.sleep(nanoseconds: nanoseconds)
            },
            systemSupportsMediaPausing: true
        )
        let media = ObservedMediaService(inner: service, events: events)
        let controller = makeTestDictationController(
            hotkey: ConfirmingHotkey(),
            mediaInterruption: media,
            coordinator: MediaReleaseCoordinator(events: events)
        )
        controller.pressToTalkStart()
        controller.pressToTalkConfirmed()
        let paused = await events.waitForCount("media.command.pause", 1)
        controller.pressToTalkStop()
        await controller.teardownAndWait()
        try #require(paused)
        #expect(driver.commands.allSatisfy { $0 == .pause })
        let limit = try #require(media.settleLimits.max(), "the quit never waited for the media")
        #expect(limit + asked.withLock { $0 } < .seconds(6))
    }
}

/// Accepts every Pause and keeps playing, as an app that ignores the command does.
@MainActor
private final class IgnoredPauseMediaDriver: MediaInterruptionDriving {
    private let events: MediaReleaseEventLog
    private(set) var commands: [SemanticMediaCommand] = []

    init(events: MediaReleaseEventLog) { self.events = events }

    func snapshot() async -> MediaInterruptionSnapshot {
        productionSnapshot([podcastsOutput], pausedApplications: [])
    }

    func sendPause(to destination: MediaPauseDestination) async -> MediaCommandDispatchResult {
        send(.pause, to: destination.applicationBundleIdentifiers)
    }

    func sendPause(to destination: VerifiedMediaResumeDestination) async -> MediaCommandDispatchResult {
        send(.pause, to: destination.applicationBundleIdentifiers)
    }

    func sendPlay(to destination: VerifiedMediaResumeDestination) async -> MediaCommandDispatchResult {
        send(.play, to: destination.applicationBundleIdentifiers)
    }

    private func send(_ command: SemanticMediaCommand, to applications: [String]) -> MediaCommandDispatchResult {
        commands.append(command)
        events.append(command == .pause ? "media.command.pause" : "media.command.play")
        return MediaCommandDispatchResult(acceptedApplicationBundleIdentifiers: applications)
    }
}
