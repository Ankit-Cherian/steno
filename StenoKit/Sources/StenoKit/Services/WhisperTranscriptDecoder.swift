import Foundation

enum WhisperTranscriptDecoder {
    private struct Output: Decodable {
        struct Segment: Decodable {
            struct Offsets: Decodable {
                var from: Int
                var to: Int
            }

            struct Token: Decodable {
                var text: String?
                var p: Double?

                /// `[_BEG_]` or `[_TT_150]`, which whisper-cli lists among the
                /// words. They say nothing about how well the words were heard.
                var isTimestamp: Bool { text == "[_BEG_]" || text?.hasPrefix("[_TT_") == true }
            }

            var offsets: Offsets?
            var text: String
            var tokens: [Token]?
        }

        var transcription: [Segment]
    }

    static func decodeRichJSON(_ data: Data) -> RawTranscript? {
        guard let output = try? JSONDecoder().decode(Output.self, from: data) else {
            return nil
        }

        var segments: [TranscriptSegment] = []
        var transcriptParts: [String] = []
        var tokenConfidences: [Double] = []

        for item in output.transcription {
            let segmentText = WhisperCLITranscriptionEngine.stripArtifacts(item.text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let confidences = item.tokens?.filter { !$0.isTimestamp }.compactMap(\.p) ?? []
            tokenConfidences.append(contentsOf: confidences)

            let startMS = item.offsets?.from ?? 0
            let endMS = item.offsets?.to ?? startMS

            if !segmentText.isEmpty {
                transcriptParts.append(segmentText)
                segments.append(
                    TranscriptSegment(
                        startMS: startMS,
                        endMS: endMS,
                        text: segmentText,
                        confidence: RawTranscript.meanConfidence(confidences)
                    )
                )
            }
        }

        let text = transcriptParts.joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let durationMS = segments.map(\.endMS).max() ?? 0

        return RawTranscript(
            text: text,
            segments: segments,
            avgConfidence: RawTranscript.meanConfidence(tokenConfidences),
            durationMS: durationMS
        )
    }
}
