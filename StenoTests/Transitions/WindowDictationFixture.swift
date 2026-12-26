import AppKit
import Foundation
@testable import Steno
@testable import StenoKit

/// A session coordinator for window tests. Capture starts at once, and each finished dictation is
/// saved to History with the words and outcome the test scripted, as the real coordinator saves
/// it, so the controller's own refresh brings it to the window.
actor ScriptedCoordinator: DictationSessionCoordinating {
    struct Outcome: Sendable {
        var text: String
        var status: InsertionStatus
        var copyReason: InsertionCopyReason?
        var bundleID = "com.apple.mail"
    }

    private let history: HistoryStore
    private var outcome: Outcome
    private var held = false
    private var failure: String?
    private var typeWords: (@MainActor @Sendable (String) -> Void)?
    private(set) var events: [String] = []

    init(history: HistoryStore, outcome: Outcome) {
        self.history = history
        self.outcome = outcome
    }

    func script(_ outcome: Outcome) { self.outcome = outcome }
    /// Keeps the next transcription waiting until `release()`, so a test can see Transcribing.
    func hold() { held = true }
    func release() { held = false }
    func count(_ event: String) -> Int { events.filter { $0 == event }.count }
    /// Types each inserted dictation where the test's window has its caret, as inserting into it does.
    func typeWords(with type: @escaping @MainActor @Sendable (String) -> Void) { typeWords = type }
    /// Makes the next transcription throw with `message`, as a runtime failure does.
    func failNextTranscription(_ message: String) { failure = message }

    struct TranscriptionFailure: LocalizedError {
        let errorDescription: String?
    }

    func startPressToTalk(appContext: AppContext) async throws -> SessionID {
        events.append("start")
        return SessionID()
    }

    func endPressToTalkCapture(sessionID: SessionID) async throws {
        events.append("stop")
    }

    func completePressToTalk(sessionID: SessionID, languageHints: [String]) async throws -> InsertResult {
        try await complete(copyingBecause: nil)
    }

    func completePressToTalk(sessionID: SessionID, languageHints: [String],
                             copyingBecause copyReason: InsertionCopyReason?) async throws -> InsertResult {
        try await complete(copyingBecause: copyReason)
    }

    private func complete(copyingBecause reason: InsertionCopyReason?) async throws -> InsertResult {
        events.append("transcribe")
        // Marks the end of the transcription however it ends, so a test can wait for it.
        defer { events.append("returned") }
        while held { try await Task.sleep(for: .milliseconds(5)) }
        if let failure {
            self.failure = nil
            events.append("failed")
            throw TranscriptionFailure(errorDescription: failure)
        }
        var outcome = outcome
        if let reason, outcome.status == .inserted {
            outcome.status = .copiedOnly
            outcome.copyReason = reason
        }
        if outcome.status == .inserted { await typeWords?(outcome.text) }
        if outcome.status != .noSpeech {
            var entry = TranscriptEntry(appBundleID: outcome.bundleID, rawText: outcome.text, cleanText: outcome.text,
                                        durationMS: 4_000, audioURL: nil, insertionStatus: outcome.status)
            if let copyReason = outcome.copyReason {
                entry.record = DictationRecord(copyReason: copyReason.rawValue)
            }
            try await history.append(entry: entry)
        }
        events.append("finished")
        var result = InsertResult(status: outcome.status, method: outcome.status == .inserted ? .direct : .none,
                                  insertedText: outcome.status == .noSpeech ? "" : outcome.text)
        result.copyReason = outcome.copyReason
        return result
    }

    func cancel(sessionID: SessionID) async {
        events.append("cancel")
    }

    func insertText(_ text: String, into target: AppContext) async -> InsertResult {
        events.append("insert: \(text)")
        return InsertResult(status: .inserted, method: .direct, insertedText: text)
    }

    func setHandsFreeEnabled(_ enabled: Bool) async {}
}

@MainActor
func withDictation(
    entries: [TranscriptEntry] = [],
    outcome: ScriptedCoordinator.Outcome = .init(text: "Book the room for Friday at ten.", status: .inserted),
    _ test: (WindowDictation, ScriptedCoordinator) async throws -> Void
) async throws {
    let history = WindowTestHistory()
    let coordinator = ScriptedCoordinator(history: history.store, outcome: outcome)
    try await history.withWindow(coordinator: coordinator, entries: entries) { window in
        try await test(window, coordinator)
    }
}
