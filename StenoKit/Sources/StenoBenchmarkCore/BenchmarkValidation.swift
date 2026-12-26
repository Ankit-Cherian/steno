import Foundation
import StenoKit

public struct PipelineValidationThresholds: Sendable {
    public var maxWERDelta: Double
    public var maxCERDelta: Double
    public var maxRegressedSamples: Int
    public var minTermRecallAccuracy: Double?
    public var minRepairResolutionRate: Double?
    public var maxUnintendedRewriteRate: Double?
    public var minLiteralRepairPhrasePreservationRate: Double?
    public var maxPunctuationArtifactRate: Double?
    public var minCommandPassthroughAccuracy: Double?
    public var maxNoSpeechFalseInsertRate: Double?
    public var baselineP90LatencyMS: Double?
    public var maxP90RegressionRatio: Double?
    public var maxP90LatencyMS: Double?
    public var maxP99LatencyMS: Double?
    public var epsilon: Double

    public init(
        maxWERDelta: Double,
        maxCERDelta: Double,
        maxRegressedSamples: Int,
        minTermRecallAccuracy: Double? = nil,
        minRepairResolutionRate: Double? = nil,
        maxUnintendedRewriteRate: Double? = nil,
        minLiteralRepairPhrasePreservationRate: Double? = nil,
        maxPunctuationArtifactRate: Double? = nil,
        minCommandPassthroughAccuracy: Double? = nil,
        maxNoSpeechFalseInsertRate: Double? = nil,
        baselineP90LatencyMS: Double? = nil,
        maxP90RegressionRatio: Double? = nil,
        maxP90LatencyMS: Double? = nil,
        maxP99LatencyMS: Double? = nil,
        epsilon: Double = 1e-12
    ) {
        self.maxWERDelta = maxWERDelta
        self.maxCERDelta = maxCERDelta
        self.maxRegressedSamples = maxRegressedSamples
        self.minTermRecallAccuracy = minTermRecallAccuracy
        self.minRepairResolutionRate = minRepairResolutionRate
        self.maxUnintendedRewriteRate = maxUnintendedRewriteRate
        self.minLiteralRepairPhrasePreservationRate = minLiteralRepairPhrasePreservationRate
        self.maxPunctuationArtifactRate = maxPunctuationArtifactRate
        self.minCommandPassthroughAccuracy = minCommandPassthroughAccuracy
        self.maxNoSpeechFalseInsertRate = maxNoSpeechFalseInsertRate
        self.baselineP90LatencyMS = baselineP90LatencyMS
        self.maxP90RegressionRatio = maxP90RegressionRatio
        self.maxP90LatencyMS = maxP90LatencyMS
        self.maxP99LatencyMS = maxP99LatencyMS
        self.epsilon = max(0, epsilon)
    }
}

public enum PipelineValidationError: Error, LocalizedError {
    case incompleteRun(scored: Int, expected: Int)
    case inconsistentEvidence(String)
    case invalidThreshold(String)
    case missingMetric(name: String)
    case releaseSignoffRequired(actualTier: BenchmarkEvidenceTier)
    case artifactIdentityIncomplete(missingFields: [String])
    case artifactGeneratedFromDirtyTree
    case compatibilityMatrixUnavailable
    case compatibilityMatrixRowMissing(chipClass: AppleSiliconChipClass, memoryGB: Int, modelID: WhisperModelID)
    case werDeltaExceeded(actual: Double, maxAllowed: Double)
    case cerDeltaExceeded(actual: Double, maxAllowed: Double)
    case regressedSamplesExceeded(actual: Int, maxAllowed: Int)
    case termRecallAccuracyBelowThreshold(actual: Double, minRequired: Double)
    case repairResolutionRateBelowThreshold(actual: Double, minRequired: Double)
    case unintendedRewriteRateExceeded(actual: Double, maxAllowed: Double)
    case literalRepairPhrasePreservationRateBelowThreshold(actual: Double, minRequired: Double)
    case punctuationArtifactRateExceeded(actual: Double, maxAllowed: Double)
    case commandPassthroughAccuracyBelowThreshold(actual: Double, minRequired: Double)
    case noSpeechFalseInsertRateExceeded(actual: Double, maxAllowed: Double)
    case p90LatencyExceeded(actual: Double, maxAllowed: Double)
    case p99LatencyExceeded(actual: Double, maxAllowed: Double)
    case p90LatencyRegressionExceeded(actual: Double, baseline: Double, maxRatio: Double)

