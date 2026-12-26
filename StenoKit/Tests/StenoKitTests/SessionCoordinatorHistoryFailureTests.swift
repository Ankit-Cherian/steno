import Foundation
import Testing
import StenoKitTestSupport
@testable import StenoKit

private actor DeliveryCounter {
    private(set) var deliveries: [String] = []
    func record(_ text: String) { deliveries.append(text) }
}

private actor RecordedUsageEvents: UsageAnalyticsRecording {
    private(set) var count = 0
    private(set) var ids: [UUID] = []
    func record(event: UsageEvent) async throws {
        count += 1
        ids.append(event.id)
    }
}

@Suite("History write failure after insertion", .serialized)
struct SessionCoordinatorHistoryFailureTests {
    /// A real History store whose folder can't be written, as after a disk or
    /// permission problem.
    private func unwritableHistory() throws -> (HistoryStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-unwritable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let store = HistoryStore(
            storageURL: directory.appendingPathComponent("transcript-history.json")
        )
        return (store, directory)
    }

    private func removeUnwritable(_ directory: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test("A delivered transcript stays inserted, is delivered once, and keeps its text")
    func deliveredTranscriptIsNotReportedAsFailed() async throws {
        let (history, directory) = try unwritableHistory()
        defer { removeUnwritable(directory) }
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-\(UUID().uuidString).wav")
        try Data().write(to: audioURL)
        let deliveries = DeliveryCounter()
        let usage = RecordedUsageEvents()

        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audioURL]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                RawTranscript(text: "meeting notes are ready", avgConfidence: 0.93)
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: [
                ClosureInsertionTransport(method: .direct) { text, _ in
                    await deliveries.record(text)
                }
            ]),
            historyStore: history,
            lexiconService: PersonalLexiconService(),
            styleProfileService: StyleProfileService(),
            usageRecorder: usage
        )

        let sessionID = try await coordinator.startPressToTalk(appContext: .unknown)
        let result = try await coordinator.stopPressToTalk(sessionID: sessionID)

        #expect(result.status == .inserted)
        #expect(result.insertedText == "Meeting notes are ready")
        #expect(await deliveries.deliveries == ["Meeting notes are ready"])
        #expect(result.historyWarning != nil)
        #expect(await usage.count == 1)
        #expect(await history.recent(limit: 10).isEmpty)
    }

    @Test("A transcript whose insertion failed is still returned when History can't be written")
    func failedInsertionStillReturnsText() async throws {
        let (history, directory) = try unwritableHistory()
        defer { removeUnwritable(directory) }
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-\(UUID().uuidString).wav")
        try Data().write(to: audioURL)

        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audioURL]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                RawTranscript(text: "keep this text", avgConfidence: 0.93)
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: []),
            historyStore: history,
            lexiconService: PersonalLexiconService(),
            styleProfileService: StyleProfileService()
        )

        let sessionID = try await coordinator.startPressToTalk(appContext: .unknown)
        let result = try await coordinator.stopPressToTalk(sessionID: sessionID)

        #expect(result.status == .failed)
        #expect(result.insertedText == "Keep this text")
        #expect(result.historyWarning != nil)
    }

    @Test("A dictation canceled just after History saved it is counted too, so the two agree")
    func canceledAfterSavingIsCounted() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent("audio.wav")
        try Data().write(to: audioURL)
        let history = HistoryStore(storageURL: directory.appendingPathComponent("transcript-history.json"))
        let usage = RecordedUsageEvents()
        let completion = CompletionTask()

        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audioURL]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                RawTranscript(text: "keep this text", avgConfidence: 0.93)
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            // Nothing can insert it, so it is saved as not inserted.
            insertionService: InsertionService(transports: []),
            historyStore: history,
            lexiconService: PersonalLexiconService(),
            styleProfileService: StyleProfileService(),
            usageRecorder: usage,
            stepObserver: { if $0 == .historySaved { completion.cancel() } }
        )
        let sessionID = try await coordinator.startPressToTalk(appContext: .unknown)
        let task = Task { try await coordinator.stopPressToTalk(sessionID: sessionID) }
        completion.set(task)
        await #expect(throws: CancellationError.self) { try await task.value }

        let saved = await history.recent(limit: 10)
        #expect(saved.count == 1)
        #expect(await usage.ids == saved.map(\.id))
    }
}

/// The running completion, canceled from inside it.
private final class CompletionTask: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<InsertResult, Error>?

    func set(_ task: Task<InsertResult, Error>) { lock.withLock { self.task = task } }

    func cancel() {
        // The observer can run before the test has stored the task.
        while lock.withLock({ task == nil }) { usleep(1_000) }
        lock.withLock { task }?.cancel()
    }
}
