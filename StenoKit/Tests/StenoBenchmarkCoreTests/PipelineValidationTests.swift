import Testing
@testable import StenoBenchmarkCore
@testable import StenoKit

@Test("A passing score cannot hide a skipped clip or missing sample results")
func pipelineRejectsIncompleteRuns() {
    let thresholds = PipelineValidationThresholds(maxWERDelta: 0, maxCERDelta: 0, maxRegressedSamples: 0)
    var pipeline = makePipelineOutput(evidenceTier: .smokeFixture)
    var skipped = pipeline.samples[0]
    skipped.id = "missing"
    skipped.status = .skipped
    skipped.outcome = .unscored
    skipped.rawMetrics = nil
    skipped.cleanedMetrics = nil
    skipped.delta = nil
    pipeline.samples.append(skipped)
    pipeline.summary.totalSamples = 2
    pipeline.summary.unscored = 1
    #expect(throws: PipelineValidationError.self) {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
    }

    pipeline.samples = []
    pipeline.summary.totalSamples = 1
    pipeline.summary.unscored = 0
    #expect(throws: PipelineValidationError.self) {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
    }
}

@Test("Stored scores must agree with the transcripts and the totals")
func pipelineRejectsStaleScores() {
    let thresholds = PipelineValidationThresholds(maxWERDelta: 0, maxCERDelta: 0, maxRegressedSamples: 0)
    let original = makePipelineOutput(evidenceTier: .smokeFixture)
    var changed = original
    changed.samples[0].cleanedText = "entirely unrelated text"
    var missing = original
    missing.samples[0].rawText = nil
    var stale = original
    stale.summary.rawWER = 1
    var duplicate = original
    duplicate.samples += original.samples
    duplicate.summary.totalSamples = 2
    duplicate.summary.scoredSamples = 2
    duplicate.summary.unchanged = 2
    for pipeline in [changed, missing, stale, duplicate] {
        #expect(throws: PipelineValidationError.self) {
            try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        }
    }
}

@Test("A release needs every requested replay, in order, with a result and elapsed time")
func pipelineRequiresCompleteReplays() throws {
    let limits = PipelineValidationThresholds(maxWERDelta: 0, maxCERDelta: 0, maxRegressedSamples: 0)
    let pipeline = makePipelineOutput()
    try BenchmarkValidation.validatePipeline(pipeline, thresholds: limits)
    let first = pipeline.samples[0].coordinatorObservations[0]
    var failed = first
    failed.status = .failed
    var untimed = first
    untimed.latencyMS = -1
    var empty = first
    empty.insertResult = nil
    for (count, runs) in [(nil as Int?, [first]), (1, []), (2, [first]), (2, [first, first]),
                          (1, [failed]), (1, [untimed]), (1, [empty])] {
        var invalid = pipeline
        invalid.latencyIterations = count
        invalid.samples[0].coordinatorObservations = runs
        #expect(throws: PipelineValidationError.self) {
            try BenchmarkValidation.validatePipeline(invalid, thresholds: limits)
        }
    }
    #expect(throws: PipelineValidationError.self) {
        try BenchmarkValidation.validatePipeline(makePipelineOutput(artifactIdentity: nil), thresholds: limits)
    }
    let negative = PipelineValidationThresholds(maxWERDelta: 0, maxCERDelta: 0, maxRegressedSamples: -1)
    #expect(throws: PipelineValidationError.self) {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: negative)
    }
}