    public var errorDescription: String? {
        switch self {
        case .inconsistentEvidence(let detail):
            return "Inconsistent benchmark evidence: \(detail)"
        case .invalidThreshold(let name):
            return "Invalid pipeline validation threshold: \(name)"
        case .incompleteRun(let scored, let expected):
            return "Pipeline results are incomplete or inconsistent (\(scored) scored, \(expected) expected). Check each sample before validating."
        case .missingMetric(let name):
            return "Pipeline summary is missing required metric: \(name)"
        case .releaseSignoffRequired(let actualTier):
            return "Release-signoff thresholds require evidence tier releaseSignoff, but pipeline tier was \(actualTier.rawValue)"
        case .artifactIdentityIncomplete(let missingFields):
            return "Release-signoff evidence is missing reproducible artifact identity: \(missingFields.joined(separator: ", "))"
        case .artifactGeneratedFromDirtyTree:
            return "Release-signoff evidence was generated from a dirty source tree."
        case .compatibilityMatrixUnavailable:
            return "Bundled whisper compatibility matrix is unavailable."
        case .compatibilityMatrixRowMissing(let chipClass, let memoryGB, let modelID):
            return "No whisper compatibility matrix row matched \(chipClass.rawValue) with \(memoryGB)GB for model \(modelID.rawValue)"
        case .werDeltaExceeded(let actual, let maxAllowed):
            return "Pipeline WER delta \(actual) exceeded max allowed \(maxAllowed)"
        case .cerDeltaExceeded(let actual, let maxAllowed):
            return "Pipeline CER delta \(actual) exceeded max allowed \(maxAllowed)"
        case .regressedSamplesExceeded(let actual, let maxAllowed):
            return "Pipeline regressed sample count \(actual) exceeded max allowed \(maxAllowed)"
        case .termRecallAccuracyBelowThreshold(let actual, let minRequired):
            return "Pipeline term recall accuracy \(actual) was below required minimum \(minRequired)"
        case .repairResolutionRateBelowThreshold(let actual, let minRequired):
            return "Pipeline repair trigger detection rate \(actual) was below required minimum \(minRequired)"
        case .unintendedRewriteRateExceeded(let actual, let maxAllowed):
            return "Pipeline unintended rewrite rate \(actual) exceeded max allowed \(maxAllowed)"
        case .literalRepairPhrasePreservationRateBelowThreshold(let actual, let minRequired):
            return "Pipeline literal repair phrase preservation rate \(actual) was below required minimum \(minRequired)"
        case .punctuationArtifactRateExceeded(let actual, let maxAllowed):
            return "Pipeline punctuation artifact rate \(actual) exceeded max allowed \(maxAllowed)"
        case .commandPassthroughAccuracyBelowThreshold(let actual, let minRequired):
            return "Pipeline command passthrough accuracy \(actual) was below required minimum \(minRequired)"
        case .noSpeechFalseInsertRateExceeded(let actual, let maxAllowed):
            return "Pipeline no-speech false insert rate \(actual) exceeded max allowed \(maxAllowed)"
        case .p90LatencyExceeded(let actual, let maxAllowed):
            return "Pipeline p90 latency \(actual)ms exceeded max allowed \(maxAllowed)ms"
        case .p99LatencyExceeded(let actual, let maxAllowed):
            return "Pipeline p99 latency \(actual)ms exceeded max allowed \(maxAllowed)ms"
        case .p90LatencyRegressionExceeded(let actual, let baseline, let maxRatio):
            return "Pipeline p90 latency \(actual)ms exceeded allowed regression ratio \(maxRatio) over baseline \(baseline)ms"
        }
    }
}

