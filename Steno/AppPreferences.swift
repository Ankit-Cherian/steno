import Foundation
import StenoKit

struct AppPreferences: Codable, Sendable, Equatable {
    struct Appearance: Codable, Sendable, Equatable {
        var mode: StenoAppearanceMode
        var accent: StenoAccentStyle
        var recordHeroStyle: StenoRecordHeroStyle
        var atmosphereIntensity: Int
        /// The color Steno draws in. Since 1.2; a file without it starts on forest, whatever its
        /// `accent` was. The accent itself is kept for older versions, which still read it.
        var color: StenoColor
        /// Since 1.1. Absent means numbered lines, the default.
        var showsLineNumbers: Bool?

        /// Whether transcript pages number their lines.
        var lineNumbersVisible: Bool {
            get { showsLineNumbers ?? true }
            set { showsLineNumbers = newValue }
        }

        /// Defaults for new preferences only (since 1.1: follow the system).
        /// Saved files decode through `init(from:)`, which keeps the 1.0 fallbacks.
        init(
            mode: StenoAppearanceMode = .system,
            accent: StenoAccentStyle = .dodger,
            color: StenoColor = .forest,
            recordHeroStyle: StenoRecordHeroStyle = .pill,
            atmosphereIntensity: Int = 100,
            showsLineNumbers: Bool? = nil
        ) {
            self.mode = mode
            self.accent = accent
            self.color = color
            self.recordHeroStyle = recordHeroStyle
            self.atmosphereIntensity = atmosphereIntensity
            self.showsLineNumbers = showsLineNumbers
        }

        /// Files written before appearance settings existed keep the original accent.
        static let legacy = Appearance(mode: .dark, accent: .dodger, recordHeroStyle: .pill, atmosphereIntensity: 100)

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mode = try container.decodeLenientlyIfPresent(StenoAppearanceMode.self, forKey: .mode, fallback: .dark) ?? .dark
            accent = try container.decodeLenientlyIfPresent(StenoAccentStyle.self, forKey: .accent, fallback: .citron) ?? .dodger
            color = try container.decodeLenientlyIfPresent(StenoColor.self, forKey: .color, fallback: .forest) ?? .forest
            recordHeroStyle = try container.decodeLenientlyIfPresent(
                StenoRecordHeroStyle.self,
                forKey: .recordHeroStyle,
                fallback: .pill
            ) ?? .pill
            atmosphereIntensity = try container.decodeIfPresent(Int.self, forKey: .atmosphereIntensity) ?? 100
            showsLineNumbers = try? container.decodeIfPresent(Bool.self, forKey: .showsLineNumbers)
        }

