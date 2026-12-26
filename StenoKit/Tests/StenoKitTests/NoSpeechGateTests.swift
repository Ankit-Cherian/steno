import Foundation
import Testing
import StenoKitTestSupport
@testable import StenoKit

private let textEdit = AppContext(bundleIdentifier: "com.apple.TextEdit", appName: "TextEdit")
private let terms = ["TURSO", "RT"]

@Test("SessionCoordinator returns noSpeech for empty, blank and punctuation-only transcripts",
      arguments: ["", "   \n  \t  ", "."])
func noSpeechGateEmptyTranscript(_ text: String) async throws {
    try await checkDictation(text, expected: nil)
}

@Test("SessionCoordinator proceeds normally for non-empty transcript")
func noSpeechGateNonEmptyTranscriptProceeds() async throws {
    try await checkDictation("Hello world", expected: "Hello world")
}

@Test("SessionCoordinator returns noSpeech for hot-term prompt echo transcript")
func noSpeechGatePromptEchoTermsTranscript() async throws {
    try await checkDictation("Terms: TURSO, RT.", in: textEdit, vocabulary: terms, expected: nil)
}

@Test("SessionCoordinator returns noSpeech for app-only prompt echo transcript")
func noSpeechGatePromptEchoAppOnlyTranscript() async throws {
    try await checkDictation("App: TextEdit.", in: textEdit, expected: nil)
}

@Test("SessionCoordinator strips repeated prompt labels around real content")
func promptContaminationStripsRepeatedMetadataLabels() async throws {
    try await checkDictation(
        "Terms: Can you imagine why Buckingham has been so violent? Terms: I suspect.",
        in: textEdit, vocabulary: terms, expected: "Can you imagine why Buckingham has been so violent? I suspect."
    )
}

@Test("SessionCoordinator preserves spoken terms even when vocabulary prompting is active", arguments: [
    "Terms, Terms, Terms.",
    "The terms remain unchanged.",
    "Terms: payment is due tomorrow.",
    "I said terms, terms, terms."
])
func noSpeechGatePreservesSpokenTerms(_ text: String) async throws {
    let editor = AppContext(bundleIdentifier: "com.example.editor", appName: "Editor")
    try await checkDictation(text, in: editor, vocabulary: ["TURSO"], expected: text)
}

private actor InsertCallRecorder {
    private(set) var calls: [String] = []
    func record(_ text: String) { calls.append(text) }
}

private func checkDictation(
    _ text: String, in app: AppContext = .unknown, vocabulary: [String] = [], expected: String?,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let (directory, audioURL, history) = try sessionFiles()
    defer { try? FileManager.default.removeItem(at: directory) }
    let recorder = InsertCallRecorder()
    let lexicon = PersonalLexiconService()
    for term in vocabulary {
        await lexicon.upsert(term: term, preferred: term, scope: .global)
    }
    let coordinator = SessionCoordinator(
        captureService: StubAudioCaptureService(queuedAudioURLs: [audioURL]),
        transcriptionEngine: StaticTranscriptionEngine { _, _ in RawTranscript(text: text) },
        cleanupEngine: RuleBasedCleanupEngine(),
        insertionService: InsertionService(transports: [
            ClosureInsertionTransport(method: .direct) { inserted, _ in await recorder.record(inserted) }
        ]),
        historyStore: history,
        lexiconService: lexicon,
        styleProfileService: StyleProfileService()
    )

    let session = try await coordinator.startPressToTalk(appContext: app)
    let result = try await coordinator.stopPressToTalk(sessionID: session)
    let entries = await history.recent(limit: 10)
    if let expected {
        #expect(result.status == .inserted, sourceLocation: sourceLocation)
        #expect(entries.map(\.rawText) == [expected], sourceLocation: sourceLocation)
        #expect(entries.map(\.cleanText) == [result.insertedText], sourceLocation: sourceLocation)
        #expect(await recorder.calls == [result.insertedText], sourceLocation: sourceLocation)
        #expect(result.insertedText == expected, sourceLocation: sourceLocation)
    } else {
        #expect(result.status == .noSpeech, sourceLocation: sourceLocation)
        #expect(result.method == .none, sourceLocation: sourceLocation)
        #expect(result.insertedText.isEmpty, sourceLocation: sourceLocation)
        #expect(await recorder.calls.isEmpty, sourceLocation: sourceLocation)
        #expect(entries.isEmpty, sourceLocation: sourceLocation)
    }
}
