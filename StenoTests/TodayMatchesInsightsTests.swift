import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// Today's word total and the day's cell in Insights are the same number. Each dictation goes
/// through the real session, History file and usage ledger, and both pages are read as drawn.
@Suite("Today and Insights count words alike", .serialized)
@MainActor
struct TodayMatchesInsightsTests {
    private struct Heard: TranscriptionEngine {
        let text: String
        func transcribe(audioURL: URL, request: TranscriptionRequest) async throws -> RawTranscript { RawTranscript(text: text) }
    }

    private enum Delivery { case typed, copied, passwordField, canceled }

    /// One Steno: its data folder and the time every dictation is made.
    private struct Setup {
        let folder: URL
        let noon: Date
        let history: HistoryStore
        let ledger: UsageAnalyticsStore

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("steno-counts-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3_600)
            history = HistoryStore(storageURL: folder.appendingPathComponent("history.json"))
            ledger = UsageAnalyticsStore(storageURL: folder.appendingPathComponent("usage-analytics.json"))
        }

        func dictate(_ text: String, _ delivery: Delivery = .typed) async throws {
            let coordinator = SessionCoordinator(
                captureService: TranscriptionCancelCapture(directory: folder), transcriptionEngine: Heard(text: text),
                cleanupEngine: RuleBasedCleanupEngine(),
                insertionService: InsertionService(transports: delivery == .typed
                    ? [TranscriptionCancelTransport()] : [ClipboardInsertionTransport(clipboard: MemoryClipboardService())]),
                historyStore: history, lexiconService: PersonalLexiconService(entries: []), styleProfileService: StyleProfileService(globalProfile: StyleProfile(
                    name: "Test", tone: .natural, structureMode: .paragraph, fillerPolicy: .aggressive, commandPolicy: .transform)),
                snippetService: SnippetService(snippets: [Snippet(trigger: "my address", expansion: "12 Long Lane, Springfield")]),
                usageRecorder: ledger, now: { [noon] in noon },
                editorTargetCapture: { _ in .failure(delivery == .passwordField ? .secureOrProtectedElement : .unsupportedElement) })
            let id = try await coordinator.startPressToTalk(appContext: AppContext(bundleIdentifier: "com.apple.Notes", appName: "Notes"))
            guard delivery != .canceled else {
                try await coordinator.endPressToTalkCapture(sessionID: id)
                return await coordinator.cancel(sessionID: id)
            }
            _ = try await coordinator.stopPressToTalk(sessionID: id)
        }

        @MainActor
        func controller() async -> DictationController {
            let controller = makeTestDictationController(hotkey: TransitionHotkey(), historyStore: history, usageAnalyticsStore: ledger,
                                                         legacyHistoryURL: folder.appendingPathComponent("none.json"))
            await controller.refreshHistory()
            await controller.refreshUsageAnalytics()
            return controller
        }
    }

    /// Today's line, such as "6 dictations · 22 words", and what the day's cell says, as drawn.
    private func pages(_ controller: DictationController) async throws -> (today: String, cell: String) {
        let today = TransitionHost(controller: controller) { GroveRenderHarness.window(.today, controller: controller) { GroveTodayView() } }
        defer { today.close() }
        let isTotal: (TransitionHost.Node) -> Bool = { $0.text.contains(" · ") && $0.text.contains("dictation") }
        try #require(await today.settle { today.nodes().contains(where: isTotal) }, "\(today.nodes().map(\.text))")
        let insights = TransitionHost(controller: controller) { GroveRenderHarness.window(.insights, controller: controller) { GroveInsightsView() } }
        defer { insights.close() }
        try #require(await insights.settle { !InsightsTransitionTests.cells(insights).isEmpty })
        return (today.nodes().first(where: isTotal)?.text ?? "", InsightsTransitionTests.cells(insights).last?.accessibilityLabel() ?? "")
    }

    @Test("A day of every kind of dictation has the same total on both pages, also after a relaunch")
    func everyKindMatches() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        for (text, delivery, written) in [
            ("um we should uh leave at nine", Delivery.typed, 5), ("send it to my address", .typed, 7),
            ("a well-known 3.5 mile walk", .typed, 5), ("我们明天开会", .typed, 3), ("copy this one", .copied, 3),
            ("hunter two", .passwordField, 2), ("never mind this one", .canceled, 0),
        ] {
            let before = await setup.history.recent(limit: 100).count
            try await setup.dictate(text, delivery)
            let entries = await setup.history.recent(limit: 100)
            #expect(entries.count == before + (delivery == .canceled ? 0 : 1), "\(text)")
            if delivery != .canceled { #expect(entries.first?.wordCount == written, "\(entries.first?.cleanText ?? "")") }
        }
        for relaunched in [false, true] {
            let controller = await setup.controller()
            let shown = try await pages(controller)
            #expect(shown.today == "6 dictations · 25 words")
            #expect(shown.cell.contains(" 25 words, ") && shown.cell.contains("6 dictations"), "\(shown.cell)\(relaunched ? ", relaunched" : "")")
            #expect(controller.usageAnalyticsSnapshot.totalWords == controller.recentEntries.reduce(0) { $0 + $1.wordCount })
            await controller.teardownAndWait()
        }
    }

