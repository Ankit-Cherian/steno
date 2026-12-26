import AppKit
import CoreText
import SwiftUI
import StenoKit

/// Registers the bundled fonts with the process: Archivo and Azeret Mono, which the overlay and
/// the shared type roles ask for by name.
@MainActor
enum AppFontRegistry {
    private static var didRegister = false

    static func registerIfNeeded() {
        guard !didRegister, let resourceURL = Bundle.main.resourceURL else {
            return
        }

        let fileManager = FileManager.default
        let enumerator = fileManager.enumerator(
            at: resourceURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension.lowercased() == "ttf" else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }

        didRegister = true
    }
}

@MainActor
enum StenoDesign {
    static let windowMinWidth: CGFloat = 940
    static let windowIdealWidth: CGFloat = 1120
    static let windowMinHeight: CGFloat = 640
    static let windowIdealHeight: CGFloat = 760

    static func appDisplayName(for bundleID: String) -> String {
        guard !bundleID.isEmpty else { return "Unknown" }
        if let name = installedAppName(for: bundleID) { return name }
        return bundleID.components(separatedBy: ".").last ?? bundleID
    }

    /// The name of the installed app with this bundle ID, or nil when none is installed.
    static func installedAppName(for bundleID: String) -> String? {
        guard !bundleID.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return url.deletingPathExtension().lastPathComponent
    }

    static func whisperModelDisplayName(for modelPath: String) -> String {
        let filename = URL(fileURLWithPath: modelPath).deletingPathExtension().lastPathComponent
        guard !filename.isEmpty else { return "unknown" }

        return filename
            .replacingOccurrences(of: "ggml-", with: "")
            .replacingOccurrences(of: "model-", with: "")
    }
}
