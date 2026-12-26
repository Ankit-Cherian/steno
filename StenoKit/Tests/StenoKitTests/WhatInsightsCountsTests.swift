#if os(macOS)
import Foundation
import StenoKitTestSupport
import Testing
@testable import StenoKit

private struct HelperCrashed: Error {}

private actor Failures {
    private var left: Int
    init(_ count: Int) { left = count }
    func next() throws { if left > 0 { left -= 1; throw HelperCrashed() } }
}

private final class SettableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { get { lock.withLock { date } } set { lock.withLock { date = newValue } } }
}

/// Which dictations Insights counts, each run through the real session, History file and usage
/// ledger, and counted once more after a relaunch, when Insights reads History again.
@Suite("What Insights counts")
struct WhatInsightsCountsTests {
    private static let spoken = "count these four words"
    private static let notes = productionPathContext
    private static let typed: [any InsertionTransport] = [ClosureInsertionTransport(method: .direct) { _, _ in }]

    private struct Setup {
        let coordinator: SessionCoordinator
        let history: HistoryStore
        let ledger: UsageAnalyticsStore
        let directory: URL

        func start() async throws -> SessionID { try await coordinator.startPressToTalk(appContext: notes) }

        /// Dictations and words now, and after the ledger is opened again and History read.
        func counted() async throws -> (now: [Int], relaunched: [Int]) {
            let before = try await ledger.snapshot(now: Date())
            let next = UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage-analytics.json"))
            _ = try await next.reconcileHistory(legacyURL: nil, currentEntries: await history.recent(limit: 1_000))
            let after = try await next.snapshot(now: Date())
            return ([before.totalSessions, before.totalWords], [after.totalSessions, after.totalWords])
        }
    }

    private func setup(
        hearing text: String = spoken, transports: [any InsertionTransport] = typed, failures: Int = 0,
        profile: StyleProfile? = nil, clock: SettableClock = SettableClock(Date()), accessibility: FakeAccessibilityClient? = nil
    ) throws -> Setup {
        let (directory, audio, history) = try sessionFiles()
        let ledger = UsageAnalyticsStore(storageURL: directory.appendingPathComponent("usage-analytics.json"))
        let script = Failures(failures)
        let coordinator = SessionCoordinator(
            captureService: StubAudioCaptureService(queuedAudioURLs: [audio]),
            transcriptionEngine: StaticTranscriptionEngine { _, _ in
                try await script.next()
                return RawTranscript(text: text)
            },
            cleanupEngine: RuleBasedCleanupEngine(),
            insertionService: InsertionService(transports: transports),
            historyStore: history,
            lexiconService: PersonalLexiconService(),
            styleProfileService: profile.map { StyleProfileService(globalProfile: $0) } ?? StyleProfileService(),
            usageRecorder: ledger,
            now: { clock.now },
            editorTargetCapture: { target in
                accessibility.map { EditorTargetHandle.capture(target: target, client: $0) } ?? .failure(.unsupportedElement)
            }
        )
        return Setup(coordinator: coordinator, history: history, ledger: ledger, directory: directory)
    }

    private func expect(_ setup: Setup, counts: Int, saved: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let counted = try await setup.counted()
        #expect(counted.now == [counts, counts * 4], sourceLocation: sourceLocation)
        #expect(counted.relaunched == [counts, counts * 4], "after a relaunch", sourceLocation: sourceLocation)
        #expect(await setup.history.recent(limit: 10).count == saved, sourceLocation: sourceLocation)
    }

    enum Delivery: CaseIterable { case typed, copied, failed, passwordField }

    @Test("Every dictation that reached an app, the clipboard or History counts once", arguments: Delivery.allCases)
    func deliveredCounts(delivery: Delivery) async throws {
        let accessibility = FakeAccessibilityClient(secure: true)
        let transports: [any InsertionTransport] = switch delivery {
        case .typed: Self.typed
        case .copied: [ClipboardInsertionTransport(clipboard: MemoryClipboardService())]
        case .failed: []
        case .passwordField:
            MacInsertionTransportFactory.makeTransports(
                orderedMethods: defaultInsertionOrder, clipboard: FakePasteboard(),
                system: makeFakeInsertionSystem(keys: FakeKeyPoster(), activator: FakeApplicationActivator(), accessibility: accessibility),
                clipboardRestoreDelay: .milliseconds(20))
        }
        let setup = try setup(transports: transports, accessibility: delivery == .passwordField ? accessibility : nil)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let result = try await setup.coordinator.stopPressToTalk(sessionID: setup.start())
        switch delivery {
        case .typed: #expect(result.status == .inserted)
        case .copied: #expect(result.status == .copiedOnly && result.copyReason != .secureField)
        case .failed: #expect(result.status == .failed)
        case .passwordField: #expect(result.status == .copiedOnly && result.copyReason == .secureField)
        }
        try await expect(setup, counts: 1, saved: 1)
    }

