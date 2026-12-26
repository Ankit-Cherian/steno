import AVFAudio
import Foundation
import StenoKit

public struct RawRunConfiguration: Sendable {
    public var manifestPath: String
    public var whisperConfiguration: BenchmarkWhisperConfiguration

    public init(
        manifestPath: String,
        whisperConfiguration: BenchmarkWhisperConfiguration
    ) {
        self.manifestPath = manifestPath
        self.whisperConfiguration = whisperConfiguration
    }
}

public struct PipelineRunConfiguration: Sendable {
    public var profile: StyleProfile
    public var lexicon: PersonalLexicon
    public var manifestPath: String?
    public var latencyIterations: Int

    public init(
        profile: StyleProfile,
        lexicon: PersonalLexicon,
        manifestPath: String? = nil,
        latencyIterations: Int = 1
    ) {
        self.profile = profile
        self.lexicon = lexicon
        self.manifestPath = manifestPath
        self.latencyIterations = max(1, latencyIterations)
    }
}

public enum BenchmarkRunner {
    public static func runRaw(
        manifest: BenchmarkManifest,
        configuration: RawRunConfiguration
    ) async -> RawEngineOutput {
        let runtime = BenchmarkRuntimeMetadata(
            identity: BenchmarkArtifactIdentity.capture(
                manifest: manifest,
                manifestPath: configuration.manifestPath,
                whisperConfiguration: configuration.whisperConfiguration
            )
        )
        let normalizer = TextNormalizer(policy: manifest.scoring.normalization)
        let engine = WhisperCLITranscriptionEngine(
            config: .init(
                whisperCLIPath: URL(fileURLWithPath: configuration.whisperConfiguration.whisperCLIPath),
                modelPath: URL(fileURLWithPath: configuration.whisperConfiguration.modelPath),
                additionalArguments: configuration.whisperConfiguration.additionalArguments
            )
        )

        var sampleResults: [RawEngineSampleResult] = []
        sampleResults.reserveCapacity(manifest.samples.count)

        let manifestURL = URL(fileURLWithPath: configuration.manifestPath)

        for sample in manifest.samples {
            let started = Date()
            let audioURL = sample.audioURL(relativeTo: manifestURL)
            let languageHint = sample.languageHint
                ?? configuration.whisperConfiguration.defaultLanguageHint

            do {
                let raw = try await engine.transcribe(
                    audioURL: audioURL,
                    request: TranscriptionRequest(
                        languageHints: languageHint.map { [$0] } ?? []
                    )
                )
                let elapsedMS = elapsedMilliseconds(since: started)
                let durationMS = measuredDurationMS(at: audioURL)
                let metrics = BenchmarkScorer.score(
                    reference: sample.referenceText,
                    hypothesis: raw.text,
                    normalizer: normalizer
                )
                sampleResults.append(
                    RawEngineSampleResult(
                        id: sample.id,
                        dataset: sample.dataset,
                        audioPath: sample.audioPath,
                        referenceText: sample.referenceText,
                        hypothesisText: raw.text,
                        languageHint: languageHint,
                        status: .success,
                        errorMessage: nil,
                        elapsedMS: elapsedMS,
                        audioDurationMS: durationMS,
                        rtf: durationMS.map { Double(elapsedMS) / Double($0) },
                        metrics: metrics,
                        segments: raw.segments,
                        avgConfidence: raw.avgConfidence
                    )
                )
            } catch {
                let elapsedMS = elapsedMilliseconds(since: started)
                sampleResults.append(
                    RawEngineSampleResult(
                        id: sample.id,
                        dataset: sample.dataset,
                        audioPath: sample.audioPath,
                        referenceText: sample.referenceText,
                        hypothesisText: nil,
                        languageHint: languageHint,
                        status: .failed,
                        errorMessage: error.localizedDescription,
                        elapsedMS: elapsedMS,
                        audioDurationMS: nil,
                        rtf: nil,
                        metrics: nil
                    )
                )
            }
        }

        return RawEngineOutput(
            benchmarkName: manifest.benchmarkName,
            evidenceTier: manifest.evidenceTier,
            hardwareProfile: manifest.hardwareProfile,
            runtime: runtime,
            manifestSchemaVersion: manifest.schemaVersion,
            normalizationPolicy: manifest.scoring.normalization,
            whisperConfiguration: configuration.whisperConfiguration,
            summary: aggregateRaw(sampleResults),
            datasetBreakdown: aggregateRawByDataset(sampleResults),
            samples: sampleResults
        )
    }