        mutating func normalize() {
            atmosphereIntensity = max(0, min(100, atmosphereIntensity))
        }
    }

    struct General: Codable, Sendable, Equatable {
        var launchAtLoginEnabled: Bool
        var showDockIcon: Bool
        var showOnboarding: Bool
        /// Successful insertions that said where the text went, counted up to
        /// `DictationResultPresentation.wordsNoticeLimit`. Nil means none yet.
        var successNoticesShown: Int?

        init(
            launchAtLoginEnabled: Bool,
            showDockIcon: Bool,
            showOnboarding: Bool,
            successNoticesShown: Int? = nil
        ) {
            self.launchAtLoginEnabled = launchAtLoginEnabled
            self.showDockIcon = showDockIcon
            self.showOnboarding = showOnboarding
            self.successNoticesShown = successNoticesShown
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            launchAtLoginEnabled = try container.decodeIfPresent(Bool.self, forKey: .launchAtLoginEnabled) ?? false
            showDockIcon = try container.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? true
            showOnboarding = try container.decodeIfPresent(Bool.self, forKey: .showOnboarding) ?? false
            // A counter that can't be read starts again rather than resetting this section.
            successNoticesShown = (try? container.decodeIfPresent(Int.self, forKey: .successNoticesShown)) ?? nil
        }
    }

    /// Recording behaviour added in 1.1. Every field is optional, so files
    /// written by this version stay readable by 1.0.x.
    struct Recording: Codable, Sendable, Equatable {
        /// The Core Audio UID of the chosen microphone. Nil follows the system
        /// input.
        var inputDeviceID: String?
        /// The After inserting setting: "matters" (the default when nil),
        /// "always" or "nothing".
        var afterInserting: String?
        /// The Paste Last Dictation shortcut as `GlobalShortcut` text. Nil
        /// means unassigned, the default.
        var pasteLastShortcut: String?
        /// Captions of the live words at the bottom of the screen. Nil means off.
        var captions: Bool?
        /// Where the overlay was dragged to, by display. Changed by moving it, not in Settings. Nil
        /// means the top center everywhere.
        var overlayPlaces: [String: OverlayPlace]?
        /// How large the overlay was made, in the same way. Nil means its usual size.
        var overlaySize: OverlaySize?
        /// The display the overlay was dragged over to, by its own identifier. Nil means it goes
        /// where the front app is.
        var overlayDisplay: String?

        init(
            inputDeviceID: String? = nil,
            afterInserting: String? = nil,
            pasteLastShortcut: String? = nil,
            captions: Bool? = nil,
            overlayPlaces: [String: OverlayPlace]? = nil,
            overlaySize: OverlaySize? = nil,
            overlayDisplay: String? = nil
        ) {
            self.inputDeviceID = inputDeviceID
            self.afterInserting = afterInserting
            self.pasteLastShortcut = pasteLastShortcut
            self.captions = captions
            self.overlayPlaces = overlayPlaces
            self.overlaySize = overlaySize
            self.overlayDisplay = overlayDisplay
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            inputDeviceID = try container.decodeIfPresent(String.self, forKey: .inputDeviceID)
            afterInserting = try container.decodeIfPresent(String.self, forKey: .afterInserting)
            pasteLastShortcut = try container.decodeIfPresent(String.self, forKey: .pasteLastShortcut)
            captions = try container.decodeIfPresent(Bool.self, forKey: .captions)
            // A place that can't be read is dropped rather than resetting this section.
            let places = (try? container.decodeIfPresent(LossyDictionary<OverlayPlace>.self, forKey: .overlayPlaces)) ?? nil
            overlayPlaces = places.flatMap { $0.values.isEmpty ? nil : $0.values }
            overlaySize = (try? container.decodeIfPresent(OverlaySize.self, forKey: .overlaySize)) ?? nil
            overlayDisplay = (try? container.decodeIfPresent(String.self, forKey: .overlayDisplay)) ?? nil
        }

        /// What moving and pulling the overlay changed. Nil means nothing.
        var overlayArrangement: OverlayArrangement? {
            get {
                overlayPlaces == nil && overlaySize == nil && overlayDisplay == nil ? nil
                    : OverlayArrangement(places: overlayPlaces ?? [:], size: overlaySize ?? OverlaySize(), display: overlayDisplay)
            }
            set {
                overlayPlaces = newValue.flatMap { $0.places.isEmpty ? nil : $0.places }
                overlaySize = newValue.flatMap { $0.size == OverlaySize() ? nil : $0.size }
                overlayDisplay = newValue?.display
            }
        }

        var showsCaptions: Bool {
            get { captions ?? false }
            set { captions = newValue ? true : nil }
        }

        var successNoticeStyle: SuccessNoticeStyle {
            SuccessNoticeStyle(preferenceValue: afterInserting)
        }

        var pasteLastGlobalShortcut: GlobalShortcut? {
            GlobalShortcut(preferenceValue: pasteLastShortcut)
        }
    }

    struct Hotkeys: Codable, Sendable, Equatable {
        var optionPressToTalkEnabled: Bool
        var handsFreeGlobalKeyCode: UInt16?

        init(optionPressToTalkEnabled: Bool, handsFreeGlobalKeyCode: UInt16? = 79) {
            self.optionPressToTalkEnabled = optionPressToTalkEnabled
            self.handsFreeGlobalKeyCode = handsFreeGlobalKeyCode
        }

        private enum CodingKeys: String, CodingKey {
            case optionPressToTalkEnabled
            case handsFreeGlobalKeyCode
        }

        /// A present null means the user chose Disabled; an absent key is a
        /// file from before that choice existed and keeps the F18 default.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            optionPressToTalkEnabled = try container.decodeIfPresent(Bool.self, forKey: .optionPressToTalkEnabled) ?? true
            if !container.contains(.handsFreeGlobalKeyCode) {
                handsFreeGlobalKeyCode = 79
            } else if try container.decodeNil(forKey: .handsFreeGlobalKeyCode) {
                handsFreeGlobalKeyCode = nil
            } else {
                handsFreeGlobalKeyCode = try container.decode(UInt16.self, forKey: .handsFreeGlobalKeyCode)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(optionPressToTalkEnabled, forKey: .optionPressToTalkEnabled)
            try container.encode(handsFreeGlobalKeyCode, forKey: .handsFreeGlobalKeyCode)
        }
    }

    struct Dictation: Codable, Sendable, Equatable {
        var whisperCLIPath: String
        var modelPath: String
        var threadCount: Int
        var vadEnabled: Bool
        var vadModelPath: String
        var showLiveTranscriptWhileRecording: Bool
        var useNearbyTextForContinuation: Bool

        init(
            whisperCLIPath: String,
            modelPath: String,
            threadCount: Int,
            vadEnabled: Bool = true,
            vadModelPath: String? = nil,
            showLiveTranscriptWhileRecording: Bool = false,
            useNearbyTextForContinuation: Bool = false
        ) {
            self.whisperCLIPath = whisperCLIPath
            self.modelPath = modelPath
            self.threadCount = threadCount
            self.vadEnabled = vadEnabled
            self.vadModelPath = vadModelPath ?? WhisperRuntimeConfiguration.defaultVADModelPath(relativeTo: modelPath)
            self.showLiveTranscriptWhileRecording = showLiveTranscriptWhileRecording
            self.useNearbyTextForContinuation = useNearbyTextForContinuation
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let savedCLIPath = try container.decodeIfPresent(String.self, forKey: .whisperCLIPath)
            let savedModelPath = try container.decodeIfPresent(String.self, forKey: .modelPath)
            if let savedCLIPath, let savedModelPath {
                whisperCLIPath = savedCLIPath
                modelPath = savedModelPath
            } else {
                // A missing path is repaired to the bundled runtime on normalize.
                let defaults = AppPreferences.default.dictation
                whisperCLIPath = savedCLIPath ?? defaults.whisperCLIPath
                modelPath = savedModelPath ?? defaults.modelPath
            }
            threadCount = try container.decodeIfPresent(Int.self, forKey: .threadCount) ?? 6
            vadEnabled = try container.decodeIfPresent(Bool.self, forKey: .vadEnabled) ?? true
            let savedVAD = try container.decodeIfPresent(String.self, forKey: .vadModelPath)
            vadModelPath = savedVAD ?? WhisperRuntimeConfiguration.defaultVADModelPath(relativeTo: modelPath)
            showLiveTranscriptWhileRecording = try container.decodeIfPresent(
                Bool.self,
                forKey: .showLiveTranscriptWhileRecording
            ) ?? false
            useNearbyTextForContinuation = try container.decodeIfPresent(
                Bool.self,
                forKey: .useNearbyTextForContinuation
            ) ?? false
        }

        mutating func updateModelPath(_ newModelPath: String) {
            vadModelPath = WhisperRuntimeConfiguration.syncedVADModelPath(
                currentVADModelPath: vadModelPath,
                previousModelPath: modelPath,
                newModelPath: newModelPath
            )
            modelPath = newModelPath
        }

        mutating func repairPathsIfNeeded() {
            let fileManager = FileManager.default
            let bundledRuntime = BundledWhisperRuntime.resolvedPaths(bundle: .main, fileManager: fileManager)
            let vendorRuntime = Self.detectedVendorRoot().map { vendorRoot in
                WhisperRuntimePathCandidates(
                    whisperCLIPath: Self.detectedVendorCLIPath(
                        for: vendorRoot,
                        fileManager: fileManager
                    ),
                    modelPath: vendorRoot.appendingPathComponent("models/ggml-small.en.bin").path,
                    vadModelPath: vendorRoot.appendingPathComponent("models/ggml-silero-v6.2.0.bin").path
                )
            }
            let repaired = WhisperRuntimePathRepair.repairedSelection(
                current: .init(
                    whisperCLIPath: whisperCLIPath,
                    modelPath: modelPath,
                    vadModelPath: vadModelPath
                ),
                bundled: bundledRuntime.map {
                    WhisperRuntimePathCandidates(
                        whisperCLIPath: $0.whisperCLIPath,
                        modelPath: $0.modelPath,
                        vadModelPath: $0.vadModelPath
                    )
                },
                vendor: vendorRuntime,
                fileExists: fileManager.fileExists(atPath:)
            )

            whisperCLIPath = repaired.whisperCLIPath
            modelPath = repaired.modelPath
            vadModelPath = repaired.vadModelPath
        }

        private static func detectedVendorRoot() -> URL? {
            let fileManager = FileManager.default
            let home = fileManager.homeDirectoryForCurrentUser
            let cwd = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)

            return vendorRootCandidates(homeDirectory: home, currentDirectory: cwd).first { candidate in
                let canonicalCLI = candidate.appendingPathComponent("build-steno/bin/whisper-cli").path
                let legacyCLI = candidate.appendingPathComponent("build/bin/whisper-cli").path
                return (fileManager.fileExists(atPath: canonicalCLI)
                    || fileManager.fileExists(atPath: legacyCLI))
                    && fileManager.fileExists(atPath: candidate.appendingPathComponent("models/ggml-small.en.bin").path)
            }
        }

        static func vendorRootCandidates(
            homeDirectory: URL,
            currentDirectory: URL
        ) -> [URL] {
            [
                homeDirectory.appendingPathComponent("vendor/whisper.cpp", isDirectory: true),
                currentDirectory.appendingPathComponent("vendor/whisper.cpp", isDirectory: true),
                currentDirectory.appendingPathComponent("../vendor/whisper.cpp", isDirectory: true),
                currentDirectory.appendingPathComponent("../Steno/vendor/whisper.cpp", isDirectory: true)
            ]
        }

        private static func detectedVendorCLIPath(
            for vendorRoot: URL,
            fileManager: FileManager
        ) -> String {
            let canonical = vendorRoot.appendingPathComponent("build-steno/bin/whisper-cli").path
            if fileManager.fileExists(atPath: canonical) {
                return canonical
            }
            return vendorRoot.appendingPathComponent("build/bin/whisper-cli").path
        }
    }

    struct Insertion: Codable, Sendable, Equatable {
        var orderedMethods: [InsertionMethod]

        init(orderedMethods: [InsertionMethod]) {
            self.orderedMethods = orderedMethods
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let saved = try container.decodeIfPresent([String].self, forKey: .orderedMethods) else {
                orderedMethods = [.direct, .accessibility, .clipboardPaste]
                return
            }
            // Methods this build doesn't know are dropped; normalize() keeps clipboard paste.
            orderedMethods = saved.compactMap(InsertionMethod.init(rawValue:))
            if orderedMethods.count != saved.count {
                decoder.recordReplacedValue()
            }
        }
    }

    struct Media: Codable, Sendable, Equatable {
        var pauseDuringHandsFree: Bool
        var pauseDuringPressToTalk: Bool

        init(pauseDuringHandsFree: Bool = true, pauseDuringPressToTalk: Bool = true) {
            self.pauseDuringHandsFree = pauseDuringHandsFree
            self.pauseDuringPressToTalk = pauseDuringPressToTalk
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pauseDuringHandsFree = try container.decodeIfPresent(Bool.self, forKey: .pauseDuringHandsFree) ?? true
            pauseDuringPressToTalk = try container.decodeIfPresent(Bool.self, forKey: .pauseDuringPressToTalk) ?? true
        }
    }

    var appearance: Appearance
    var general: General
    var hotkeys: Hotkeys
    var dictation: Dictation
    var insertion: Insertion
    var media: Media
    var recording = Recording()

    var lexiconEntries: [LexiconEntry]
    var globalStyleProfile: StyleProfile
    var appStyleProfiles: [String: StyleProfile]
    var snippets: [Snippet]

    static var `default`: AppPreferences {
        let bundledRuntime = BundledWhisperRuntime.resolvedPaths()
        let vendorRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("vendor/whisper.cpp", isDirectory: true)
            .path
        let defaultCLIPath = bundledRuntime?.whisperCLIPath ?? "\(vendorRoot)/build-steno/bin/whisper-cli"
        let defaultModelPath = bundledRuntime?.modelPath ?? "\(vendorRoot)/models/ggml-small.en.bin"
        let defaultVADPath = bundledRuntime?.vadModelPath

        return AppPreferences(
            appearance: .init(),
            general: .init(
                launchAtLoginEnabled: false,
                showDockIcon: true,
                showOnboarding: true
            ),
            hotkeys: .init(
                optionPressToTalkEnabled: true,
                handsFreeGlobalKeyCode: 79
            ),
            dictation: .init(
                whisperCLIPath: defaultCLIPath,
                modelPath: defaultModelPath,
                threadCount: 6,
                vadEnabled: true,
                vadModelPath: defaultVADPath
            ),
            insertion: .init(orderedMethods: [.direct, .accessibility, .clipboardPaste]),
            media: .init(pauseDuringHandsFree: true, pauseDuringPressToTalk: true),
            lexiconEntries: [
                LexiconEntry(term: "stenoh", preferred: "Steno", scope: .global),
                LexiconEntry(term: "steno kit", preferred: "StenoKit", scope: .global)
            ],
            globalStyleProfile: .init(
                name: "Default",
                tone: .natural,
                structureMode: .paragraph,
                fillerPolicy: .balanced,
                commandPolicy: .transform
            ),
            appStyleProfiles: [:],
            snippets: []
        )
    }

    mutating func normalize() {
        appearance.normalize()
        dictation.repairPathsIfNeeded()
        let supported: Set<InsertionMethod> = [.direct, .accessibility, .clipboardPaste]
        var seen: Set<InsertionMethod> = []
        var normalized: [InsertionMethod] = []

        for method in insertion.orderedMethods where supported.contains(method) && !seen.contains(method) {
            normalized.append(method)
            seen.insert(method)
        }

        if !seen.contains(.clipboardPaste) {
            normalized.append(.clipboardPaste)
        }

        insertion.orderedMethods = normalized
        dictation.threadCount = max(1, min(16, dictation.threadCount))
        if recording.inputDeviceID?.isEmpty == true {
            recording.inputDeviceID = nil
        }
    }
}