    @Test("A dictation canceled while recording, or after Stop, doesn't count", arguments: [false, true])
    func canceledDoesNotCount(stopped: Bool) async throws {
        let setup = try setup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let id = try await setup.start()
        if stopped { try await setup.coordinator.endPressToTalkCapture(sessionID: id) }
        await setup.coordinator.cancel(sessionID: id)
        try await expect(setup, counts: 0, saved: 0)
    }

    @Test("A discarded recording counts once Undo brings it back, and only then")
    func undoneDiscardCounts() async throws {
        let setup = try setup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let id = try await setup.start()
        // Discarding ends the capture and keeps the audio for the 5 seconds Undo is offered.
        try await setup.coordinator.endPressToTalkCapture(sessionID: id)
        try await expect(setup, counts: 0, saved: 0)
        await setup.coordinator.restoreDiscardedRecording(sessionID: id)
        _ = try await setup.coordinator.completePressToTalk(sessionID: id)
        try await expect(setup, counts: 1, saved: 1)
    }

    @Test("A recording with no words doesn't count", arguments: [(" . ", FillerPolicy.balanced), ("", .balanced), ("Um, uh.", .aggressive)])
    func noWordsDoNotCount(heard: String, fillers: FillerPolicy) async throws {
        let profile = StyleProfile(name: "Test", tone: .natural, structureMode: .paragraph, fillerPolicy: fillers, commandPolicy: .transform)
        let setup = try setup(hearing: heard, profile: profile)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let result = try await setup.coordinator.stopPressToTalk(sessionID: setup.start())
        #expect(result.status == .noSpeech)
        try await expect(setup, counts: 0, saved: 0)
    }

    @Test("A recording transcribed on the third try the next day counts once, on the day it was spoken")
    func retriedLaterCountsOnce() async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
        let clock = SettableClock(try #require(calendar.date(byAdding: .minute, value: -2, to: today)))
        let setup = try setup(failures: 2, clock: clock)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let id = try await setup.start()
        await #expect(throws: HelperCrashed.self) { try await setup.coordinator.stopPressToTalk(sessionID: id) }
        try await expect(setup, counts: 0, saved: 0)

        clock.now = today.addingTimeInterval(60)
        var kept = try #require(await setup.coordinator.takeKeptRecording(sessionID: id))
        #expect(await setup.coordinator.resumeKeptRecording(kept))
        await #expect(throws: HelperCrashed.self) { try await setup.coordinator.completePressToTalk(sessionID: id) }
        try await expect(setup, counts: 0, saved: 0)

        kept = try #require(await setup.coordinator.takeKeptRecording(sessionID: id))
        #expect(await setup.coordinator.resumeKeptRecording(kept))
        _ = try await setup.coordinator.completePressToTalk(sessionID: id)
        try await expect(setup, counts: 1, saved: 1)
        let days = try await setup.ledger.snapshot(now: Date()).dailyUsage.filter { $0.sessionCount > 0 }
        #expect(days.map(\.date) == [yesterday])
    }

    @Test("A kept recording that is discarded never counts")
    func discardedKeptRecordingDoesNotCount() async throws {
        let setup = try setup(failures: 1)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let id = try await setup.start()
        await #expect(throws: HelperCrashed.self) { try await setup.coordinator.stopPressToTalk(sessionID: id) }
        try #require(await setup.coordinator.takeKeptRecording(sessionID: id)).discard()
        await setup.coordinator.cancel(sessionID: id)
        try await expect(setup, counts: 0, saved: 0)
    }

    @Test("Pasting the last dictation again or deleting it changes no count")
    func laterChangesDoNotCount() async throws {
        let setup = try setup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        _ = try await setup.coordinator.stopPressToTalk(sessionID: setup.start())
        let again = await setup.coordinator.insertText("Count these four words", into: Self.notes)
        #expect(again.status == .inserted)
        try await expect(setup, counts: 1, saved: 1)

        let entry = try #require(await setup.history.recent(limit: 1).first)
        try await setup.history.delete(entryID: entry.id)
        try await expect(setup, counts: 1, saved: 0)
    }
}
#endif