    public static func runPipeline(
        manifest: BenchmarkManifest,
        rawOutput: RawEngineOutput,
        configuration: PipelineRunConfiguration
    ) async -> PipelineOutput {
        let normalizer = TextNormalizer(policy: manifest.scoring.normalization)
        let cleanup = RuleBasedCleanupEngine()
        let rawByID = Dictionary(grouping: rawOutput.samples, by: \.id)
        let expectedIDs = Set(manifest.samples.map(\.id))
        let matchingSet = manifest.hasValidSampleIDs && rawByID.keys.allSatisfy(expectedIDs.contains)
            && manifest.benchmarkName == rawOutput.benchmarkName && manifest.evidenceTier == rawOutput.evidenceTier
            && manifest.schemaVersion == rawOutput.manifestSchemaVersion
        let observations = await measureCoordinatorObservationsIfNeeded(
            manifest: manifest,
            rawOutput: rawOutput,
            configuration: configuration
        )

        var sampleResults: [PipelineSampleResult] = []
        for sample in manifest.samples {
            var result = PipelineSampleResult(
                id: sample.id, dataset: sample.dataset, referenceText: sample.referenceText,
                rawText: nil, cleanedText: nil, status: .skipped, errorMessage: nil,
                edits: [], removedFillers: [], rawMetrics: nil, cleanedMetrics: nil,
                delta: nil, outcome: .unscored, coordinatorObservations: observations[sample.id] ?? []
            )
            defer { sampleResults.append(result) }

            guard matchingSet, let matches = rawByID[sample.id], matches.count == 1,
                  let raw = matches.first, raw.dataset == sample.dataset,
                  raw.referenceText == sample.referenceText, raw.audioPath == sample.audioPath else {
                result.errorMessage = "Expected one matching raw result for \(sample.id). Check the manifest and sample IDs."
                continue
            }
            result.rawText = raw.hypothesisText
            guard raw.status == .success, let text = raw.hypothesisText else {
                result.errorMessage = "Raw transcription failed: \(raw.errorMessage ?? "no transcript")"
                continue
            }

            let rawMetrics = BenchmarkScorer.score(reference: sample.referenceText, hypothesis: text, normalizer: normalizer)
            result.rawMetrics = rawMetrics
            do {
                let cleaned = try await cleanup.cleanup(
                    raw: RawTranscript(
                        text: text, segments: raw.segments ?? [],
                        avgConfidence: raw.avgConfidence, durationMS: raw.audioDurationMS ?? 0
                    ),
                    profile: configuration.profile,
                    lexicon: configuration.lexicon
                )
                let metrics = BenchmarkScorer.score(reference: sample.referenceText, hypothesis: cleaned.text, normalizer: normalizer)
                let delta = PipelineSampleDelta(raw: rawMetrics, cleaned: metrics)
                result.status = .success
                result.cleanedText = cleaned.text
                result.edits = cleaned.edits
                result.removedFillers = cleaned.removedFillers
                result.cleanedMetrics = metrics
                result.delta = delta
                result.outcome = delta.outcome
            } catch {
                result.status = .failed
                result.errorMessage = error.localizedDescription
            }
        }

        let summary = aggregatePipeline(
            sampleResults: sampleResults,
            normalizer: normalizer,
            lexicon: configuration.lexicon,
            manifest: manifest
        )

        return PipelineOutput(
            benchmarkName: manifest.benchmarkName,
            evidenceTier: manifest.evidenceTier,
            hardwareProfile: manifest.hardwareProfile,
            runtime: rawOutput.runtime,
            whisperConfiguration: rawOutput.whisperConfiguration,
            profile: configuration.profile,
            lexiconEntryCount: configuration.lexicon.entries.count,
            latencyIterations: manifest.evidenceTier == .releaseSignoff ? configuration.latencyIterations : nil,
            normalizationPolicy: manifest.scoring.normalization,
            summary: summary,
            samples: sampleResults
        )
    }

