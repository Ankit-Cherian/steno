import Foundation
import Testing
@testable import StenoBenchmarkCore
@testable import StenoKit

@Test("Scorer normalizes punctuation and case for equivalent text")
func scorerNormalizesEquivalentText() {
    let policy = NormalizationPolicy(
        lowercase: true,
        collapseWhitespace: true,
        trimWhitespace: true,
        stripPunctuation: true,
        keepApostrophes: true
    )
    let normalizer = TextNormalizer(policy: policy)

    let metrics = BenchmarkScorer.score(
        reference: "Hello, WORLD!",
        hypothesis: "hello world",
        normalizer: normalizer
    )

    #expect(metrics.wer == 0)
    #expect(metrics.cer == 0)
}

@Test("Scorer computes WER from token edits")
func scorerComputesWER() {
    let normalizer = TextNormalizer(policy: NormalizationPolicy())
    let metrics = BenchmarkScorer.score(
        reference: "hello world",
        hypothesis: "hello there",
        normalizer: normalizer
    )

    #expect(metrics.wordEdits == 1)
    #expect(metrics.wordReferenceCount == 2)
    #expect(metrics.wer == 0.5)
}

@Test("Percentile helper uses nearest-rank policy")
func percentileHelperNearestRank() {
    let values = [10, 20, 30, 40]

    #expect(BenchmarkScorer.percentile(values, percentile: 0.5) == 20)
    #expect(BenchmarkScorer.percentile(values, percentile: 0.9) == 40)
}

@Test("Pipeline run computes cleaned improvements and lexicon/filler summaries")
func pipelineRunComputesExpectedSummaries() async throws {
    let manifest = BenchmarkManifest(
        benchmarkName: "Fixture Benchmark",
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "audio.wav",
                referenceText: "Steno testing"
            )
        ]
    )

    let samples = [
        RawEngineSampleResult(
            id: "sample-1", dataset: "fixture", audioPath: "audio.wav", referenceText: "Steno testing",
            hypothesisText: "um stenoh testing", languageHint: "en", status: .success, errorMessage: nil,
            elapsedMS: 100, audioDurationMS: 200, rtf: 0.5,
            metrics: BenchmarkScorer.score(reference: "Steno testing", hypothesis: "um stenoh testing",
                                            normalizer: TextNormalizer(policy: manifest.scoring.normalization))
        )
    ]
    let rawOutput = RawEngineOutput(
        benchmarkName: "Fixture Benchmark",
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: "/tmp/whisper-cli",
            modelPath: "/tmp/model.bin"
        ),
        summary: BenchmarkRunner.aggregateRaw(samples),
        datasetBreakdown: BenchmarkRunner.aggregateRawByDataset(samples),
        samples: samples
    )

    let profile = StyleProfile(
        name: "benchmark-local",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )
    let lexicon = PersonalLexicon(entries: [.init(term: "stenoh", preferred: "Steno", scope: .global)])

    func run(_ raw: RawEngineOutput) async -> PipelineOutput {
        await BenchmarkRunner.runPipeline(
            manifest: manifest, rawOutput: raw, configuration: .init(profile: profile, lexicon: lexicon)
        )
    }
    let output = await run(rawOutput)
    #expect(output.summary.scoredSamples == 1)
    #expect(output.summary.improved == 1)
    #expect(output.summary.regressed == 0)
    #expect(output.summary.lexicon.totalAppliedEdits == 1)
    #expect(output.summary.fillerImpact.samplesWithFillerRemovals == 0)
    try BenchmarkValidation.validateReportInputs(manifest: manifest, raw: rawOutput, pipeline: output)
    var other = rawOutput
    other.samples[0].hypothesisText = "another run"
    #expect(throws: PipelineValidationError.self) {
        try BenchmarkValidation.validateReportInputs(manifest: manifest, raw: other, pipeline: output)
    }

    var cached = rawOutput
    cached.samples[0].metrics = output.samples[0].cleanedMetrics
    let rescored = await run(cached)
    #expect(rescored.summary.rawWER == output.summary.rawWER)
    #expect(rescored.summary.improved == 1)

    var duplicate = rawOutput
    duplicate.samples += rawOutput.samples
    var mismatched = rawOutput
    mismatched.samples[0].audioPath = "other.wav"
    var wrongTruth = rawOutput
    wrongTruth.samples[0].referenceText = "An unrelated reference"
    for invalid in [duplicate, mismatched, wrongTruth] {
        let result = await run(invalid)
        #expect(result.summary.scoredSamples == 0)
        #expect(result.samples.first?.outcome == .unscored)
        #expect(result.summary.termRecallAccuracy == nil)
        #expect(result.summary.unintendedRewriteRate == nil)
    }
}

