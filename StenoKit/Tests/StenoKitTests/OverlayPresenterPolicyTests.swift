import Foundation
#if os(macOS)
import AppKit
#endif
import Testing
@testable import StenoKit

@Suite("Overlay presenter policy")
struct OverlayPresenterPolicyTests {
    @Test
    func partialUpdatesPreserveTheListeningLifecycleEpoch() {
        var gate = OverlayLiveUpdateGate()
        gate.beginListening()
        let epoch = gate.lifecycleEpoch
        let session = makeSession()

        let firstAccepted = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 1_600))
        let secondAccepted = gate.accept(makeSnapshot(session: session, revision: 2, watermark: 3_200))
        #expect(firstAccepted)
        #expect(secondAccepted)
        #expect(gate.lifecycleEpoch == epoch)

        gate.beginListening()
        #expect(gate.lifecycleEpoch == epoch)
    }

    @Test
    func acceptsOnlyTheBoundSessionControllerAndRuntimeGeneration() {
        var gate = OverlayLiveUpdateGate()
        gate.beginListening()
        let acceptedSession = makeSession()
        let firstAccepted = gate.accept(makeSnapshot(session: acceptedSession, revision: 1, watermark: 100))
        #expect(firstAccepted)

        let differentSessionID = LiveTranscriptionSession(
            sessionID: UUID(),
            controllerGeneration: acceptedSession.controllerGeneration,
            runtimeGeneration: acceptedSession.runtimeGeneration,
            runtimeIdentity: acceptedSession.runtimeIdentity
        )
        let differentController = LiveTranscriptionSession(
            sessionID: acceptedSession.sessionID,
            controllerGeneration: UUID(),
            runtimeGeneration: acceptedSession.runtimeGeneration,
            runtimeIdentity: acceptedSession.runtimeIdentity
        )
        let differentRuntime = LiveTranscriptionSession(
            sessionID: acceptedSession.sessionID,
            controllerGeneration: acceptedSession.controllerGeneration,
            runtimeGeneration: acceptedSession.runtimeGeneration + 1,
            runtimeIdentity: acceptedSession.runtimeIdentity
        )

        let sessionRejected = gate.accept(makeSnapshot(session: differentSessionID, revision: 2, watermark: 200))
        let controllerRejected = gate.accept(makeSnapshot(session: differentController, revision: 2, watermark: 200))
        let runtimeRejected = gate.accept(makeSnapshot(session: differentRuntime, revision: 2, watermark: 200))
        #expect(!sessionRejected)
        #expect(!controllerRejected)
        #expect(!runtimeRejected)
    }

    @Test
    func rejectsDuplicateOutOfOrderMissingAndPostTerminalUpdates() {
        var gate = OverlayLiveUpdateGate()
        gate.beginListening()
        let session = makeSession()

        let accepted = gate.accept(makeSnapshot(session: session, revision: 2, watermark: 200))
        let duplicate = gate.accept(makeSnapshot(session: session, revision: 2, watermark: 300))
        let outOfOrder = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 300))
        let staleWatermark = gate.accept(makeSnapshot(session: session, revision: 3, watermark: 199))
        let terminal = gate.accept(makeSnapshot(
            session: session,
            phase: .finalized,
            revision: 3,
            watermark: 300
        ))
        let missingIdentityFields = gate.accept(LiveTranscriptionSnapshot(session: session))
        #expect(accepted)
        #expect(!duplicate)
        #expect(!outOfOrder)
        #expect(!staleWatermark)
        #expect(!terminal)
        #expect(!missingIdentityFields)

        gate.endListening()
        let postTerminal = gate.accept(makeSnapshot(session: session, revision: 3, watermark: 300))
        #expect(!postTerminal)
    }

    @Test
    func unavailableStateIsStickyForTheCurrentSession() {
        var gate = OverlayLiveUpdateGate()
        gate.beginListening()
        let session = makeSession()

        let becameUnavailable = gate.markUnavailable()
        let duplicateUnavailable = gate.markUnavailable()
        let updateDuringUnavailable = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 100))
        #expect(becameUnavailable)
        #expect(!duplicateUnavailable)
        #expect(!updateDuringUnavailable)

        gate.endListening()
        gate.beginListening()
        #expect(!gate.isUnavailable)
        let nextSessionAccepted = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 100))
        #expect(nextSessionAccepted)
    }

    @Test
    func settingsChangesApplyToTheNextSessionOnly() {
        var gate = OverlayLiveUpdateGate()
        let session = makeSession()
        gate.beginListening()
        gate.setConfiguredEnabled(false)

        #expect(gate.sessionEnabled)
        let currentSessionAccepted = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 100))
        #expect(currentSessionAccepted)

        gate.endListening()
        gate.beginListening()
        #expect(!gate.sessionEnabled)
        let nextSessionRejected = gate.accept(makeSnapshot(session: session, revision: 1, watermark: 100))
        #expect(!nextSessionRejected)
    }

    @Test
    func wordsShowAtMostFourTimesASecond() {
        #expect(OverlayLiveFeed.delay(lastDelivery: nil, now: 0) == 0)
        #expect(abs(OverlayLiveFeed.delay(lastDelivery: 1, now: 1.10) - 0.15) < 0.000_001)
        #expect(OverlayLiveFeed.delay(lastDelivery: 1, now: 1.25) == 0)
    }

    @Test @MainActor
    func wordsThatArriveTogetherShowOnceWithTheNewest() {
        let feed = OverlayLiveFeed(), session = makeSession()
        var shown: [UInt64?] = []
        feed.deliver = { shown.append($0.lastAcceptedRevision) }
        feed.begin()
        for revision in 1...4 { feed.receive(makeSnapshot(session: session, revision: UInt64(revision), watermark: UInt64(revision) * 100)) }
        #expect(shown == [1])
        feed.flush()
        #expect(shown == [1, 4])
        feed.end()
        feed.flush()
        #expect(shown == [1, 4])
    }

    @Test
    func voiceOverAnnouncementsAreLifecycleOnlyAndTerminalExactlyOnce() {
        var gate = OverlayAnnouncementGate()
        gate.beginSession()

        let started = gate.accept(.sessionStarted)
        let inserted = gate.accept(.inserted)
        let duplicateInserted = gate.accept(.inserted)
        let conflictingFailure = gate.accept(.failure)
        let lateCancellation = gate.accept(.cancelled)
        #expect(started)
        #expect(inserted)
        #expect(!duplicateInserted)
        #expect(!conflictingFailure)
        #expect(!lateCancellation)

        gate.beginSession()
        let restarted = gate.accept(.sessionStarted)
        let cancelled = gate.accept(.cancelled)
        let duplicateCancelled = gate.accept(.cancelled)
        #expect(restarted)
        #expect(cancelled)
        #expect(!duplicateCancelled)
    }

    #if os(macOS)
    @Test
    func presenterCanReleaseItsLastReferenceAwayFromTheMainActor() async {
        let owner = OverlayPresenterReleaseOwner()
        await owner.acquirePresenter()
        await owner.releasePresenter()

        await MainActor.run { }
    }
    #endif

    private func makeSession() -> LiveTranscriptionSession {
        LiveTranscriptionSession(
            sessionID: UUID(),
            controllerGeneration: UUID(),
            runtimeGeneration: 7,
            runtimeIdentity: LiveTranscriptionRuntimeIdentity(
                protocolVersion: 2,
                runtimeIdentifier: "overlay-runtime",
                modelIdentifier: "overlay-model",
                vadIdentifier: nil,
                currentASRContextCount: 1,
                peakASRContextCount: 1
            )
        )
    }

    private func makeSnapshot(
        session: LiveTranscriptionSession,
        phase: LiveTranscriptionPhase = .active,
        revision: UInt64,
        watermark: UInt64
    ) -> LiveTranscriptionSnapshot {
        LiveTranscriptionSnapshot(
            session: session,
            phase: phase,
            stablePrefix: "stable ",
            revisableTail: "draft",
            authoritativeFinalText: phase == .finalized ? "final" : nil,
            lastAcceptedRevision: revision,
            decodedAudioWatermark: watermark,
            emittedAtMonotonicNanos: revision * 1_000
        )
    }
}

#if os(macOS)
private actor OverlayPresenterReleaseOwner {
    private var presenter: WaveformOverlayPresenter?

    func acquirePresenter() async {
        presenter = await MainActor.run {
            WaveformOverlayPresenter()
        }
    }

    func releasePresenter() {
        presenter = nil
    }
}
#endif