extension AppPreferences {
    /// Decodes each section on its own. A missing section uses its default; a
    /// section, word correction, text shortcut or app profile that can't be read
    /// falls back or is skipped without affecting the rest of the file.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppPreferences.default
        appearance = Self.section(.appearance, in: container) ?? .legacy
        general = Self.section(.general, in: container) ?? defaults.general
        hotkeys = Self.section(.hotkeys, in: container) ?? defaults.hotkeys
        dictation = Self.section(.dictation, in: container) ?? defaults.dictation
        insertion = Self.section(.insertion, in: container) ?? defaults.insertion
        media = Self.section(.media, in: container) ?? defaults.media
        recording = Self.section(.recording, in: container) ?? defaults.recording
        lexiconEntries = Self.section(.lexiconEntries, in: container, as: LossyArray<LexiconEntry>.self)?
            .elements ?? defaults.lexiconEntries
        globalStyleProfile = Self.section(.globalStyleProfile, in: container) ?? defaults.globalStyleProfile
        appStyleProfiles = Self.section(.appStyleProfiles, in: container, as: LossyDictionary<StyleProfile>.self)?
            .values ?? defaults.appStyleProfiles
        snippets = Self.section(.snippets, in: container, as: LossyArray<Snippet>.self)?
            .elements ?? defaults.snippets
    }

    private static func section<T: Decodable>(
        _ key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>,
        as type: T.Type = T.self
    ) -> T? {
        guard container.contains(key) else { return nil }
        do {
            return try container.decode(T.self, forKey: key)
        } catch {
            try? container.superDecoder(forKey: key).recordReplacedValue()
            return nil
        }
    }
}