    public static func defaultMacSanityChecklist() -> MacSanityChecklist {
        MacSanityChecklist(
            items: [
                .init(id: "hotkey_option_press_to_talk", title: "Option press-to-talk starts/stops recording without stuck state"),
                .init(id: "hotkey_hands_free_toggle", title: "Hands-free global key toggles recording start/stop"),
                .init(id: "insertion_editor_target", title: "Insertion succeeds in a standard text editor target"),
                .init(id: "insertion_terminal_target", title: "Terminal target prefers clipboard paste strategy and inserts text"),
                .init(id: "media_known_playing", title: "Targeted Pause stops active media and targeted Play resumes only verified-paused apps"),
                .init(id: "media_unknown_state_safe", title: "Unknown playback state never sends Play and cannot start paused media"),
            ]
        )
    }

    private static func elapsedMilliseconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    /// A manifest can describe several sets of recordings. Report speed only for measured audio.
    static func measuredDurationMS(at url: URL) -> Int? {
        guard let file = try? AVAudioFile(forReading: url),
              let ms = Int(exactly: (Double(file.length) * 1_000 / file.fileFormat.sampleRate).rounded()),
              ms > 0 else { return nil }
        return ms
    }

    static func aggregateRaw(_ samples: [RawEngineSampleResult]) -> RawEngineAggregate {
        let successes = samples.filter { $0.status == .success }
        let failures = samples.filter { $0.status == .failed }
        let latencies = successes.map(\.elapsedMS)
        let rtfs = successes.compactMap(\.rtf)

        var totals = MetricTotals()
        for metrics in successes.compactMap(\.metrics) {
            totals.add(metrics)
        }

        return RawEngineAggregate(
            totalSamples: samples.count,
            succeeded: successes.count,
            failed: failures.count,
            failureRate: samples.isEmpty ? 0 : Double(failures.count) / Double(samples.count),
            wer: totals.wer(),
            cer: totals.cer(),
            meanLatencyMS: BenchmarkScorer.mean(latencies),
            p50LatencyMS: BenchmarkScorer.percentile(latencies, percentile: 0.5),
            p90LatencyMS: BenchmarkScorer.percentile(latencies, percentile: 0.9),
            p99LatencyMS: BenchmarkScorer.percentile(latencies, percentile: 0.99),
            meanRTF: BenchmarkScorer.mean(rtfs)
        )
    }

    static func aggregateRawByDataset(_ samples: [RawEngineSampleResult]) -> [String: RawEngineAggregate] {
        let grouped = Dictionary(grouping: samples, by: \.dataset)
        var output: [String: RawEngineAggregate] = [:]
        for (dataset, group) in grouped {
            output[dataset] = aggregateRaw(group)
        }
        return output
    }

