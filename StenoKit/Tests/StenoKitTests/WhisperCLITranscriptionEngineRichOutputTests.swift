import Foundation
import Testing
@testable import StenoKit

@Test("WhisperCLITranscriptionEngine prefers JSON-full output and populates transcript metadata")
func whisperCLITranscriptionEnginePrefersJSONFullOutput() async throws {
    let scriptURL = try makeExecutableWhisperScript(
        """
        #!/bin/sh
        output_base=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "-of" ]; then
            shift
            output_base="$1"
          fi
          shift
        done
        if [ -z "$output_base" ]; then
          echo "missing -of" >&2
          exit 2
        fi
        cat > "${output_base}.json" <<'EOF'
        {
          "result": { "language": "en" },
          "transcription": [
            {
              "offsets": { "from": 0, "to": 1200 },
              "text": " hello world",
              "tokens": [
                { "text": " hello", "p": 0.9, "offsets": { "from": 0, "to": 500 } },
                { "text": " world", "p": 0.6, "offsets": { "from": 500, "to": 1200 } }
              ]
            },
            {
              "offsets": { "from": 1200, "to": 2000 },
              "text": " again",
              "tokens": [
                { "text": " again", "p": 0.8, "offsets": { "from": 1200, "to": 2000 } }
              ]
            }
          ]
        }
        EOF
        printf "fallback should not win\\n" > "${output_base}.txt"
        exit 0
        """
    )
    defer { try? FileManager.default.removeItem(at: scriptURL) }

    let audioURL = try makeTemporaryAudioFile()
    defer { try? FileManager.default.removeItem(at: audioURL) }

    let engine = WhisperCLITranscriptionEngine(
        config: .init(
            whisperCLIPath: scriptURL,
            modelPath: URL(fileURLWithPath: "/tmp/fake-model.bin")
        )
    )

    let result = try await engine.transcribe(
        audioURL: audioURL,
        request: .init(languageHints: ["en-US"])
    )

    #expect(result.text == "hello world again")
    #expect(result.durationMS == 2_000)
    #expect(result.segments.count == 2)
    #expect(result.segments[0].startMS == 0)
    #expect(result.segments[0].endMS == 1_200)
    #expect(result.segments[0].text == "hello world")
    #expect(result.segments[1].startMS == 1_200)
    #expect(result.segments[1].endMS == 2_000)
    #expect(result.segments[1].text == "again")
    #expect(abs((result.segments[0].confidence ?? 0) - 0.75) < 0.0001)
    #expect(abs((result.segments[1].confidence ?? 0) - 0.8) < 0.0001)
    #expect(abs((result.avgConfidence ?? 0) - (2.3 / 3.0)) < 0.0001)
}

@Test("WhisperCLITranscriptionEngine falls back to txt when rich JSON is unavailable")
func whisperCLITranscriptionEngineFallsBackToTXTWhenJSONUnavailable() async throws {
    let scriptURL = try makeExecutableWhisperScript(
        """
        #!/bin/sh
        output_base=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "-of" ]; then
            shift
            output_base="$1"
          fi
          shift
        done
        if [ -z "$output_base" ]; then
          echo "missing -of" >&2
          exit 2
        fi
        printf "{ not valid json }\\n" > "${output_base}.json"
        printf " fallback transcript from txt \\n" > "${output_base}.txt"
        exit 0
        """
    )
    defer { try? FileManager.default.removeItem(at: scriptURL) }

    let audioURL = try makeTemporaryAudioFile()
    defer { try? FileManager.default.removeItem(at: audioURL) }

    let engine = WhisperCLITranscriptionEngine(
        config: .init(
            whisperCLIPath: scriptURL,
            modelPath: URL(fileURLWithPath: "/tmp/fake-model.bin")
        )
    )

    let result = try await engine.transcribe(
        audioURL: audioURL,
        request: .init(languageHints: ["en"])
    )

    #expect(result.text == "fallback transcript from txt")
    #expect(result.segments.isEmpty)
    #expect(result.avgConfidence == nil)
}