@Test("Keeping a meaningful filler exercises cleanup without requiring any deletion")
func pipelineRecognizesPreservationCoverage() throws {
    let limits = PipelineValidationThresholds(maxWERDelta: 0, maxCERDelta: 0, maxRegressedSamples: 0,
                                              maxUnintendedRewriteRate: 0)
    let text = "I like this"
    var pipeline = makePipelineOutput(fillerSamples: 0)
    let normalizer = TextNormalizer(policy: pipeline.normalizationPolicy)
    let lexicon = PersonalLexicon(entries: [])
    var manifest = BenchmarkManifest(
        benchmarkName: pipeline.benchmarkName, evidenceTier: pipeline.evidenceTier,
        hardwareProfile: pipeline.hardwareProfile,
        samples: [.init(id: "one", dataset: "fixture", audioPath: "one.wav", referenceText: text,
                        intentLabels: [.fillerMeaningBearing], preservedPhrases: ["like"])]
    )
    let metrics = BenchmarkScorer.score(reference: text, hypothesis: text, normalizer: normalizer)
    pipeline.samples[0].referenceText = text
    pipeline.samples[0].rawText = text
    pipeline.samples[0].cleanedText = text
    pipeline.samples[0].rawMetrics = metrics
    pipeline.samples[0].cleanedMetrics = metrics
    pipeline.samples[0].coordinatorObservations[0].insertResult?.insertedText = text
    pipeline.summary = BenchmarkRunner.aggregatePipeline(sampleResults: pipeline.samples, normalizer: normalizer,
                                                         lexicon: lexicon, manifest: manifest)
    try BenchmarkValidation.validatePipeline(pipeline, thresholds: limits, manifest: manifest, lexicon: lexicon)
    for phrases in [[], ["you know"], ["likelihood"]] {
        manifest.samples[0].preservedPhrases = phrases
        #expect(throws: PipelineValidationError.self) {
            try BenchmarkValidation.validatePipeline(pipeline, thresholds: limits, manifest: manifest, lexicon: lexicon)
        }
    }
}

@Test("Pipeline validation passes when deltas are within thresholds")
func pipelineValidationPassesWithinThresholds() throws {
    let pipeline = makePipelineOutput()
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0
    )

    try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
}