public enum BenchmarkValidation {
    public static func validatePipeline(
        _ pipeline: PipelineOutput,
        thresholds: PipelineValidationThresholds,
        manifest: BenchmarkManifest? = nil,
        lexicon: PersonalLexicon? = nil
    ) throws {
        if pipeline.evidenceTier == .releaseSignoff {
            try validateArtifactIdentity(pipeline)
        } else if requiresReleaseSignoff(thresholds) {
            throw PipelineValidationError.releaseSignoffRequired(actualTier: pipeline.evidenceTier)
        }

        let summary = pipeline.summary
        let matrix = try releaseLatencyBudgets(for: pipeline)
        let epsilon = thresholds.epsilon
        guard epsilon.isFinite, epsilon >= 0, thresholds.maxRegressedSamples >= 0 else {
            throw PipelineValidationError.invalidThreshold("epsilon or maxRegressedSamples")
        }
        func required(_ metric: Double?, _ name: String) throws -> Double {
            guard let metric, metric.isFinite else { throw PipelineValidationError.missingMetric(name: name) }
            return metric
        }

        func minimum(
            _ metric: Double?, _ limit: Double?, _ name: String,
            _ failure: (Double, Double) -> PipelineValidationError
        ) throws {
            guard let limit else { return }
            guard limit.isFinite else { throw PipelineValidationError.invalidThreshold(name) }
            let actual = try required(metric, name)
            if actual + epsilon < limit { throw failure(actual, limit) }
        }

        func maximum(
            _ metric: Double?, _ limit: Double?, _ name: String,
            _ failure: (Double, Double) -> PipelineValidationError
        ) throws {
            guard let limit else { return }
            guard limit.isFinite else { throw PipelineValidationError.invalidThreshold(name) }
            let actual = try required(metric, name)
            if actual > limit + epsilon { throw failure(actual, limit) }
        }

        try validateScores(pipeline, manifest: manifest, lexicon: lexicon)
        try maximum(summary.werDelta, thresholds.maxWERDelta, "werDelta", PipelineValidationError.werDeltaExceeded)
        try maximum(summary.cerDelta, thresholds.maxCERDelta, "cerDelta", PipelineValidationError.cerDeltaExceeded)
        if summary.regressed > thresholds.maxRegressedSamples {
            throw PipelineValidationError.regressedSamplesExceeded(
                actual: summary.regressed, maxAllowed: thresholds.maxRegressedSamples
            )
        }
        try minimum(summary.termRecallAccuracy, thresholds.minTermRecallAccuracy, "termRecallAccuracy",
                    PipelineValidationError.termRecallAccuracyBelowThreshold)
        try minimum(summary.repairResolutionRate, thresholds.minRepairResolutionRate, "repairResolutionRate",
                    PipelineValidationError.repairResolutionRateBelowThreshold)
        if thresholds.maxUnintendedRewriteRate != nil, summary.fillerImpact.samplesWithFillerRemovals == 0 {
            // A conservative profile can exercise the filler policy without deleting words.
            let normalizer = TextNormalizer(policy: pipeline.normalizationPolicy)
            guard let manifest, zip(manifest.samples, pipeline.samples).contains(where: { sample, row in
                sample.intentLabels.contains(.fillerMeaningBearing)
                    && sample.hasPreservedPhrases(in: sample.referenceText, normalizer: normalizer)
                    && sample.hasPreservedPhrases(in: row.rawText ?? "", normalizer: normalizer)
            }) else {
                throw PipelineValidationError.missingMetric(name: "filler removal or preservation coverage")
            }
        }
        try maximum(summary.unintendedRewriteRate, thresholds.maxUnintendedRewriteRate, "unintendedRewriteRate",
                    PipelineValidationError.unintendedRewriteRateExceeded)
        try minimum(summary.literalRepairPhrasePreservationRate, thresholds.minLiteralRepairPhrasePreservationRate,
                    "literalRepairPhrasePreservationRate", PipelineValidationError.literalRepairPhrasePreservationRateBelowThreshold)
        try maximum(summary.punctuationArtifactRate, thresholds.maxPunctuationArtifactRate, "punctuationArtifactRate",
                    PipelineValidationError.punctuationArtifactRateExceeded)
        if thresholds.minCommandPassthroughAccuracy != nil, summary.commandPassthroughCoverageRate != 1 {
            throw PipelineValidationError.missingMetric(name: "commandPassthroughCoverageRate")
        }
        try minimum(summary.commandPassthroughAccuracy, thresholds.minCommandPassthroughAccuracy,
                    "commandPassthroughAccuracy", PipelineValidationError.commandPassthroughAccuracyBelowThreshold)
        try maximum(summary.noSpeechFalseInsertRate, thresholds.maxNoSpeechFalseInsertRate, "noSpeechFalseInsertRate",
                    PipelineValidationError.noSpeechFalseInsertRateExceeded)
        try maximum(summary.p90LatencyMS, thresholds.maxP90LatencyMS ?? matrix?.p90, "p90LatencyMS",
                    PipelineValidationError.p90LatencyExceeded)
        switch (thresholds.baselineP90LatencyMS, thresholds.maxP90RegressionRatio) {
        case (nil, nil): break
        case let (baseline?, ratio?) where baseline > 0 && ratio >= 0:
            try maximum(summary.p90LatencyMS, baseline * (1 + ratio), "p90LatencyMS") { actual, _ in
                .p90LatencyRegressionExceeded(actual: actual, baseline: baseline, maxRatio: ratio)
            }
        default:
            throw PipelineValidationError.invalidThreshold("baselineP90LatencyMS and maxP90RegressionRatio are required together")
        }
        try maximum(summary.p99LatencyMS, thresholds.maxP99LatencyMS ?? matrix?.p99, "p99LatencyMS",
                    PipelineValidationError.p99LatencyExceeded)
    }

