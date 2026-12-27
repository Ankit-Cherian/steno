import Foundation
@testable import Steno
import StenoKit
import Testing

/// Goes through the settings file value by value. The values come from the settings themselves, so a new
/// setting is tried without a change here.
@Suite("Every value in the settings file")
struct EverySettingSurvivesTests {
    /// Every setting has a value, and none is the default where that can be told apart.
    private static func full() -> AppPreferences {
        let style = StyleProfile(name: "Mail", tone: .professional, structureMode: .bullets, fillerPolicy: .minimal, commandPolicy: .passthrough)
        var preferences = AppPreferences.default
        preferences.appearance = .init(mode: .light, accent: .citron, color: .plum, atmosphereIntensity: 40, showsLineNumbers: false)
        preferences.general = .init(launchAtLoginEnabled: true, showDockIcon: false, showOnboarding: false, successNoticesShown: 2)
        preferences.hotkeys = .init(optionPressToTalkEnabled: false, handsFreeGlobalKeyCode: 105)
        preferences.recording = .init(
            inputDeviceID: "microphone", afterInserting: "always", pasteLastShortcut: "command+shift+v", captions: true,
            overlayPlaces: ["display": OverlayPlace(across: 0.25, inward: 0.5, isLow: true)], overlaySize: OverlaySize(width: 0.75, isMini: true), overlayDisplay: "display")
        preferences.lexiconEntries = [LexiconEntry(term: "kube control", preferred: "kubectl", scope: .app(bundleID: "com.example.Editor"))]
        preferences.globalStyleProfile = style
        preferences.appStyleProfiles = ["com.example.Mail": style]
        preferences.snippets = [Snippet(trigger: "sig", expansion: "Best regards")]
        return preferences
    }

    /// Steno takes the default for these without keeping what it couldn't read. Nothing else may, and one that
    /// is repaired comes off the list.
    private static let droppedToday: Set = [
        "appearance.showsLineNumbers", "general.successNoticesShown", "recording.overlayPlaces", "recording.overlaySize", "recording.overlayDisplay",
    ]

    private static func document(_ preferences: AppPreferences) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences)) as? [String: Any])
    }

    /// Puts `document` on disk, opens it as the app does, saves it and opens it again.
    private static func reopen(_ document: Any) async throws -> (loaded: AppPreferences, again: AppPreferences, files: [Data]) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("every-setting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("preferences.json")
        try JSONSerialization.data(withJSONObject: document).write(to: url)
        let store = AppPreferencesStore(storageURL: url), loaded = await store.load()
        // Twice, because the copy from before the last save is replaced by the next one.
        for _ in 0..<2 { try await store.save(loaded).get() }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).compactMap { try? Data(contentsOf: $0) }
        return (loaded, await AppPreferencesStore(storageURL: url).load(), files)
    }

    private static func nilPaths(_ value: Any, _ path: String = "") -> [String] {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional, mirror.children.isEmpty { return [path] }
        return mirror.children.flatMap { nilPaths($0.value, "\(path).\($0.label ?? "")") }
    }

    @Test("Each setting comes back as it was saved, and so does each one that is off or empty")
    func settingsComeBack() async throws {
        let full = Self.full(), document = try Self.document(full)
        #expect(Self.nilPaths(full).isEmpty, "give the new setting a value in full()")
        for place in JSONPlace.all(in: document) {
            let changed: Any
            switch place.value {
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): changed = !number.boolValue
            case let number as NSNumber: changed = number.doubleValue < 1 ? number.doubleValue / 2 : number.intValue + 1
            default: changed = place.value
            }
            let (loaded, again, _) = try await Self.reopen(place.replacing(with: changed, in: document))
            #expect(again == loaded, "\(place) set to \(changed) did not last")
            let written = JSONPlace.all(in: try Self.document(loaded)).first { $0.path == place.path }?.value
            #expect(written as? NSObject == changed as? NSObject, "\(place) was set to \(changed) and came back as \(written ?? "nothing")")
            let (off, stillOff, _) = try await Self.reopen(place.replacing(with: NSNull(), in: document))
            #expect(stillOff == off, "\(place) was switched off and came back")
        }
    }

    @Test("A value that can't be read costs no other section, and the original is kept")
    func damageStaysLocal() async throws {
        let document = try Self.document(Self.full())
        var dropped: Set<String> = []
        let sound = try await Self.document(Self.reopen(document).loaded)
        for place in JSONPlace.all(in: document) {
            guard case .key(let section)? = place.path.first else { continue }
            for damage in place.damages {
                let (loaded, _, files) = try await Self.reopen(place.replacing(with: damage.value, in: document))
                var left = try Self.document(loaded), wanted = sound
                if damage.saysMore, !files.contains(where: { $0.range(of: JSONPlace.marker) != nil }) {
                    dropped.insert(Self.droppedToday.first { "\(place)".hasPrefix($0 + ".") } ?? "\(place)")
                }
                left[section] = nil
                wanted[section] = nil
                #expect(left as NSDictionary == wanted as NSDictionary, "\(place) as \(damage.name) changed another section")
            }
        }
        #expect(dropped == Self.droppedToday, "these were read as the default, and the original is gone")
    }
}
