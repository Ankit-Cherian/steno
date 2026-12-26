import Foundation
import StenoKit

public enum BenchmarkReportError: Error, LocalizedError {
    case missingRequiredLabel(String)

    public var errorDescription: String? {
        switch self {
        case .missingRequiredLabel(let label):
            return "Report is missing required label: \(label)"
        }
    }
}

public enum BenchmarkReportRenderer {
    public static let rawLabel = "Raw transcript"
    public static let pipelineLabel = "After cleanup"

    public static func render(
        manifest: BenchmarkManifest,
        raw: RawEngineOutput,
        pipeline: PipelineOutput,
        macSanity: MacSanityChecklist
    ) -> String {
        let score = pipeline.summary
        let tier = pipeline.evidenceTier
        var lines = ["# \(manifest.benchmarkName)", ""]
        switch tier {
        case .scriptedTranscripts:
            lines.append("Scripted transcripts. Speech recognition was not measured.")
        case .smokeFixture:
            lines.append("Small audio check. This measures the supplied clips only.")
        case .releaseSignoff:
            lines.append("Release evaluation. Replay uses a simulated destination.")
        }
        lines += [
            "",
            "**\(score.scoredSamples) of \(manifest.samples.count) scored** · \(score.improved) improved · \(score.unchanged) unchanged · \(score.regressed) regressed",
            "",
            "| Metric | \(rawLabel) | \(pipelineLabel) | Change in percentage points |",
            "|---|---:|---:|---:|",
            "| Word error rate | \(percent(score.rawWER)) | \(percent(score.cleanedWER)) | \(points(score.werDelta)) |",
            "| Character error rate | \(percent(score.rawCER)) | \(percent(score.cleanedCER)) | \(points(score.cerDelta)) |"
        ]
        let scored = pipeline.samples.filter { $0.outcome != .unscored }
        if !scored.isEmpty {
            let words = scored.compactMap(\.rawMetrics).map(\.wordReferenceCount).reduce(0, +)
            let before = scored.compactMap(\.rawMetrics).map(\.wordEdits).reduce(0, +)
            let after = scored.compactMap(\.cleanedMetrics).map(\.wordEdits).reduce(0, +)
            lines += ["", "Word edits across \(words) reference words: \(before) before cleanup, \(after) after."]
        }
        if score.unscored > 0 || raw.summary.failed > 0 {
            lines += ["", "**Incomplete run.** \(raw.summary.failed) failed inputs, \(score.unscored) unscored. Rates compare scored pairs only."]
        }
        if tier != .scriptedTranscripts {
            let input = raw.summary
            if let latency = input.meanLatencyMS {
                lines += ["", "Mean recognition time: \(decimal(latency)) ms per clip."]
            }
            if raw.datasetBreakdown.count > 1 {
                lines += ["", "## Audio by dataset", "", "| Dataset | Clips | Failure rate | Word errors | Character errors |",
                          "|---|---:|---:|---:|---:|"]
                for (name, row) in raw.datasetBreakdown.sorted(by: { $0.key < $1.key }) {
                    lines.append("| \(name) | \(row.totalSamples) | \(percent(row.failureRate)) | \(percent(row.wer)) | \(percent(row.cer)) |")
                }
            }
        }

        lines += ["", "## Pipeline Cleanup Quality", ""]
        let lexicon = score.lexicon
        if lexicon.totalAppliedEdits > 0 {
            lines.append("Lexicon edits matching the reference: \(lexicon.editsMatchingReference) of \(lexicon.totalAppliedEdits).")
        }
        let filler = score.fillerImpact
        if filler.totalRemovedFillers > 0 {
            lines += ["Fillers removed: \(filler.totalRemovedFillers). Affected transcripts: \(filler.samplesWithFillerRemovals).", ""]
        }
        func rate(_ label: String, _ value: Double?) {
            if value != nil || tier == .releaseSignoff { lines.append("- \(label): \(percent(value))") }
        }
        rate("Term Recall Accuracy", score.termRecallAccuracy)
        rate("Repair Marker Preservation Rate", score.repairMarkerPreservationRate)
        rate("Repair Trigger Detection Rate", score.repairResolutionRate)
        rate("Repair Exact Match Rate", score.repairExactMatchRate)
        rate("Unintended Rewrite Rate", score.unintendedRewriteRate)
        rate("Literal Repair Phrase Preservation Rate", score.literalRepairPhrasePreservationRate)
        rate("Punctuation Artifact Rate", score.punctuationArtifactRate)

        if tier == .releaseSignoff {
            lines += ["", "## Coordinator End-to-End Replay", ""]
            if let count = pipeline.latencyIterations {
                let complete = pipeline.samples.filter { $0.hasCompleteReplay && $0.coordinatorObservations.count == count }
                lines.append("\(complete.count) of \(manifest.samples.count) clips completed all \(count) replays.")
            }
            rate("Command Passthrough Coverage Rate", score.commandPassthroughCoverageRate)
            rate("Command Passthrough Accuracy", score.commandPassthroughAccuracy)
            rate("No-Speech False Insert Rate", score.noSpeechFalseInsertRate)
            lines += [
                "- p50 Latency (ms): \(decimal(score.p50LatencyMS))",
                "- p90 Latency (ms): \(decimal(score.p90LatencyMS))",
                "- p99 Latency (ms): \(decimal(score.p99LatencyMS))"
            ]
        }

        lines += ["", "## Mac checks", ""]
        if macSanity.overallStatus == "pending" && macSanity.items.allSatisfy({ $0.status == "pending" }) {
            lines.append("Manual checks pending. The benchmark cannot confirm delivery to another app.")
        } else {
            lines.append("Separate checklist for \(macSanity.macOSVersion).")
            if macSanity.appBuildSHA != "fill-in-commit-sha" { lines.append("Build: " + macSanity.appBuildSHA) }
            for item in macSanity.items {
                lines.append("- \(item.title) — \(item.status)" + (item.notes.map { " (\($0))" } ?? ""))
            }
        }

        lines += [
            "", "<details>", "<summary>Run details</summary>", "",
            "- Evidence tier: " + tier.rawValue,
            "- Scoring: " + manifest.scoring.normalization.version,
            "- Profile: \(pipeline.profile.name), \(pipeline.profile.fillerPolicy.rawValue), \(pipeline.profile.structureMode.rawValue)",
            "- Lexicon entries: \(pipeline.lexiconEntryCount)"
        ]
        if tier != .scriptedTranscripts {
            lines.append("- Model: " + URL(fileURLWithPath: raw.whisperConfiguration.modelPath).lastPathComponent)
        }
        if let hardwareProfile = pipeline.hardwareProfile {
            lines.append("- Hardware profile: `\(hardwareProfile.chipClass.rawValue)` · \(hardwareProfile.memoryGB)GB · `\(hardwareProfile.modelID.rawValue)`")
            if let service = try? WhisperCompatibilityService.bundled(),
               let row = service.row(
                for: hardwareProfile.chipClass,
                memoryGB: hardwareProfile.memoryGB,
                modelID: hardwareProfile.modelID
               ) {
                lines.append("- Compatibility row: `\(row.supportLevel.rawValue)` / `\(row.qualityTier.rawValue)`")
                lines.append("- Compatibility notes: \(row.notes)")
            }
        }
        if let identity = raw.runtime.identity {
            lines.append("- App commit: `\(identity.appCommitSHA ?? "unavailable")`")
            lines.append("- App tree: `\(identity.appTreeIsDirty.map { $0 ? "dirty" : "clean" } ?? "unavailable")`")
            lines.append("- Engine commit: `\(identity.engineCommitSHA ?? "unavailable")`")
            lines.append("- Manifest SHA-256: `\(identity.manifestSHA256 ?? "unavailable")`")
            lines.append("- Audio-set SHA-256: `\(identity.audioSetSHA256 ?? "unavailable")`")
            lines.append("- Whisper CLI SHA-256: `\(identity.whisperCLISHA256 ?? "unavailable")`")
            lines.append("- Model SHA-256: `\(identity.modelSHA256 ?? "unavailable")`")
            lines.append("- VAD model SHA-256: `\(identity.vadModelSHA256 ?? "not used or unavailable")`")
        }
        lines += ["", "</details>", ""]
        return lines.joined(separator: "\n")
    }

    public static func validateRequiredLabels(in report: String) throws {
        let lines = report.components(separatedBy: .newlines)
        // Keep reports from earlier releases readable.
        if lines.contains("## Scorecard: Raw ASR (whisper-cli)"),
           lines.contains("- Source: `Steno post-processing output`"),
           lines.contains("## Pipeline Cleanup Quality") { return }
        for label in ["| Metric | \(rawLabel) | \(pipelineLabel) |", "| Word error rate |", "| Character error rate |"] {
            guard lines.contains(where: { $0.hasPrefix(label) }) else {
                throw BenchmarkReportError.missingRequiredLabel(label)
            }
        }
    }

    private static func points(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%+.2f", value * 100)
    }

    private static func decimal(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%.1f", value)
    }

    private static func percent(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%.2f%%", value * 100)
    }
}