    /// A report assembled from saved files must describe the same run in both columns.
    public static func validateReportInputs(
        manifest: BenchmarkManifest, raw: RawEngineOutput, pipeline: PipelineOutput
    ) throws {
        guard raw.runtime == pipeline.runtime, raw.benchmarkName == pipeline.benchmarkName,
              raw.evidenceTier == pipeline.evidenceTier, raw.hardwareProfile == pipeline.hardwareProfile,
              raw.normalizationPolicy == pipeline.normalizationPolicy, raw.manifestSchemaVersion == manifest.schemaVersion,
              raw.whisperConfiguration == pipeline.whisperConfiguration, raw.samples.count == pipeline.samples.count else {
            throw PipelineValidationError.inconsistentEvidence("raw results and cleanup must come from the same run")
        }
        try validateScores(pipeline, manifest: manifest, lexicon: nil)
        let inputs = Dictionary(grouping: raw.samples, by: \.id)
        for (sample, row) in zip(manifest.samples, pipeline.samples) {
            guard let input = inputs[sample.id]?.first, input.status == .success, input.elapsedMS >= 0,
                  input.referenceText == sample.referenceText, input.dataset == sample.dataset,
                  input.audioPath == sample.audioPath, input.hypothesisText == row.rawText, input.metrics == row.rawMetrics else {
                throw PipelineValidationError.inconsistentEvidence("raw transcript differs for \(sample.id)")
            }
        }
        guard raw.summary == BenchmarkRunner.aggregateRaw(raw.samples),
              raw.datasetBreakdown == BenchmarkRunner.aggregateRawByDataset(raw.samples) else {
            throw PipelineValidationError.inconsistentEvidence("the raw totals do not match the samples")
        }
    }