@Test("WhisperCLITranscriptionEngine passes prompt and suppress regex steering arguments")
func whisperCLITranscriptionEnginePassesPromptAndSuppressRegex() async throws {
    let scriptURL = try makeExecutableWhisperScript(
        """
        #!/bin/sh
        output_base=""
        for arg in "$@"; do
          if [ "$prev" = "-of" ]; then
            output_base="$arg"
          fi
          prev="$arg"
        done
        if [ -z "$output_base" ]; then
          echo "missing -of" >&2
          exit 2
        fi
        printf "%s " "$@" > "${output_base}.txt"
        exit 0
        """
    )
    defer { try? FileManager.default.removeItem(at: scriptURL) }

    let audioURL = try makeTemporaryAudioFile()
    defer { try? FileManager.default.removeItem(at: audioURL) }

    let args = WhisperRuntimeConfiguration.additionalArguments(
        threadCount: 4,
        vadEnabled: false,
        vadModelPath: "/tmp/missing-vad.bin",
        suppressRegex: #"\[(?:MUSIC|NOISE)\]"#,
        pathExists: { _ in false }
    )
    let engine = WhisperCLITranscriptionEngine(
        config: .init(
            whisperCLIPath: scriptURL,
            modelPath: URL(fileURLWithPath: "/tmp/fake-model.bin"),
            additionalArguments: args
        )
    )

    let result = try await engine.transcribe(
        audioURL: audioURL,
        request: .init(
            languageHints: ["en-US"],
            appContext: AppContext(bundleIdentifier: "com.example.editor", appName: "EditorPro", isIDE: true),
            hotTerms: ["TURSO", "StenoKit"]
        )
    )

    #expect(result.text.contains("--prompt"))
    #expect(result.text.contains("Terms: TURSO, StenoKit"))
    #expect(!result.text.contains("App: EditorPro"))
    #expect(result.text.contains("--suppress-regex"))
    #expect(result.text.contains(#"\[(?:MUSIC|NOISE)\]"#))
}

@Test(
    "WhisperCLITranscriptionEngine asks for timestamps only past one 30-second window",
    arguments: [(12.0, false), (30.0, false), (30.1, false), (31.0, true), (95.0, true)]
)
func whisperCLITranscriptionEngineAsksForTimestampsPastOneWindow(seconds: Double, expected: Bool) async throws {
    let scriptURL = try makeExecutableWhisperScript(
        """
        #!/bin/sh
        for arg in "$@"; do
          if [ "$prev" = "-of" ]; then output_base="$arg"; fi
          prev="$arg"
        done
        printf "%s\n" "$*" > "${output_base}.txt"
        """
    )
    defer { try? FileManager.default.removeItem(at: scriptURL) }
    let audioURL = try makeSilentRecording(seconds: seconds)
    defer { try? FileManager.default.removeItem(at: audioURL) }

    let engine = WhisperCLITranscriptionEngine(
        config: .init(whisperCLIPath: scriptURL, modelPath: URL(fileURLWithPath: "/tmp/fake-model.bin"))
    )
    let arguments = try await engine.transcribe(audioURL: audioURL, languageHints: ["en"])
        .text.split(separator: " ")

    #expect(arguments.contains("-nt") == !expected)
}

@Test("Whisper's timestamps reach neither the text nor the confidence")
func whisperTranscriptDecoderIgnoresTimestamps() throws {
    let transcript = try #require(WhisperTranscriptDecoder.decodeRichJSON(Data("""
    {"transcription": [
      {"offsets": {"from": 0, "to": 1200}, "text": " hello world", "tokens": [
        {"text": "[_BEG_]", "p": 0.1}, {"text": " hello", "p": 0.9},
        {"text": " world", "p": 0.7}, {"text": "[_TT_60]", "p": 0.1}]},
      {"offsets": {"from": 1200, "to": 2000}, "text": " again", "tokens": [
        {"text": " again", "p": 0.8}, {"text": "[_TT_100]", "p": 0.1}, {"text": "[_EOT_]", "p": 0.4}]}
    ]}
    """.utf8)))

    #expect(transcript.text == "hello world again")
    // The end-of-text token counts, as it does without timestamps.
    #expect(abs((transcript.avgConfidence ?? 0) - 0.7) < 0.0001)
}

private func makeSilentRecording(seconds: Double) throws -> URL {
    func bytes<Value: FixedWidthInteger>(_ value: Value) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
    let byteCount = Int(seconds * 16_000) * 2
    var wave = Data("RIFF".utf8) + bytes(UInt32(36 + byteCount)) + Data("WAVEfmt ".utf8)
    wave += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(16_000))
    wave += bytes(UInt32(32_000)) + bytes(UInt16(2)) + bytes(UInt16(16))
    wave += Data("data".utf8) + bytes(UInt32(byteCount)) + Data(count: byteCount)
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("audio-\(UUID().uuidString).wav")
    try wave.write(to: url)
    return url
}

private func makeTemporaryAudioFile() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("audio-\(UUID().uuidString).wav")
    try Data().write(to: url)
    return url
}

private func makeExecutableWhisperScript(_ body: String) throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("fake-whisper-rich-\(UUID().uuidString).sh")
    try body.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: url.path)
    return url
}