    static func aggregatePipeline(
        sampleResults: [PipelineSampleResult],
        normalizer: TextNormalizer,
        lexicon: PersonalLexicon,
        manifest: BenchmarkManifest
    ) -> PipelineAggregate {
        var rawTotals = MetricTotals()
        var cleanedTotals = MetricTotals()

        var improved = 0
        var unchanged = 0
        var regressed = 0
        var unscored = 0

        var lexiconApplied = 0
        var lexiconReferenceMatches = 0
        var lexiconReferenceMisses = 0

        var fillerSamples = 0
        var fillerRemovedCount = 0
        var fillerRawTotals = MetricTotals()
        var fillerCleanTotals = MetricTotals()
        var fillerImproved = 0
        var fillerUnchanged = 0
        var fillerRegressed = 0

        let normalizedPreferredTerms = Array(
            Set(
                lexicon.entries
                    .map(\.preferred)
                    .map(normalizer.normalize)
                    .filter { !$0.isEmpty }
            )
        )
        var missingTermTarget = false
        var missingLiteralTarget = false
        var missingSilenceReplay = false
        var termRelevantSamples = 0
        var termRecoveredSamples = 0
        var repairIntentSamples = 0
        var repairRecognizableSamples = 0
        var repairDetectedSamples = 0
        var repairExactMatchSamples = 0
        var unintendedRewriteSamples = 0
        var literalRelevantSamples = 0
        var literalPreservedSamples = 0
        var commandIntentSamples = 0
        var commandRelevantSamples = 0
        var commandPassthroughSamples = 0
        var noSpeechRelevantSamples = 0
        var noSpeechFalseInsertSamples = 0
        var punctuationEligibleSamples = 0
        var punctuationArtifactSamples = 0

        for (manifestSample, sample) in zip(manifest.samples, sampleResults) {
            // Coordinator replay is measured separately from raw transcript scoring.
            let replays = sample.coordinatorObservations.compactMap(\.insertResult)
            if manifestSample.intentLabels.contains(.command) {
                commandIntentSamples += 1
                if sample.hasCompleteReplay, replays.allSatisfy({
                    $0.status == .inserted && $0.cleanupOutcome?.source == .localOnly
                }) {
                    commandRelevantSamples += 1
                    let reference = commandComparable(manifestSample.referenceText)
                    if replays.allSatisfy({ commandComparable($0.insertedText) == reference }) {
                        commandPassthroughSamples += 1
                    }
                }
            }

            if manifestSample.intentLabels.contains(.noSpeech) {
                if sample.hasCompleteReplay {
                    noSpeechRelevantSamples += 1
                    if replays.contains(where: {
                        $0.status != .noSpeech || $0.method != .none || !$0.insertedText.isEmpty
                    }) {
                        noSpeechFalseInsertSamples += 1
                    }
                } else {
                    missingSilenceReplay = true
                }
            }

            switch sample.outcome {
            case .improved:
                improved += 1
            case .unchanged:
                unchanged += 1
            case .regressed:
                regressed += 1
            case .unscored:
                unscored += 1
                continue
            }

            if let rawMetrics = sample.rawMetrics, let cleanedMetrics = sample.cleanedMetrics {
                rawTotals.add(rawMetrics)
                cleanedTotals.add(cleanedMetrics)
            }

            let normalizedReference = normalizer.normalize(sample.referenceText)
            for edit in sample.edits where edit.kind == .lexiconCorrection {
                lexiconApplied += 1
                let normalizedPreferred = normalizer.normalize(edit.to)
                if BenchmarkScorer.containsWholeWordOrPhrase(
                    in: normalizedReference,
                    term: normalizedPreferred
                ) {
                    lexiconReferenceMatches += 1
                } else {
                    lexiconReferenceMisses += 1
                }
            }

            if !sample.removedFillers.isEmpty,
               let rawMetrics = sample.rawMetrics,
               let cleanedMetrics = sample.cleanedMetrics {
                fillerSamples += 1
                fillerRemovedCount += sample.removedFillers.count
                fillerRawTotals.add(rawMetrics)
                fillerCleanTotals.add(cleanedMetrics)

                switch sample.outcome {
                case .improved:
                    fillerImproved += 1
                case .unchanged:
                    fillerUnchanged += 1
                case .regressed:
                    fillerRegressed += 1
                case .unscored:
                    break
                }
            }

            let normalizedCleaned = normalizer.normalize(sample.cleanedText ?? "")
            let normalizedRaw = normalizer.normalize(sample.rawText ?? "")
            let hasRepairIntent = manifestSample.intentLabels.contains(.repair)

            let referenceTerms = normalizedPreferredTerms.filter {
                BenchmarkScorer.containsWholeWordOrPhrase(
                    in: normalizedReference,
                    term: $0
                )
            }
            if referenceTerms.isEmpty {
                if manifestSample.intentLabels.contains(.termRecall) { missingTermTarget = true }
            } else {
                termRelevantSamples += 1
                let recoveredAllTerms = referenceTerms.allSatisfy {
                    BenchmarkScorer.containsWholeWordOrPhrase(
                        in: normalizedCleaned,
                        term: $0
                    )
                }
                if recoveredAllTerms {
                    termRecoveredSamples += 1
                }
            }

            if hasRepairIntent {
                repairIntentSamples += 1
                let recognizableRepairMarker = containsRecognizableRepairMarker(sample.rawText ?? "")
                if recognizableRepairMarker {
                    repairRecognizableSamples += 1
                }
                let detectedRepair = sample.edits.contains { $0.kind == .repairResolution }
                if recognizableRepairMarker && detectedRepair {
                    repairDetectedSamples += 1
                }
                if recognizableRepairMarker && normalizedCleaned == normalizedReference {
                    repairExactMatchSamples += 1
                }
            }

            let literal = manifestSample.intentLabels.contains(.literal)
            var lostPhrase = false
            if literal || manifestSample.intentLabels.contains(.fillerMeaningBearing) {
                if manifestSample.hasPreservedPhrases(in: sample.referenceText, normalizer: normalizer) {
                    let preserved = manifestSample.hasPreservedPhrases(in: sample.cleanedText ?? "", normalizer: normalizer)
                    lostPhrase = !preserved && manifestSample.hasPreservedPhrases(in: sample.rawText ?? "", normalizer: normalizer)
                    if literal {
                        literalRelevantSamples += 1
                        if preserved { literalPreservedSamples += 1 }
                    }
                } else if literal {
                    missingLiteralTarget = true
                }
            }

            if let cleanedText = sample.cleanedText,
               cleanedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                punctuationEligibleSamples += 1
                if containsPunctuationArtifact(cleanedText) {
                    punctuationArtifactSamples += 1
                }
            }

            if lostPhrase || (normalizedRaw != normalizedCleaned && (sample.delta?.werDelta ?? 0) > 0) {
                unintendedRewriteSamples += 1
            }
        }

