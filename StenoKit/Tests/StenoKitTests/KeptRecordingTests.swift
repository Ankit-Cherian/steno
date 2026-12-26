import Foundation
import Testing
import StenoKitTestSupport
@testable import StenoKit

private struct HelperCrashed: Error {}

private actor Script {
    private var errors: [any Error]
    private(set) var inserted: [String] = []

    init(_ errors: [any Error]) { self.errors = errors }
    func next() throws { if !errors.isEmpty { throw errors.removeFirst() } }
    func insert(_ text: String) { inserted.append(text) }
}

/// What someone said can't be said again the same way, so a failure on Steno's side must not
/// cost them the recording.
@Suite("A recording that couldn't be transcribed")
struct KeptRecordingTests {
    private func coordinator(_ script: Script, audio: [URL], history: HistoryStore, words: String = "kept words") -> SessionCoordinator {
        SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: audio),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                try await script.next()
                return RawTranscript(text: words)
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: [
                ClosureInsertionTransport(method: .direct) { text, _ in await script.insert(text) }
            ]),
            historyStore: history,
            lexiconService: PersonalLexiconService(),
            styleProfileService: StyleProfileService()
        )
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test("is kept, whatever failed", arguments: [
        HelperCrashed() as any Error,
        LiveTranscriptionFinalizationError.authoritativeFallbackExhausted,
        WhisperCLITranscriptionError.timedOut,
    ])
    func isKept(error: any Error) async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = Script([error])
        let coordinator = coordinator(script, audio: [audio], history: history)
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        await #expect(throws: (any Error).self) { try await coordinator.stopPressToTalk(sessionID: id) }

        let kept = try #require(await coordinator.takeKeptRecording(sessionID: id))
        // The controller always cancels a session that threw.
        await coordinator.cancel(sessionID: id)
        #expect(kept.isAvailable && exists(audio))
        #expect(await coordinator.takeKeptRecording(sessionID: id) == nil)
        #expect(await history.recent(limit: 1).isEmpty)
        kept.discard()
        #expect(!exists(audio))
    }

    @Test("can be finished by the runtime that replaced the one it failed in, once")
    func resumesElsewhere() async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = coordinator(Script([HelperCrashed()]), audio: [audio], history: history)
        let id = try await first.startPressToTalk(appContext: .unknown)
        await #expect(throws: HelperCrashed.self) { try await first.stopPressToTalk(sessionID: id) }
        let kept = try #require(await first.takeKeptRecording(sessionID: id))
        await first.shutdown()

        let script = Script([])
        let second = coordinator(script, audio: [], history: history)
        #expect(await second.resumeKeptRecording(kept))
        #expect(!(await second.resumeKeptRecording(kept)), "already there")
        let result = try await second.completePressToTalk(sessionID: id)
        #expect(result.insertedText.lowercased().contains("kept words"))
        #expect(await script.inserted.count == 1)
        #expect(await history.recent(limit: 5).count == 1)
        #expect(!exists(audio))
        #expect(!(await second.resumeKeptRecording(kept)), "its file is gone")
    }

    private final class Later: @unchecked Sendable { var coordinator: SessionCoordinator? }

    enum Unload: CaseIterable { case whileTranscribing, afterTranscribing, whileInserting, afterInserting }

    /// An unload ends the dictation without anyone discarding it.
    @Test("survives the runtime being unloaded under it, unless its text was delivered", arguments: Unload.allCases)
    func unload(_ moment: Unload) async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let later = Later(), script = Script([])
        defer { later.coordinator = nil }
        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audio]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                if moment == .whileTranscribing || moment == .afterTranscribing { await later.coordinator?.unloadTranscriptionRuntime() }
                if moment == .whileTranscribing { throw HelperCrashed() }
                return RawTranscript(text: "kept words")
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: [
                ClosureInsertionTransport(method: .direct) { text, _ in
                    if moment == .afterInserting { await script.insert(text) }
                    await later.coordinator?.unloadTranscriptionRuntime()
                    if moment == .whileInserting { throw HelperCrashed() }
                }
            ]),
            historyStore: history, lexiconService: PersonalLexiconService(), styleProfileService: StyleProfileService()
        )
        later.coordinator = coordinator
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        if moment == .afterInserting {
            #expect(try await coordinator.stopPressToTalk(sessionID: id).status == .inserted)
            #expect(await coordinator.takeKeptRecording(sessionID: id) == nil)
            #expect(await history.recent(limit: 5).count == 1)
            #expect(!exists(audio))
            return
        }
        await #expect(throws: (any Error).self) { try await coordinator.stopPressToTalk(sessionID: id) }
        #expect(await history.recent(limit: 5).isEmpty)
        let kept = try #require(await coordinator.takeKeptRecording(sessionID: id))
        #expect(kept.isAvailable)
        #expect(kept.mayHaveInserted == (moment == .whileInserting), "only then could a second try repeat words")
        let after = self.coordinator(script, audio: [], history: history)
        #expect(await after.resumeKeptRecording(kept))
        #expect(try await after.completePressToTalk(sessionID: id).status == .inserted)
        #expect(!exists(audio))
    }

    private struct FailingCleanup: CleanupEngine {
        func cleanup(raw: RawTranscript, profile: StyleProfile, lexicon: PersonalLexicon) async throws -> CleanTranscript {
            throw HelperCrashed()
        }
    }

    @Test("is kept when both cleanups fail")
    func cleanupFails() async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audio]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in RawTranscript(text: "kept words") },
            cleanupEngine: FailingCleanup(),
            insertionService: InsertionService(transports: []),
            historyStore: history, lexiconService: PersonalLexiconService(), styleProfileService: StyleProfileService(),
            fallbackCleanupEngine: FailingCleanup()
        )
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        await #expect(throws: HelperCrashed.self) { try await coordinator.stopPressToTalk(sessionID: id) }
        let kept = try #require(await coordinator.takeKeptRecording(sessionID: id))
        #expect(kept.isAvailable && !kept.mayHaveInserted)
    }

    @Test("moves with its file, readable only by its owner")
    func moves() async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = directory.appendingPathComponent("own", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: false)
        let coordinator = coordinator(Script([HelperCrashed()]), audio: [audio], history: history)
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        await #expect(throws: HelperCrashed.self) { try await coordinator.stopPressToTalk(sessionID: id) }
        let moved = try #require(await coordinator.takeKeptRecording(sessionID: id)).moved(into: own)
        let file = own.appendingPathComponent(audio.lastPathComponent)
        #expect(!exists(audio) && exists(file))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try moved.moved(into: own).isAvailable, "already there")
        #expect(await coordinator.resumeKeptRecording(moved))
        #expect(try await coordinator.completePressToTalk(sessionID: id).status == .inserted)
        #expect(!exists(file))
    }

    @Test("is deleted when Steno quits before anyone took it")
    func shutdownDeletes() async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = coordinator(Script([HelperCrashed()]), audio: [audio], history: history)
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        await #expect(throws: HelperCrashed.self) { try await coordinator.stopPressToTalk(sessionID: id) }
        #expect(exists(audio))
        await coordinator.shutdown()
        #expect(!exists(audio))
        #expect(await coordinator.takeKeptRecording(sessionID: id) == nil)
    }

    @Test("is the only kind kept: inserted text and silence still delete theirs", arguments: ["kept words", "."])
    func othersAreDeleted(words: String) async throws {
        let (directory, audio, history) = try sessionFiles()
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = coordinator(Script([]), audio: [audio], history: history, words: words)
        let id = try await coordinator.startPressToTalk(appContext: .unknown)
        _ = try await coordinator.stopPressToTalk(sessionID: id)
        #expect(!exists(audio))
        #expect(await coordinator.takeKeptRecording(sessionID: id) == nil)
    }
}