    @Test("Any text counts the same on both pages, cleaned up to nothing or not")
    func anyTextMatches() {
        let pieces = ["word", "well-known", "3.5", "1,000", "我们明天开会", "ありがとう", "สวัสดีครับ", "🎉", "—", "it’s", "a@b.com", "\n", "  ", "“quoted”", "…"]
        for seed in 0..<2_000 {
            let start: Int = seed * 31 + seed / 7
            let words: [String] = (0..<(seed % 7)).map { (index: Int) -> String in pieces[(start + index * 17) % pieces.count] }
            let text: String = words.joined(separator: seed % 3 == 0 ? "" : " ")
            for clean in [text, "", " \n"] {
                let entry = TranscriptEntry(appBundleID: "com.apple.Notes", rawText: "raw words here", cleanText: clean, audioURL: nil, insertionStatus: .inserted)
                #expect(UsageEvent.live(from: entry, captureDurationMS: 1_000, edits: []).finalWordCount == entry.wordCount)
                #expect(UsageEvent.backfilled(from: entry).finalWordCount == entry.wordCount)
            }
        }
    }

    @Test("Both pages follow a correction, its undo, Clean Up Again and Restore Original Cleanup, and only a delete parts them")
    func laterChanges() async throws {
        let setup = try Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        try await setup.dictate("um we should uh leave at nine")
        let entry = try #require(await setup.history.recent(limit: 1).first)
        let controller = await setup.controller()
        let written = entry.wordCount
        let spoken = controller.usageAnalyticsSnapshot.totalSpokenWords, pace = controller.usageAnalyticsSnapshot.averageWordsPerMinute
        func insights() -> Int { controller.usageAnalyticsSnapshot.dailyUsage.last?.wordCount ?? -1 }
        // The first step that differs ends the test: each one is waited for a long time.
        func both(_ step: String, _ words: Int) async throws {
            try #require(await eventuallyOnMain { controller.recentEntries.first?.wordCount == words && insights() == words },
                    "\(step): Today \(controller.recentEntries.first?.wordCount ?? -1), Insights \(insights()), not \(words)")
        }
        try await both("written", written)
        try await controller.applyWordFix(entryID: entry.id, original: "nine", occurrence: 0, replacement: "half past nine", appliesToFuture: false)
        try await both("fixed", written + 2)
        try await controller.applyWordFix(entryID: entry.id, original: "leave", occurrence: 0, replacement: "all leave", appliesToFuture: false)
        try await both("fixed again", written + 3)
        let drawn = try await pages(controller)
        #expect(drawn.today == "1 dictation · \(written + 3) words" && drawn.cell.contains(" \(written + 3) words, "), "\(drawn)")
        try await controller.undoLastWordFix(entryID: entry.id)
        try await both("undone", written + 2)
        try await controller.undoLastWordFix(entryID: entry.id)
        try await both("undone again", written)

        // Written with every filler taken out; the settings now keep "um" and "uh".
        controller.retryCleanup(for: try #require(controller.recentEntries.first))
        try await both("cleaned up again", written + 2)
        try await controller.applyWordFix(entryID: entry.id, original: "nine", occurrence: 0, replacement: "half past nine", appliesToFuture: false)
        try await both("fixed after that", written + 4)
        controller.restoreOriginalCleanup(for: try #require(controller.recentEntries.first))
        try await both("restored", written)
        try await controller.applyWordFix(entryID: entry.id, original: "nine", occurrence: 0, replacement: "half past nine", appliesToFuture: false)
        try await both("fixed last", written + 2)

        controller.deleteEntry(try #require(controller.recentEntries.first))
        #expect(await eventuallyOnMain { controller.recentEntries.isEmpty })
        await controller.refreshUsageAnalytics(forceHistoryReconciliation: true)
        #expect(insights() == written + 2)
        #expect(controller.usageAnalyticsSnapshot.totalSpokenWords == spoken && controller.usageAnalyticsSnapshot.averageWordsPerMinute == pace)
        await controller.teardownAndWait()
    }

    @Test("Today counts what it lists: a delete lowers its total, not Insights', and past 1,000 one line says what is shown")
    func listTotals() async throws {
        func today(_ controller: DictationController, _ expected: String) async -> Bool {
            let host = TransitionHost(controller: controller) { GroveRenderHarness.window(.today, controller: controller) { GroveTodayView() } }
            defer { host.close() }
            let held = await host.settle { host.nodes().contains { $0.text == expected } }
            if !held { Issue.record("no “\(expected)”: \(host.names().prefix(14))") }
            return host.nodes().contains { $0.text.hasPrefix("Showing your newest") }
        }
        let day = Calendar.current.startOfDay(for: Date())
        func counted(_ sessions: Int) -> UsageAnalyticsSnapshot {
            var snapshot = UsageAnalyticsSnapshot.empty
            snapshot.dailyUsage = [DailyUsage(date: day, sessionCount: sessions, wordCount: sessions * 4, durationMS: 0, cleanupChanges: 0,
                                              estimatedDurationSessionCount: 0, unavailableDurationSessionCount: 0, isTracked: true,
                                              isActive: true, isInCurrentStreak: true)]
            return snapshot
        }
        let entries = (0..<1_000).map { TransitionFixtures.entry("Four words are here.", minutesAgo: Double($0) / 3) }
        let controller = TransitionFixtures.sampleController(entries)
        controller.usageAnalyticsSnapshot = counted(1_000)
        #expect(await today(controller, "1,000 dictations · 4,000 words") == false)
        controller.usageAnalyticsSnapshot = counted(1_001)
        #expect(await today(controller, "1,000 dictations · 4,000 words"))
        controller.recentEntries = Array(entries.prefix(3))
        controller.usageAnalyticsSnapshot = counted(4)
        #expect(await today(controller, "3 dictations · 12 words") == false, "a delete is not a missing dictation")
        #expect(controller.usageAnalyticsSnapshot.sessions(on: day) == 4)
    }
}