@Test("One lost phrase counts once, and tests without a target never score 100 percent")
func pipelineChecksIntendedWords() {
    let normalizer = TextNormalizer(policy: .init())
    let reference = "I like this"
    let before = BenchmarkScorer.score(reference: reference, hypothesis: reference, normalizer: normalizer)
    func score(_ label: BenchmarkIntentLabel, phrases: [String], cleaned: String) -> PipelineAggregate {
        let sample = BenchmarkSample(id: "one", dataset: "test", audioPath: "one.wav",
                                     referenceText: reference, intentLabels: [label], preservedPhrases: phrases)
        let after = BenchmarkScorer.score(reference: reference, hypothesis: cleaned, normalizer: normalizer)
        let delta = PipelineSampleDelta(raw: before, cleaned: after)
        let row = PipelineSampleResult(
            id: sample.id, dataset: sample.dataset, referenceText: reference, rawText: reference, cleanedText: cleaned,
            status: .success, errorMessage: nil, edits: [], removedFillers: [], rawMetrics: before, cleanedMetrics: after,
            delta: delta, outcome: delta.outcome
        )
        return BenchmarkRunner.aggregatePipeline(sampleResults: [row], normalizer: normalizer,
                                                 lexicon: .init(entries: []), manifest: .init(samples: [sample]))
    }
    let dropped = score(.literal, phrases: ["like"], cleaned: "I this")
    #expect(dropped.unintendedRewriteRate == 1)
    #expect(dropped.literalRepairPhrasePreservationRate == 0)
    #expect(score(.literal, phrases: [], cleaned: "").literalRepairPhrasePreservationRate == nil)
    #expect(score(.termRecall, phrases: [], cleaned: "").termRecallAccuracy == nil)
    #expect(score(.fillerMeaningBearing, phrases: ["like"], cleaned: reference).unintendedRewriteRate == 0)
    #expect(score(.noSpeech, phrases: [], cleaned: "").noSpeechFalseInsertRate == nil)
}

@Test("Pipeline run computes term recovery repair resolution and rewrite metrics")
func pipelineRunComputesAdvancedQualityMetrics() async {
    let manifest = BenchmarkManifest(
        benchmarkName: "Advanced Fixture Benchmark",
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "audio.wav",
                referenceText: "I said TURSO",
                intentLabels: [.repair]
            )
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Advanced Fixture Benchmark",
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: "/tmp/whisper-cli",
            modelPath: "/tmp/model.bin"
        ),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 0.5,
            cer: 0.2,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "audio.wav",
                referenceText: "I said TURSO",
                hypothesisText: "I said John, I mean, Terso",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 10_000,
                rtf: 0.25,
                metrics: nil
            )
        ]
    )

    let profile = StyleProfile(
        name: "benchmark-local",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )
    let lexicon = PersonalLexicon(entries: [
        .init(term: "TURSO", preferred: "TURSO", scope: .global, phoneticRecovery: .properNounEnglish)
    ])

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(profile: profile, lexicon: lexicon)
    )

    #expect(output.summary.termRecallAccuracy == 1)
    #expect(output.summary.repairMarkerPreservationRate == 1)
    #expect(output.summary.repairResolutionRate == 1)
    #expect(output.summary.repairExactMatchRate == 1)
    #expect(output.summary.unintendedRewriteRate == 0)
    #expect(output.summary.p90LatencyMS == nil)
    #expect(output.summary.p99LatencyMS == nil)
}