@Test("Pipeline validation fails when WER delta exceeds threshold")
func pipelineValidationFailsOnWERDelta() {
    let pipeline = makePipelineOutput(cleaned: "hel lo")
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected WER threshold validation failure.")
    } catch PipelineValidationError.werDeltaExceeded(let actual, let maxAllowed) {
        #expect(actual == 2)
        #expect(maxAllowed == 0.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when CER delta exceeds threshold")
func pipelineValidationFailsOnCERDelta() {
    let pipeline = makePipelineOutput(raw: "hallo", cleaned: "abcdf")
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected CER threshold validation failure.")
    } catch PipelineValidationError.cerDeltaExceeded(let actual, let maxAllowed) {
        #expect(actual == 0.8)
        #expect(maxAllowed == 0.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when regressed sample count exceeds threshold")
func pipelineValidationFailsOnRegressedSamples() {
    let pipeline = makePipelineOutput(cleaned: "wrong")
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 1.0,
        maxCERDelta: 1.0,
        maxRegressedSamples: 0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected regressed sample threshold validation failure.")
    } catch PipelineValidationError.regressedSamplesExceeded(let actual, let maxAllowed) {
        #expect(actual == 1)
        #expect(maxAllowed == 0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when required deltas are missing")
func pipelineValidationFailsOnMissingDeltas() {
    var pipeline = makePipelineOutput()
    pipeline.summary.werDelta = nil
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected missing metric validation failure.")
    } catch PipelineValidationError.missingMetric(let name) {
        #expect(name == "werDelta")
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation honors epsilon boundary")
func pipelineValidationHonorsEpsilon() throws {
    let pipeline = makePipelineOutput()
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: -1e-10,
        maxCERDelta: -1e-10,
        maxRegressedSamples: 0,
        epsilon: 0.000000001
    )

    try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
}

@Test("Pipeline validation fails when term recall accuracy drops below threshold")
func pipelineValidationFailsOnTermRecallAccuracy() {
    let pipeline = makePipelineOutput(
        termRecallAccuracy: 0.5,
        repairResolutionRate: 1.0,
        unintendedRewriteRate: 0.0,
        p90LatencyMS: 700,
        p99LatencyMS: 1_100
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0,
        minRepairResolutionRate: 1.0,
        maxUnintendedRewriteRate: 0.0,
        baselineP90LatencyMS: 650,
        maxP90RegressionRatio: 0.10,
        maxP90LatencyMS: 800,
        maxP99LatencyMS: 1_200
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected term recall validation failure.")
    } catch PipelineValidationError.termRecallAccuracyBelowThreshold(let actual, let minRequired) {
        #expect(actual == 0.5)
        #expect(minRequired == 1.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when unintended rewrite rate or latency exceed thresholds")
func pipelineValidationFailsOnRewriteRateAndLatency() {
    let pipeline = makePipelineOutput(
        termRecallAccuracy: 1.0,
        repairResolutionRate: 1.0,
        unintendedRewriteRate: 0.25,
        p90LatencyMS: 900,
        p99LatencyMS: 1_300
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0,
        minRepairResolutionRate: 1.0,
        maxUnintendedRewriteRate: 0.0,
        baselineP90LatencyMS: 700,
        maxP90RegressionRatio: 0.10,
        maxP90LatencyMS: 800,
        maxP99LatencyMS: 1_200
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected unintended rewrite validation failure.")
    } catch PipelineValidationError.unintendedRewriteRateExceeded(let actual, let maxAllowed) {
        #expect(actual == 0.25)
        #expect(maxAllowed == 0.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when literal preservation drops below threshold")
func pipelineValidationFailsOnLiteralPreservation() {
    let pipeline = makePipelineOutput(
        literalRepairPhrasePreservationRate: 0.5
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minLiteralRepairPhrasePreservationRate: 1.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected literal preservation validation failure.")
    } catch PipelineValidationError.literalRepairPhrasePreservationRateBelowThreshold(let actual, let minRequired) {
        #expect(actual == 0.5)
        #expect(minRequired == 1.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails when punctuation artifacts or no-speech false inserts exceed thresholds")
func pipelineValidationFailsOnPunctuationAndNoSpeech() {
    let pipeline = makePipelineOutput(
        punctuationArtifactRate: 0.25,
        noSpeechFalseInsertRate: 0.25
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        maxPunctuationArtifactRate: 0.0,
        maxNoSpeechFalseInsertRate: 0.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected punctuation artifact validation failure.")
    } catch PipelineValidationError.punctuationArtifactRateExceeded(let actual, let maxAllowed) {
        #expect(actual == 0.25)
        #expect(maxAllowed == 0.0)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails release-quality thresholds when filler coverage is empty")
func pipelineValidationFailsWhenFillerCoverageIsEmpty() {
    let pipeline = makePipelineOutput(
        fillerSamples: 0
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        maxUnintendedRewriteRate: 0.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected empty filler coverage validation failure.")
    } catch PipelineValidationError.missingMetric(let name) {
        #expect(name == "filler removal or preservation coverage")
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation rejects release thresholds for smoke fixture evidence tier")
func pipelineValidationRejectsReleaseThresholdsForSmokeFixture() {
    let pipeline = makePipelineOutput(
        evidenceTier: .smokeFixture
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0,
        minRepairResolutionRate: 1.0,
        maxUnintendedRewriteRate: 0.0,
        baselineP90LatencyMS: 700,
        maxP90RegressionRatio: 0.10,
        maxP90LatencyMS: 800,
        maxP99LatencyMS: 1_200
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected smoke fixture release-threshold validation failure.")
    } catch PipelineValidationError.releaseSignoffRequired(let actualTier) {
        #expect(actualTier == .smokeFixture)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation rejects release evidence without reproducible artifact identity")
func pipelineValidationRejectsMissingArtifactIdentity() {
    let pipeline = makePipelineOutput(
        artifactIdentity: nil
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected missing artifact identity validation failure.")
    } catch PipelineValidationError.artifactIdentityIncomplete(let missingFields) {
        #expect(missingFields.contains("runtime.identity"))
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation rejects release evidence produced from a dirty tree")
func pipelineValidationRejectsDirtyArtifactIdentity() {
    var dirtyIdentity = validArtifactIdentity
    dirtyIdentity.appTreeIsDirty = true
    let pipeline = makePipelineOutput(
        artifactIdentity: dirtyIdentity
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected dirty artifact identity validation failure.")
    } catch PipelineValidationError.artifactGeneratedFromDirtyTree {
        // Expected.
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation uses compatibility-matrix latency budgets for release signoff")
func pipelineValidationUsesCompatibilityMatrixLatencyBudgets() {
    let pipeline = makePipelineOutput(
        evidenceTier: .releaseSignoff,
        termRecallAccuracy: 1.0,
        repairResolutionRate: 1.0,
        unintendedRewriteRate: 0.0,
        p90LatencyMS: 850,
        p99LatencyMS: 1_250
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0,
        minRepairResolutionRate: 1.0,
        maxUnintendedRewriteRate: 0.0
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected compatibility-matrix latency validation failure.")
    } catch PipelineValidationError.p99LatencyExceeded(let actual, let maxAllowed) {
        #expect(actual == 1_250)
        #expect(maxAllowed == 1_200)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("Pipeline validation fails command passthrough threshold when coverage is zero")
func pipelineValidationFailsCommandThresholdWithoutCoverage() {
    let pipeline = makePipelineOutput(
        commandPassthroughAccuracy: nil,
        commandPassthroughCoverageRate: 0.0,
        noSpeechFalseInsertRate: 0.0,
        p90LatencyMS: 800,
        p99LatencyMS: 1_100
    )
    let thresholds = PipelineValidationThresholds(
        maxWERDelta: 0.0,
        maxCERDelta: 0.0,
        maxRegressedSamples: 0,
        minTermRecallAccuracy: 1.0,
        minRepairResolutionRate: 1.0,
        maxUnintendedRewriteRate: 0.0,
        minCommandPassthroughAccuracy: 1.0,
        maxNoSpeechFalseInsertRate: 0.0,
        maxP90LatencyMS: 1_100,
        maxP99LatencyMS: 1_200
    )

    do {
        try BenchmarkValidation.validatePipeline(pipeline, thresholds: thresholds)
        Issue.record("Expected command passthrough coverage validation failure.")
    } catch PipelineValidationError.missingMetric(let name) {
        #expect(name == "commandPassthroughCoverageRate")
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

private func makePipelineOutput(
    raw: String = "hello",
    cleaned: String = "hello",
    evidenceTier: BenchmarkEvidenceTier = .releaseSignoff,
    termRecallAccuracy: Double? = 1.0,
    repairResolutionRate: Double? = 1.0,
    unintendedRewriteRate: Double? = 0.0,
    literalRepairPhrasePreservationRate: Double? = 1.0,
    punctuationArtifactRate: Double? = 0.0,
    commandPassthroughAccuracy: Double? = 1.0,
    commandPassthroughCoverageRate: Double? = 1.0,
    noSpeechFalseInsertRate: Double? = 0.0,
    p50LatencyMS: Double? = 650,
    p90LatencyMS: Double? = 700,
    p99LatencyMS: Double? = 1_100,
    fillerSamples: Int = 1,
    artifactIdentity: BenchmarkArtifactIdentity? = validArtifactIdentity
) -> PipelineOutput {
    let normalizer = TextNormalizer(policy: .init())
    let rawMetrics = BenchmarkScorer.score(reference: "hello", hypothesis: raw, normalizer: normalizer)
    let cleanedMetrics = BenchmarkScorer.score(reference: "hello", hypothesis: cleaned, normalizer: normalizer)
    let werDelta = cleanedMetrics.wer - rawMetrics.wer
    let cerDelta = cleanedMetrics.cer - rawMetrics.cer
    let regressed = werDelta > 0 || cerDelta > 0 ? 1 : 0
    let summary = PipelineAggregate(
        totalSamples: 1,
        scoredSamples: 1,
        rawWER: rawMetrics.wer,
        rawCER: rawMetrics.cer,
        cleanedWER: cleanedMetrics.wer,
        cleanedCER: cleanedMetrics.cer,
        werDelta: werDelta,
        cerDelta: cerDelta,
        improved: 0,
        unchanged: 1 - regressed,
        regressed: regressed,
        unscored: 0,
        termRecallAccuracy: termRecallAccuracy,
        repairResolutionRate: repairResolutionRate,
        unintendedRewriteRate: unintendedRewriteRate,
        literalRepairPhrasePreservationRate: literalRepairPhrasePreservationRate,
        punctuationArtifactRate: punctuationArtifactRate,
        commandPassthroughAccuracy: commandPassthroughAccuracy,
        commandPassthroughCoverageRate: commandPassthroughCoverageRate,
        noSpeechFalseInsertRate: noSpeechFalseInsertRate,
        p50LatencyMS: p50LatencyMS,
        p90LatencyMS: p90LatencyMS,
        p99LatencyMS: p99LatencyMS,
        lexicon: .init(
            totalAppliedEdits: 0,
            editsMatchingReference: 0,
            editsNotMatchingReference: 0,
            referenceMatchAccuracy: nil
        ),
        fillerImpact: .init(
            samplesWithFillerRemovals: fillerSamples,
            totalRemovedFillers: fillerSamples,
            rawWEROnFillerSamples: fillerSamples > 0 ? 0.1 : nil,
            cleanedWEROnFillerSamples: fillerSamples > 0 ? 0.1 : nil,
            deltaWEROnFillerSamples: fillerSamples > 0 ? 0.0 : nil,
            improved: 0,
            unchanged: fillerSamples,
            regressed: 0
        )
    )

    let sample = PipelineSampleResult(
        id: "one", dataset: "fixture", referenceText: "hello", rawText: raw, cleanedText: cleaned,
        status: .success, errorMessage: nil, edits: [], removedFillers: [],
        rawMetrics: rawMetrics, cleanedMetrics: cleanedMetrics,
        delta: .init(werDelta: werDelta, cerDelta: cerDelta),
        outcome: regressed == 0 ? .unchanged : .regressed,
        coordinatorObservations: evidenceTier == .releaseSignoff ? [
            .init(iteration: 1, latencyMS: 650, status: .success,
                  insertResult: .init(status: .inserted, method: .direct, insertedText: cleaned, copyIsConcealed: nil), errorMessage: nil)
        ] : []
    )
    return PipelineOutput(
        benchmarkName: "Validation Fixture",
        evidenceTier: evidenceTier,
        hardwareProfile: .init(chipClass: .m5Pro, memoryGB: 64, modelID: .largeV3Turbo),
        runtime: .init(identity: artifactIdentity),
        whisperConfiguration: .init(
            whisperCLIPath: "/tmp/whisper-cli",
            modelPath: "/tmp/model.bin",
            additionalArguments: ["-t", "6", "--suppress-nst", "--vad", "--vad-model", "/tmp/vad.bin"],
            defaultLanguageHint: "en-US"
        ),
        profile: .init(
            name: "benchmark-local",
            tone: .natural,
            structureMode: .natural,
            fillerPolicy: .balanced,
            commandPolicy: .passthrough
        ),
        lexiconEntryCount: 0,
        latencyIterations: evidenceTier == .releaseSignoff ? 1 : nil,
        normalizationPolicy: .init(),
        summary: summary,
        samples: [sample]
    )
}

private let validArtifactIdentity = BenchmarkArtifactIdentity(
    appCommitSHA: "fixture-commit",
    appTreeIsDirty: false,
    engineCommitSHA: "fixture-engine-commit",
    manifestSHA256: String(repeating: "1", count: 64),
    audioSetSHA256: String(repeating: "2", count: 64),
    whisperCLISHA256: String(repeating: "3", count: 64),
    modelSHA256: String(repeating: "4", count: 64),
    vadModelSHA256: String(repeating: "5", count: 64)
)