    /// The JSON is input. Recompute scores from the text before applying the thresholds.
    private static func validateScores(
        _ pipeline: PipelineOutput, manifest: BenchmarkManifest?, lexicon: PersonalLexicon?
    ) throws {
        let rows = pipeline.samples
        let summary = pipeline.summary
        let expected = manifest?.samples.count ?? summary.totalSamples
        let scored = rows.filter { $0.status == .success && $0.outcome != .unscored }.count
        guard expected > 0, scored == expected, rows.count == expected, summary.totalSamples == expected,
              summary.scoredSamples == expected, summary.unscored == 0 else {
            throw PipelineValidationError.incompleteRun(scored: scored, expected: expected)
        }
        if let manifest {
            guard manifest.hasValidSampleIDs, manifest.benchmarkName == pipeline.benchmarkName,
                  manifest.evidenceTier == pipeline.evidenceTier, manifest.hardwareProfile == pipeline.hardwareProfile,
                  manifest.scoring.normalization == pipeline.normalizationPolicy else {
                throw PipelineValidationError.inconsistentEvidence("the run does not match the manifest")
            }
        }

        let normalizer = TextNormalizer(policy: pipeline.normalizationPolicy)
        var ids = Set<String>()
        var raw = MetricTotals()
        var cleaned = MetricTotals()
        for (index, row) in rows.enumerated() {
            guard !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ids.insert(row.id).inserted,
                  let before = row.rawText, let after = row.cleanedText else {
                throw PipelineValidationError.inconsistentEvidence("missing ID, duplicate ID or missing text at row \(index + 1)")
            }
            if pipeline.evidenceTier == .releaseSignoff {
                guard let count = pipeline.latencyIterations, count > 0,
                      row.coordinatorObservations.count == count, row.hasCompleteReplay else {
                    throw PipelineValidationError.inconsistentEvidence("missing or failed replay for \(row.id)")
                }
            }
            if let sample = manifest?.samples[index] {
                guard row.id == sample.id, row.dataset == sample.dataset, row.referenceText == sample.referenceText else {
                    throw PipelineValidationError.inconsistentEvidence("expected \(sample.id) and its reference at row \(index + 1)")
                }
            }
            let a = BenchmarkScorer.score(reference: row.referenceText, hypothesis: before, normalizer: normalizer)
            let b = BenchmarkScorer.score(reference: row.referenceText, hypothesis: after, normalizer: normalizer)
            let change = PipelineSampleDelta(raw: a, cleaned: b)
            guard a == row.rawMetrics, b == row.cleanedMetrics, change == row.delta, change.outcome == row.outcome else {
                throw PipelineValidationError.inconsistentEvidence("scores do not match the text for \(row.id)")
            }
            raw.add(a)
            cleaned.add(b)
        }
        guard let wer = summary.werDelta else { throw PipelineValidationError.missingMetric(name: "werDelta") }
        guard let cer = summary.cerDelta else { throw PipelineValidationError.missingMetric(name: "cerDelta") }
        if let manifest, let lexicon {
            let aggregate = BenchmarkRunner.aggregatePipeline(
                sampleResults: rows, normalizer: normalizer, lexicon: lexicon, manifest: manifest
            )
            guard lexicon.entries.count == pipeline.lexiconEntryCount, summary == aggregate else {
                throw PipelineValidationError.inconsistentEvidence("the summary does not match the manifest, lexicon and samples")
            }
            return
        }
        let counts = Dictionary(grouping: rows, by: \.outcome).mapValues(\.count)
        guard let rawWER = raw.wer(), let rawCER = raw.cer(), let cleanedWER = cleaned.wer(), let cleanedCER = cleaned.cer(),
              summary.rawWER == rawWER, summary.rawCER == rawCER, summary.cleanedWER == cleanedWER, summary.cleanedCER == cleanedCER,
              wer == cleanedWER - rawWER, cer == cleanedCER - rawCER,
              summary.improved == counts[.improved, default: 0], summary.regressed == counts[.regressed, default: 0],
              summary.unchanged == counts[.unchanged, default: 0] else {
            throw PipelineValidationError.inconsistentEvidence("the totals do not match the samples")
        }
    }