@Test("Pipeline run flags punctuation whitespace and sentence casing artifacts")
func pipelineRunFlagsPunctuationWhitespaceAndSentenceCasingArtifacts() async {
    let samples: [BenchmarkSample] = [
        .init(id: "double-space", dataset: "artifact", audioPath: "double.wav", referenceText: "hello world"),
        .init(id: "comma-question", dataset: "artifact", audioPath: "comma-question.wav", referenceText: "hello?"),
        .init(id: "period-comma", dataset: "artifact", audioPath: "period-comma.wav", referenceText: "hello."),
        .init(id: "lowercase-boundary", dataset: "artifact", audioPath: "lowercase.wav", referenceText: "Hello. World"),
        .init(id: "clean", dataset: "artifact", audioPath: "clean.wav", referenceText: "Hello world"),
    ]
    let manifest = BenchmarkManifest(
        benchmarkName: "Artifact Fixture",
        samples: samples
    )
    let rawOutput = RawEngineOutput(
        benchmarkName: "Artifact Fixture",
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: "/tmp/whisper-cli",
            modelPath: "/tmp/model.bin"
        ),
        summary: .init(
            totalSamples: samples.count,
            succeeded: samples.count,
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
        samples: [
            .init(
                id: "double-space",
                dataset: "artifact",
                audioPath: "double.wav",
                referenceText: "hello world",
                hypothesisText: "hello  world",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 100,
                audioDurationMS: 200,
                rtf: 0.5,
                metrics: nil
            ),
            .init(
                id: "comma-question",
                dataset: "artifact",
                audioPath: "comma-question.wav",
                referenceText: "hello?",
                hypothesisText: "hello,?",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 100,
                audioDurationMS: 200,
                rtf: 0.5,
                metrics: nil
            ),
            .init(
                id: "period-comma",
                dataset: "artifact",
                audioPath: "period-comma.wav",
                referenceText: "hello.",
                hypothesisText: "hello.,",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 100,
                audioDurationMS: 200,
                rtf: 0.5,
                metrics: nil
            ),
            .init(
                id: "lowercase-boundary",
                dataset: "artifact",
                audioPath: "lowercase.wav",
                referenceText: "Hello. World",
                hypothesisText: "Hello. world",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 100,
                audioDurationMS: 200,
                rtf: 0.5,
                metrics: nil
            ),
            .init(
                id: "clean",
                dataset: "artifact",
                audioPath: "clean.wav",
                referenceText: "Hello world",
                hypothesisText: "Hello world",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 100,
                audioDurationMS: 200,
                rtf: 0.5,
                metrics: nil
            ),
        ]
    )

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(
            profile: .init(
                name: "artifact-fixture",
                tone: .natural,
                structureMode: .natural,
                fillerPolicy: .minimal,
                commandPolicy: .passthrough
            ),
            lexicon: .init(entries: [])
        )
    )

    #expect(output.summary.punctuationArtifactRate == 0.8)
}

@Test("Pipeline run does not count command passthrough failures as unintended rewrites")
func pipelineRunCommandFailureDoesNotInflateRewriteRate() async throws {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("benchmark-command-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let audioURL = tempDir.appendingPathComponent("command.wav")
    try Data().write(to: audioURL)

    let scriptURL = tempDir.appendingPathComponent("fake-whisper.sh")
    try """
    #!/bin/sh
    output_base=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-of" ]; then
        output_base="$arg"
      fi
      prev="$arg"
    done
    printf "Bill Target.\\n" > "${output_base}.txt"
    exit 0
    """.write(to: scriptURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: Int16(0o755))],
        ofItemAtPath: scriptURL.path
    )

    let manifest = BenchmarkManifest(
        benchmarkName: "Command Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        samples: [
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech,
                intentLabels: [.command],
                appContextPreset: .ide
            )
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Command Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: scriptURL.path,
            modelPath: tempDir.appendingPathComponent("fake-model.bin").path
        ),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 1,
            cer: 1,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                hypothesisText: "Build target.",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            )
        ]
    )

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(
            profile: .init(
                name: "benchmark-local",
                tone: .natural,
                structureMode: .natural,
                fillerPolicy: .balanced,
                commandPolicy: .passthrough
            ),
            lexicon: .init(entries: []),
            manifestPath: tempDir.path
        )
    )

    #expect(output.summary.commandPassthroughAccuracy == nil)
    #expect(output.summary.commandPassthroughCoverageRate == 0)
    #expect(output.summary.unintendedRewriteRate == 0)
}