        let rawWER = rawTotals.wer()
        let rawCER = rawTotals.cer()
        let cleanedWER = cleanedTotals.wer()
        let cleanedCER = cleanedTotals.cer()

        let lexiconAccuracy: Double? = lexiconApplied > 0
            ? Double(lexiconReferenceMatches) / Double(lexiconApplied)
            : nil

        let fillerRawWER = fillerRawTotals.wer()
        let fillerCleanWER = fillerCleanTotals.wer()

        let fillerSummary = PipelineFillerImpactSummary(
            samplesWithFillerRemovals: fillerSamples,
            totalRemovedFillers: fillerRemovedCount,
            rawWEROnFillerSamples: fillerRawWER,
            cleanedWEROnFillerSamples: fillerCleanWER,
            deltaWEROnFillerSamples: {
                guard let fillerRawWER, let fillerCleanWER else { return nil }
                return fillerCleanWER - fillerRawWER
            }(),
            improved: fillerImproved,
            unchanged: fillerUnchanged,
            regressed: fillerRegressed
        )

        let lexiconSummary = PipelineLexiconSummary(
            totalAppliedEdits: lexiconApplied,
            editsMatchingReference: lexiconReferenceMatches,
            editsNotMatchingReference: lexiconReferenceMisses,
            referenceMatchAccuracy: lexiconAccuracy
        )