    private static func requiresReleaseSignoff(_ thresholds: PipelineValidationThresholds) -> Bool {
        thresholds.minTermRecallAccuracy != nil
            || thresholds.minRepairResolutionRate != nil
            || thresholds.maxUnintendedRewriteRate != nil
            || thresholds.minLiteralRepairPhrasePreservationRate != nil
            || thresholds.maxPunctuationArtifactRate != nil
            || thresholds.minCommandPassthroughAccuracy != nil
            || thresholds.maxNoSpeechFalseInsertRate != nil
            || thresholds.baselineP90LatencyMS != nil
            || thresholds.maxP90RegressionRatio != nil
            || thresholds.maxP90LatencyMS != nil
            || thresholds.maxP99LatencyMS != nil
    }

    private static func validateArtifactIdentity(_ pipeline: PipelineOutput) throws {
        guard let identity = pipeline.runtime.identity else {
            throw PipelineValidationError.artifactIdentityIncomplete(
                missingFields: ["runtime.identity"]
            )
        }

        if identity.appTreeIsDirty == true {
            throw PipelineValidationError.artifactGeneratedFromDirtyTree
        }

        var missingFields: [String] = []
        if identity.appCommitSHA?.isEmpty != false {
            missingFields.append("appCommitSHA")
        }
        if identity.appTreeIsDirty == nil {
            missingFields.append("appTreeIsDirty")
        }
        if isSHA256(identity.manifestSHA256) == false {
            missingFields.append("manifestSHA256")
        }
        if isSHA256(identity.audioSetSHA256) == false {
            missingFields.append("audioSetSHA256")
        }
        if isSHA256(identity.whisperCLISHA256) == false {
            missingFields.append("whisperCLISHA256")
        }
        if isSHA256(identity.modelSHA256) == false {
            missingFields.append("modelSHA256")
        }

        guard let whisperConfiguration = pipeline.whisperConfiguration else {
            missingFields.append("whisperConfiguration")
            throw PipelineValidationError.artifactIdentityIncomplete(missingFields: missingFields)
        }
        if whisperConfiguration.defaultLanguageHint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty != false {
            missingFields.append("defaultLanguageHint")
        }
        if whisperConfiguration.additionalArguments.contains("--vad"),
           isSHA256(identity.vadModelSHA256) == false {
            missingFields.append("vadModelSHA256")
        }

        if !missingFields.isEmpty {
            throw PipelineValidationError.artifactIdentityIncomplete(missingFields: missingFields)
        }
    }

    private static func isSHA256(_ value: String?) -> Bool {
        guard let value, value.count == 64 else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(Character(String(scalar)))
                || ("a"..."f").contains(Character(String(scalar)))
                || ("A"..."F").contains(Character(String(scalar)))
        }
    }

    private static func releaseLatencyBudgets(
        for pipeline: PipelineOutput
    ) throws -> (p90: Double?, p99: Double?)? {
        guard pipeline.evidenceTier == .releaseSignoff else {
            return nil
        }
        guard let hardwareProfile = pipeline.hardwareProfile else {
            throw PipelineValidationError.missingMetric(name: "hardwareProfile")
        }
        let service: WhisperCompatibilityService
        do {
            service = try WhisperCompatibilityService.bundled()
        } catch {
            throw PipelineValidationError.compatibilityMatrixUnavailable
        }
        guard let row = service.row(
            for: hardwareProfile.chipClass,
            memoryGB: hardwareProfile.memoryGB,
            modelID: hardwareProfile.modelID
        ) else {
            throw PipelineValidationError.compatibilityMatrixRowMissing(
                chipClass: hardwareProfile.chipClass,
                memoryGB: hardwareProfile.memoryGB,
                modelID: hardwareProfile.modelID
            )
        }

        return (
            row.p90BudgetMS.map(Double.init),
            row.p99BudgetMS.map(Double.init)
        )
    }
}