@Test("Pipeline command coverage follows coordinator replay localOnly passthrough")
func pipelineRunCommandCoverageUsesCoordinatorReplayContract() async throws {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("benchmark-command-coverage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let audioURL = tempDir.appendingPathComponent("command.wav")
    try Data().write(to: audioURL)

    let scriptURL = tempDir.appendingPathComponent("fake-whisper.sh")
    try """
    #!/bin/sh
    output_base=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-of" ]; then
        output_base="$arg"
      fi
      prev="$arg"
    done
    printf "/build target\\n" > "${output_base}.txt"
    exit 0
    """.write(to: scriptURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: Int16(0o755))],
        ofItemAtPath: scriptURL.path
    )

    let manifest = BenchmarkManifest(
        benchmarkName: "Command Coverage Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        samples: [
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech,
                intentLabels: [.command],
                appContextPreset: .ide
            )
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Command Coverage Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: scriptURL.path,
            modelPath: tempDir.appendingPathComponent("fake-model.bin").path
        ),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 1,
            cer: 1,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                hypothesisText: "Build target.",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            )
        ]
    )

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(
            profile: .init(
                name: "benchmark-local",
                tone: .natural,
                structureMode: .natural,
                fillerPolicy: .balanced,
                commandPolicy: .passthrough
            ),
            lexicon: .init(entries: []),
            manifestPath: tempDir.path
        )
    )

    #expect(output.summary.commandPassthroughCoverageRate == 1)
    #expect(output.summary.commandPassthroughAccuracy == 1)
}

@Test("Pipeline run tracks repair detection separately from exact match")
func pipelineRunSeparatesRepairDetectionFromExactMatch() async {
    let manifest = BenchmarkManifest(
        benchmarkName: "Repair Detection Fixture",
        samples: [
            .init(
                id: "repair",
                dataset: "repair-intent",
                audioPath: "repair.wav",
                referenceText: "Call Jane",
                intentLabels: [.repair]
            )
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Repair Detection Fixture",
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: "/tmp/whisper-cli",
            modelPath: "/tmp/model.bin"
        ),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 0.5,
            cer: 0.2,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "repair",
                dataset: "repair-intent",
                audioPath: "repair.wav",
                referenceText: "Call Jane",
                hypothesisText: "Call Bob, delete that, Gene",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            )
        ]
    )

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(
            profile: .init(
                name: "benchmark-local",
                tone: .natural,
                structureMode: .natural,
                fillerPolicy: .balanced,
                commandPolicy: .passthrough
            ),
            lexicon: .init(entries: [])
        )
    )

    #expect(output.summary.repairMarkerPreservationRate == 1)
    #expect(output.summary.repairResolutionRate == 1)
    #expect(output.summary.repairExactMatchRate == 0)
}

@Test("Release signoff pipeline measures coordinator stop-to-insert latency")
func releaseSignoffPipelineMeasuresCoordinatorLatency() async throws {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("benchmark-latency-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let audioURL = tempDir.appendingPathComponent("sample.wav")
    try Data().write(to: audioURL)

    let scriptURL = tempDir.appendingPathComponent("fake-whisper.sh")
    try """
    #!/bin/sh
    output_base=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-of" ]; then
        output_base="$arg"
      fi
      prev="$arg"
    done
    printf "send it to John scratch that Jane and ping terso\\n" > "${output_base}.txt"
    exit 0
    """.write(to: scriptURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: Int16(0o755))],
        ofItemAtPath: scriptURL.path
    )

    let manifest = BenchmarkManifest(
        benchmarkName: "Release Signoff Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "sample.wav",
                referenceText: "send it to Jane and ping TURSO",
                audioDurationMS: 10_000
            )
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Release Signoff Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: scriptURL.path,
            modelPath: tempDir.appendingPathComponent("fake-model.bin").path
        ),
        summary: .init(
            totalSamples: 1,
            succeeded: 1,
            failed: 0,
            failureRate: 0,
            wer: 0.5,
            cer: 0.2,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "sample-1",
                dataset: "fixture",
                audioPath: "sample.wav",
                referenceText: "send it to Jane and ping TURSO",
                hypothesisText: "send it to John scratch that Jane and ping terso",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 10_000,
                rtf: 0.25,
                metrics: nil
            )
        ]
    )

    let profile = StyleProfile(
        name: "benchmark-local",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )
    let lexicon = PersonalLexicon(entries: [
        .init(term: "TURSO", preferred: "TURSO", scope: .global, phoneticRecovery: .properNounEnglish)
    ])

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(profile: profile, lexicon: lexicon, manifestPath: tempDir.path)
    )

    #expect(output.summary.p90LatencyMS != nil)
    #expect(output.summary.p99LatencyMS != nil)
    let observation = try #require(output.samples[0].coordinatorObservations.first)
    #expect(observation.timingBreakdownMS?.transcriptionMS != nil)
}