        let termRecallAccuracy = !missingTermTarget && termRelevantSamples > 0
            ? Double(termRecoveredSamples) / Double(termRelevantSamples)
            : nil
        let repairMarkerPreservationRate = repairIntentSamples > 0
            ? Double(repairRecognizableSamples) / Double(repairIntentSamples)
            : nil
        let repairResolutionRate = repairRecognizableSamples > 0
            ? Double(repairDetectedSamples) / Double(repairRecognizableSamples)
            : nil
        let repairExactMatchRate = repairRecognizableSamples > 0
            ? Double(repairExactMatchSamples) / Double(repairRecognizableSamples)
            : nil
        let literalRepairPhrasePreservationRate = !missingLiteralTarget && literalRelevantSamples > 0
            ? Double(literalPreservedSamples) / Double(literalRelevantSamples)
            : nil
        let punctuationArtifactRate = punctuationEligibleSamples > 0
            ? Double(punctuationArtifactSamples) / Double(punctuationEligibleSamples)
            : nil
        let commandPassthroughCoverageRate = commandIntentSamples > 0
            ? Double(commandRelevantSamples) / Double(commandIntentSamples)
            : nil
        let commandPassthroughAccuracy = commandRelevantSamples > 0
            ? Double(commandPassthroughSamples) / Double(commandRelevantSamples)
            : nil
        let noSpeechFalseInsertRate = !missingSilenceReplay && noSpeechRelevantSamples > 0
            ? Double(noSpeechFalseInsertSamples) / Double(noSpeechRelevantSamples)
            : nil
        let scored = sampleResults.count - unscored
        let unintendedRewriteRate = scored > 0 ? Double(unintendedRewriteSamples) / Double(scored) : nil
        let iterations = sampleResults.first?.coordinatorObservations.count
        let complete = sampleResults.allSatisfy { $0.hasCompleteReplay && $0.coordinatorObservations.count == iterations }
        let latencyValues = complete
            ? sampleResults.compactMap { representativeLatencyMS(for: $0.coordinatorObservations) }
            : []
        let p50LatencyMS = latencyValues.isEmpty ? nil : BenchmarkScorer.percentile(latencyValues, percentile: 0.5)
        let p90LatencyMS = latencyValues.isEmpty ? nil : BenchmarkScorer.percentile(latencyValues, percentile: 0.9)
        let p99LatencyMS = latencyValues.isEmpty ? nil : BenchmarkScorer.percentile(latencyValues, percentile: 0.99)

