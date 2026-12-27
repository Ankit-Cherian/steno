import Foundation
import Testing
@testable import StenoBenchmarkCore
@testable import StenoKit

@Test("Report renderer includes required scorecard labels")
func reportRendererIncludesRequiredLabels() throws {
    var manifest = BenchmarkManifest(
        benchmarkName: "Report Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "audio.wav",
                referenceText: "hello world"
            )
        ]
    )
    var raw = RawEngineOutput(
        benchmarkName: "Report Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(whisperCLIPath: "/tmp/whisper-cli", modelPath: "/tmp/model.bin"),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 0,
            cer: 0,
            meanLatencyMS: 100,
            p50LatencyMS: 100,
            p90LatencyMS: 100,
            p99LatencyMS: 100,
            meanRTF: 0.5
        ),
        datasetBreakdown: [:],
        samples: []
    )
    var pipeline = PipelineOutput(
        benchmarkName: "Report Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        profile: .init(
            name: "benchmark-local",
            tone: .natural,
            structureMode: .natural,
            fillerPolicy: .balanced,
            commandPolicy: .passthrough
        ),
        lexiconEntryCount: 0,
        normalizationPolicy: manifest.scoring.normalization,
        summary: .init(
            totalSamples: 1,
            scoredSamples: 1,
            rawWER: 0,
            rawCER: 0,
            cleanedWER: 0,
            cleanedCER: 0,
            werDelta: 0,
            cerDelta: 0,
            improved: 0,
            unchanged: 1,
            regressed: 0,
            unscored: 0,
            repairMarkerPreservationRate: 1,
            repairResolutionRate: 1,
            repairExactMatchRate: 1,
            literalRepairPhrasePreservationRate: 1,
            punctuationArtifactRate: 0,
            commandPassthroughAccuracy: 1,
            noSpeechFalseInsertRate: 0,
            p50LatencyMS: 100,
            lexicon: .init(
                totalAppliedEdits: 0,
                editsMatchingReference: 0,
                editsNotMatchingReference: 0,
                referenceMatchAccuracy: nil
            ),
            fillerImpact: .init(
                samplesWithFillerRemovals: 0,
                totalRemovedFillers: 0,
                rawWEROnFillerSamples: nil,
                cleanedWEROnFillerSamples: nil,
                deltaWEROnFillerSamples: nil,
                improved: 0,
                unchanged: 0,
                regressed: 0
            )
        ),
        samples: []
    )
    let mac = MacSanityChecklist(
        items: [
            .init(id: "hotkey", title: "Hotkey works", status: "pass")
        ]
    )

    let report = BenchmarkReportRenderer.render(
        manifest: manifest,
        raw: raw,
        pipeline: pipeline,
        macSanity: mac
    )
    try BenchmarkReportRenderer.validateRequiredLabels(in: report)

    #expect(report.contains(BenchmarkReportRenderer.rawLabel))
    #expect(report.contains(BenchmarkReportRenderer.pipelineLabel))
    #expect(report.contains("Evidence tier"))
    #expect(report.contains("releaseSignoff"))
    #expect(report.contains("m5-pro"))
    #expect(report.contains("large-v3-turbo"))
    #expect(report.contains("Pipeline Cleanup Quality"))
    #expect(report.contains("Coordinator End-to-End Replay"))
    #expect(report.contains("Repair Marker Preservation Rate"))
    #expect(report.contains("Repair Trigger Detection Rate"))
    #expect(report.contains("Repair Exact Match Rate"))
    #expect(report.contains("Command Passthrough Coverage Rate"))
    #expect(report.contains("Literal Repair Phrase Preservation Rate"))
    #expect(report.contains("Punctuation Artifact Rate"))
    #expect(report.contains("Command Passthrough Accuracy"))
    #expect(report.contains("No-Speech False Insert Rate"))
    #expect(report.contains("p50 Latency (ms)"))
    let firstLines = report.prefix(420)
    #expect(firstLines.contains("1 of 1"))
    #expect(firstLines.contains("Word error rate"))
    #expect(firstLines.contains("Character error rate"))
    #expect(!report.contains("fill-in-commit-sha"))
    #expect(!report.contains("/tmp/"))
    #expect(!report.contains("Claim Guardrails"))

    // Each line shows the number that the gate reads, not a similar one. A new rate needs a line too.
    let labels: [(String, WritableKeyPath<PipelineAggregate, Double?>)] = [
        ("Term Recall Accuracy", \.termRecallAccuracy),
        ("Repair Marker Preservation Rate", \.repairMarkerPreservationRate),
        ("Repair Trigger Detection Rate", \.repairResolutionRate),
        ("Repair Exact Match Rate", \.repairExactMatchRate),
        ("Unintended Rewrite Rate", \.unintendedRewriteRate),
        ("Literal Repair Phrase Preservation Rate", \.literalRepairPhrasePreservationRate),
        ("Punctuation Artifact Rate", \.punctuationArtifactRate),
        ("Command Passthrough Coverage Rate", \.commandPassthroughCoverageRate),
        ("Command Passthrough Accuracy", \.commandPassthroughAccuracy),
        ("No-Speech False Insert Rate", \.noSpeechFalseInsertRate),
        ("p50 Latency (ms)", \.p50LatencyMS),
        ("p90 Latency (ms)", \.p90LatencyMS),
        ("p99 Latency (ms)", \.p99LatencyMS),
    ]
    let measured = Mirror(reflecting: pipeline.summary).children.compactMap(\.label)
        .filter { ["Rate", "Accuracy", "LatencyMS"].contains(where: $0.hasSuffix) }
    #expect(measured.count == labels.count, "a rate in the summary has no line in this list: \(measured)")
    var numbered = pipeline
    for (index, label) in labels.enumerated() {
        numbered.summary[keyPath: label.1] = Double(index + 1) / (label.0.hasSuffix("(ms)") ? 1 : 100)
    }
    let lines = Set(BenchmarkReportRenderer.render(manifest: manifest, raw: raw, pipeline: numbered, macSanity: mac)
        .components(separatedBy: .newlines))
    for (index, label) in labels.enumerated() {
        let value = label.0.hasSuffix("(ms)") ? "\(index + 1).0" : "\(index + 1).00%"
        #expect(lines.contains("- \(label.0): \(value)"))
    }

    manifest.evidenceTier = .scriptedTranscripts
    raw.evidenceTier = .scriptedTranscripts
    pipeline.evidenceTier = .scriptedTranscripts
    let smoke = BenchmarkReportRenderer.render(
        manifest: manifest, raw: raw, pipeline: pipeline, macSanity: BenchmarkRunner.defaultMacSanityChecklist()
    )
    try BenchmarkReportRenderer.validateRequiredLabels(in: smoke)
    #expect(smoke.prefix(420).contains("Speech recognition was not measured"))
    #expect(!smoke.contains("ASR"))
    #expect(!smoke.contains("Latency"))
    #expect(!smoke.contains("Coordinator End-to-End Replay"))
    #expect(!smoke.contains("fill-in-commit-sha"))
    #expect(smoke.contains("pending"))

}

@Test("Report validation fails if required labels are missing")
func reportValidationFailsWithoutRequiredLabels() {
    let report = "Labels alone are insufficient. " + BenchmarkReportRenderer.rawLabel + " " + BenchmarkReportRenderer.pipelineLabel
    do {
        try BenchmarkReportRenderer.validateRequiredLabels(in: report)
        Issue.record("Expected validation to throw when labels are missing.")
    } catch BenchmarkReportError.missingRequiredLabel(let label) {
        #expect(!label.isEmpty)
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}