@Test("Interrupted benchmark replays remove temporary data and keep the input")
func interruptedBenchmarkReplay() async throws {
    struct Interrupted: Error {}
    let files = FileManager.default
    let source = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let content = Data("fixture".utf8)
    try content.write(to: source, options: .withoutOverwriting)
    defer { try? files.removeItem(at: source) }

    var root: URL?
    do {
        try await BenchmarkReplay.run(source: source) { replay in
            let copy = try await replay.endCapture(sessionID: UUID())
            root = copy.deletingLastPathComponent().deletingLastPathComponent()
            #expect(try Data(contentsOf: copy) == content)
            throw Interrupted()
        }
        Issue.record("Expected the interruption to propagate")
    } catch is Interrupted {}
    let directory = try #require(root)
    #expect(!files.fileExists(atPath: directory.path))
    #expect(try Data(contentsOf: source) == content)
}

@Test("Release signoff pipeline computes literal command no-speech punctuation and multi-iteration latency metrics")
func releaseSignoffPipelineComputesExtendedMetrics() async throws {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("benchmark-extended-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let sampleFileNames = [
        "repair.wav",
        "literal.wav",
        "command.wav",
        "artifact.wav",
        "nospeech.wav",
    ]
    for fileName in sampleFileNames {
        try Data().write(to: tempDir.appendingPathComponent(fileName))
    }

    let scriptURL = tempDir.appendingPathComponent("fake-whisper.sh")
    try """
    #!/bin/sh
    input_file=""
    output_base=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-f" ]; then
        input_file="$arg"
      fi
      if [ "$prev" = "-of" ]; then
        output_base="$arg"
      fi
      prev="$arg"
    done
    case "$(basename "$input_file")" in
      repair.wav)
        text="send it to John scratch that Jane"
        ;;
      literal.wav)
        text="type scratch that literally"
        ;;
      command.wav)
        text="/build target"
        ;;
      artifact.wav)
        text="hello ,"
        ;;
      nospeech.wav)
        text="   "
        ;;
      *)
        text="unknown"
        ;;
    esac
    printf "%s\\n" "$text" > "${output_base}.txt"
    exit 0
    """.write(to: scriptURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: Int16(0o755))],
        ofItemAtPath: scriptURL.path
    )

    let manifest = BenchmarkManifest(
        benchmarkName: "Extended Release Signoff Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        samples: [
            .init(
                id: "repair",
                dataset: "targeted",
                audioPath: "repair.wav",
                referenceText: "send it to Jane",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech,
                intentLabels: [.repair]
            ),
            .init(
                id: "literal",
                dataset: "targeted",
                audioPath: "literal.wav",
                referenceText: "type scratch that literally",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech,
                intentLabels: [.literal],
                preservedPhrases: ["scratch that"]
            ),
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech,
                intentLabels: [.command],
                appContextPreset: .ide
            ),
            .init(
                id: "artifact",
                dataset: "targeted",
                audioPath: "artifact.wav",
                referenceText: "hello",
                audioDurationMS: 1_000,
                audioSource: .syntheticSpeech
            ),
            .init(
                id: "nospeech",
                dataset: "targeted",
                audioPath: "nospeech.wav",
                referenceText: "",
                audioDurationMS: 1_000,
                audioSource: .syntheticSilence,
                intentLabels: [.noSpeech]
            ),
        ]
    )

    let rawOutput = RawEngineOutput(
        benchmarkName: "Extended Release Signoff Fixture",
        evidenceTier: .releaseSignoff,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        manifestSchemaVersion: manifest.schemaVersion,
        normalizationPolicy: manifest.scoring.normalization,
        whisperConfiguration: .init(
            whisperCLIPath: scriptURL.path,
            modelPath: tempDir.appendingPathComponent("fake-model.bin").path
        ),
        summary: .init(
            totalSamples: 5,
            succeeded: 4,
            failed: 1,
            failureRate: 0.2,
            wer: 0.25,
            cer: 0.1,
            meanLatencyMS: 720,
            p50LatencyMS: 720,
            p90LatencyMS: 720,
            p99LatencyMS: 720,
            meanRTF: 0.25
        ),
        datasetBreakdown: [:],
        samples: [
            .init(
                id: "repair",
                dataset: "targeted",
                audioPath: "repair.wav",
                referenceText: "send it to Jane",
                hypothesisText: "send it to John, scratch that, Jane",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            ),
            .init(
                id: "literal",
                dataset: "targeted",
                audioPath: "literal.wav",
                referenceText: "type scratch that literally",
                hypothesisText: "type scratch that literally",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            ),
            .init(
                id: "command",
                dataset: "targeted",
                audioPath: "command.wav",
                referenceText: "/build target",
                hypothesisText: "/build target",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            ),
            .init(
                id: "artifact",
                dataset: "targeted",
                audioPath: "artifact.wav",
                referenceText: "hello",
                hypothesisText: "hello ,",
                languageHint: "en",
                status: .success,
                errorMessage: nil,
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            ),
            .init(
                id: "nospeech",
                dataset: "targeted",
                audioPath: "nospeech.wav",
                referenceText: "",
                hypothesisText: nil,
                languageHint: "en",
                status: .failed,
                errorMessage: "Expected no speech from coordinator run.",
                elapsedMS: 720,
                audioDurationMS: 1_000,
                rtf: 0.25,
                metrics: nil
            ),
        ]
    )

    let profile = StyleProfile(
        name: "benchmark-local",
        tone: .natural,
        structureMode: .natural,
        fillerPolicy: .balanced,
        commandPolicy: .passthrough
    )

    let output = await BenchmarkRunner.runPipeline(
        manifest: manifest,
        rawOutput: rawOutput,
        configuration: .init(
            profile: profile,
            lexicon: .init(entries: []),
            manifestPath: tempDir.path,
            latencyIterations: 3
        )
    )

    #expect(output.summary.repairMarkerPreservationRate == 1)
    #expect(output.summary.repairResolutionRate == 1)
    #expect(output.summary.repairExactMatchRate == 1)
    #expect(output.summary.commandPassthroughCoverageRate == 1)
    #expect(output.summary.literalRepairPhrasePreservationRate == 1)
    #expect(output.summary.commandPassthroughAccuracy == 1)
    #expect(output.summary.noSpeechFalseInsertRate == 0)
    #expect(output.summary.punctuationArtifactRate == 0.25)
    #expect(output.summary.p50LatencyMS != nil)
    #expect(output.summary.p90LatencyMS != nil)
    #expect(output.summary.p99LatencyMS != nil)

    let commandSample = try #require(output.samples.first(where: { $0.id == "command" }))
    #expect(commandSample.coordinatorObservations.count == 3)
    #expect(commandSample.coordinatorObservations.allSatisfy { $0.insertResult?.insertedText == "/build target" })

    let noSpeechSample = try #require(output.samples.first(where: { $0.id == "nospeech" }))
    #expect(noSpeechSample.coordinatorObservations.count == 3)
    #expect(noSpeechSample.coordinatorObservations.allSatisfy { $0.insertResult?.status == .noSpeech })

    var incomplete = output.samples
    let command = try #require(incomplete.firstIndex { $0.id == commandSample.id })
    incomplete[command].coordinatorObservations[1] = .init(
        iteration: 2, latencyMS: nil, status: .failed, insertResult: nil, errorMessage: "Interrupted"
    )
    let summary = BenchmarkRunner.aggregatePipeline(
        sampleResults: incomplete, normalizer: .init(policy: manifest.scoring.normalization),
        lexicon: .init(entries: []), manifest: manifest
    )
    #expect(summary.commandPassthroughCoverageRate == 0)
    #expect(summary.commandPassthroughAccuracy == nil)
    #expect(summary.p90LatencyMS == nil)
}