        return PipelineAggregate(
            totalSamples: sampleResults.count,
            scoredSamples: scored,
            rawWER: rawWER,
            rawCER: rawCER,
            cleanedWER: cleanedWER,
            cleanedCER: cleanedCER,
            werDelta: {
                guard let rawWER, let cleanedWER else { return nil }
                return cleanedWER - rawWER
            }(),
            cerDelta: {
                guard let rawCER, let cleanedCER else { return nil }
                return cleanedCER - rawCER
            }(),
            improved: improved,
            unchanged: unchanged,
            regressed: regressed,
            unscored: unscored,
            termRecallAccuracy: termRecallAccuracy,
            repairMarkerPreservationRate: repairMarkerPreservationRate,
            repairResolutionRate: repairResolutionRate,
            repairExactMatchRate: repairExactMatchRate,
            unintendedRewriteRate: unintendedRewriteRate,
            literalRepairPhrasePreservationRate: literalRepairPhrasePreservationRate,
            punctuationArtifactRate: punctuationArtifactRate,
            commandPassthroughAccuracy: commandPassthroughAccuracy,
            commandPassthroughCoverageRate: commandPassthroughCoverageRate,
            noSpeechFalseInsertRate: noSpeechFalseInsertRate,
            p50LatencyMS: p50LatencyMS,
            p90LatencyMS: p90LatencyMS,
            p99LatencyMS: p99LatencyMS,
            lexicon: lexiconSummary,
            fillerImpact: fillerSummary
        )
    }

    private static func measureCoordinatorObservationsIfNeeded(
        manifest: BenchmarkManifest,
        rawOutput: RawEngineOutput,
        configuration: PipelineRunConfiguration
    ) async -> [String: [PipelineCoordinatorObservation]] {
        guard manifest.evidenceTier == .releaseSignoff,
              let manifestPath = configuration.manifestPath else {
            return [:]
        }

        let manifestURL = URL(fileURLWithPath: manifestPath)
        var results: [String: [PipelineCoordinatorObservation]] = [:]

        for sample in manifest.samples {
            let audioSourceURL = sample.audioURL(relativeTo: manifestURL)
            let engine = WhisperCLITranscriptionEngine(
                config: .init(
                    whisperCLIPath: URL(fileURLWithPath: rawOutput.whisperConfiguration.whisperCLIPath),
                    modelPath: URL(fileURLWithPath: rawOutput.whisperConfiguration.modelPath),
                    additionalArguments: rawOutput.whisperConfiguration.additionalArguments
                )
            )

            var observations: [PipelineCoordinatorObservation] = []
            observations.reserveCapacity(configuration.latencyIterations)

            for iteration in 1...configuration.latencyIterations {
                let timingRecorder = CoordinatorTimingRecorder()
                do {
                    let observation = try await BenchmarkReplay.run(source: audioSourceURL) { captureService in
                        let insertionService = TimedInsertionService(
                            base: InsertionService(
                                transports: [ClosureInsertionTransport(method: .direct) { _, _ in }]
                            ),
                            recorder: timingRecorder
                        )
                        let coordinator = SessionCoordinator(
                            captureService: captureService,
                            transcriptionEngine: TimedTranscriptionEngine(base: engine, recorder: timingRecorder),
                            cleanupEngine: TimedCleanupEngine(base: RuleBasedCleanupEngine(), recorder: timingRecorder),
                            insertionService: insertionService,
                            historyStore: TimedHistoryStore(base: captureService.history, recorder: timingRecorder),
                            lexiconService: PersonalLexiconService(entries: configuration.lexicon.entries),
                            styleProfileService: StyleProfileService(globalProfile: configuration.profile)
                        )

                        let sessionID = try await coordinator.startPressToTalk(
                            appContext: sample.appContextPreset?.appContext ?? .unknown
                        )
                        let started = Date()
                        let insertResult = try await coordinator.stopPressToTalk(
                            sessionID: sessionID,
                            languageHints: sample.languageHint.map { [$0] } ?? ["en-US"]
                        )
                        return PipelineCoordinatorObservation(
                            timingBreakdownMS: await timingRecorder.snapshot(),
                            iteration: iteration,
                            latencyMS: elapsedMilliseconds(since: started),
                            status: .success,
                            insertResult: insertResult,
                            errorMessage: nil
                        )
                    }
                    observations.append(observation)
                } catch {
                    observations.append(
                        PipelineCoordinatorObservation(
                            timingBreakdownMS: await timingRecorder.snapshot(),
                            iteration: iteration,
                            latencyMS: nil,
                            status: .failed,
                            insertResult: nil,
                            errorMessage: error.localizedDescription
                        )
                    )
                }
            }

            results[sample.id] = observations
        }

        return results
    }

    private static func containsPunctuationArtifact(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return false }
        let patterns = [
            #"^[,;:!?]"#,
            #"\s{2,}"#,
            #"\s+[,.!?]"#,
            #",\s*[!?]"#,
            #"\.\s*,"#,
            #"[.!?]\s+[a-z]"#,
            #"[!?]{2,}"#,
            #",\s*$"#,
        ]
        return patterns.contains { pattern in
            trimmed.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private static func commandComparable(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func containsRecognizableRepairMarker(_ text: String) -> Bool {
        let markers = [
            "scratch that",
            "delete that",
            "erase that",
            "never mind",
            "i mean",
            "actually",
            "no,"
        ]

        return markers.contains { marker in
            text.range(of: marker, options: [.caseInsensitive]) != nil
        }
    }

    private static func representativeLatencyMS(
        for observations: [PipelineCoordinatorObservation]
    ) -> Int? {
        let latencies = observations.compactMap(\.latencyMS).sorted()
        guard latencies.isEmpty == false else { return nil }
        guard let representative = BenchmarkScorer.percentile(latencies, percentile: 0.5) else {
            return nil
        }
        return Int(representative)
    }
}

/// Owns only the replay's disposable audio copy, history and lock files.
struct BenchmarkReplay: AudioCaptureService {
    private let source: URL
    private let directory: URL
    let history: HistoryStore

    static func run<T>(source: URL, measure: (Self) async throws -> T) async throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("steno-replay-\(UUID())", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let result: T
        do {
            result = try await measure(Self(
                source: source, directory: directory,
                history: HistoryStore(storageURL: directory.appendingPathComponent("history.json"))
            ))
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
        try files.removeItem(at: directory)
        return result
    }

    func beginCapture(sessionID: SessionID) async throws {}
    func cancelCapture(sessionID: SessionID) async {}

    func endCapture(sessionID: SessionID) async throws -> URL {
        let audio = directory.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: false)
        let copy = audio.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        return copy
    }
}

private actor CoordinatorTimingRecorder {
    private var breakdown = PipelineCoordinatorTimingBreakdown()

    func recordTranscription(_ durationMS: Int) {
        breakdown.transcriptionMS = durationMS
    }

    func recordCleanup(_ durationMS: Int) {
        breakdown.cleanupMS = durationMS
    }

    func recordInsertion(_ durationMS: Int) {
        breakdown.insertionMS = durationMS
    }

    func recordHistory(_ durationMS: Int) {
        breakdown.historyMS = durationMS
    }

    func snapshot() -> PipelineCoordinatorTimingBreakdown {
        breakdown
    }
}

private struct TimedTranscriptionEngine: TranscriptionEngine {
    let base: any TranscriptionEngine
    let recorder: CoordinatorTimingRecorder

    func transcribe(audioURL: URL, request: TranscriptionRequest) async throws -> RawTranscript {
        let started = Date()
        do {
            let transcript = try await base.transcribe(audioURL: audioURL, request: request)
            await recorder.recordTranscription(Int(Date().timeIntervalSince(started) * 1000))
            return transcript
        } catch {
            await recorder.recordTranscription(Int(Date().timeIntervalSince(started) * 1000))
            throw error
        }
    }
}

private struct TimedCleanupEngine: CleanupEngine {
    let base: any CleanupEngine
    let recorder: CoordinatorTimingRecorder

    func cleanup(
        raw: RawTranscript,
        profile: StyleProfile,
        lexicon: PersonalLexicon
    ) async throws -> CleanTranscript {
        let started = Date()
        do {
            let transcript = try await base.cleanup(raw: raw, profile: profile, lexicon: lexicon)
            await recorder.recordCleanup(Int(Date().timeIntervalSince(started) * 1000))
            return transcript
        } catch {
            await recorder.recordCleanup(Int(Date().timeIntervalSince(started) * 1000))
            throw error
        }
    }
}

private struct TimedInsertionService: InsertionServiceProtocol {
    let base: any InsertionServiceProtocol
    let recorder: CoordinatorTimingRecorder

    func insert(text: String, target: AppContext) async -> InsertResult {
        let started = Date()
        let result = await base.insert(text: text, target: target)
        await recorder.recordInsertion(Int(Date().timeIntervalSince(started) * 1000))
        return result
    }
}

private struct TimedHistoryStore: HistoryStoreProtocol {
    let base: any HistoryStoreProtocol
    let recorder: CoordinatorTimingRecorder

    func append(entry: TranscriptEntry) async throws {
        let started = Date()
        do {
            try await base.append(entry: entry)
            await recorder.recordHistory(Int(Date().timeIntervalSince(started) * 1000))
        } catch {
            await recorder.recordHistory(Int(Date().timeIntervalSince(started) * 1000))
            throw error
        }
    }

    func delete(entryID: UUID) async throws {
        try await base.delete(entryID: entryID)
    }

    func recent(limit: Int) async -> [TranscriptEntry] {
        await base.recent(limit: limit)
    }

    func search(query: String) async -> [TranscriptEntry] {
        await base.search(query: query)
    }

    func retry(
        entryID: UUID,
        using cleanupEngine: CleanupEngine,
        profile: StyleProfile,
        lexicon: PersonalLexicon
    ) async throws -> CleanTranscript {
        try await base.retry(entryID: entryID, using: cleanupEngine, profile: profile, lexicon: lexicon)
    }
}
