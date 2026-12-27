import AppKit
import Foundation
import Testing

/// A misspelled symbol name draws nothing, and neither the compiler nor macOS says so.
@Suite("System symbols")
struct SystemSymbolNamesTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test("Every symbol the app names exists")
    func everySymbolExists() throws {
        var places: [String: String] = [:]
        for folder in ["Steno", "StenoKit/Sources/StenoKit"] {
            let files = try #require(FileManager.default.enumerator(at: Self.root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                for name in Self.symbols(in: try String(contentsOf: file, encoding: .utf8)) { places[name] = file.lastPathComponent }
            }
        }
        #expect(places.count > 30, "the names are not found any more: \(places.keys.sorted())")
        for (name, file) in places.sorted(by: { $0.key < $1.key }) {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "there is no symbol \(name), named in \(file)")
        }
    }

    @Test("Names are found beside a label, in a choice, and in a property that returns one")
    func findsNames() {
        let source = """
            Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            var symbolName: String {
                switch self {
                case .sound: "speaker.wave.2"
                }
            }
            Text("hello")
        """
        #expect(Self.symbols(in: source) == ["chevron.down", "chevron.right", "speaker.wave.2"])
    }

    /// Lowercase names in quotes after a symbol label, and in the body of a property or function named after one.
    private static func symbols(in source: String) -> Set<String> {
        let label = /\b(?:systemName|systemImage|systemSymbolName)\b(.*)/
        let body = /\b(?:var|func)\s+\w*(?:[sS]ymbol(?:Name)?|systemImage|icon)\b.*\{\s*$/
        let quoted = /"([a-z][a-z0-9]*(?:\.[a-z0-9]+)*)"/
        var found = Set<String>(), bodyIndent: Int?
        for line in source.split(separator: "\n") where !line.allSatisfy(\.isWhitespace) {
            let indent = line.prefix { $0 == " " }.count
            if let start = bodyIndent, indent <= start { bodyIndent = nil }
            if bodyIndent != nil { found.formUnion(line.matches(of: quoted).map { String($0.1) }) }
            if let match = line.firstMatch(of: label) { found.formUnion(match.1.matches(of: quoted).map { String($0.1) }) }
            if bodyIndent == nil, line.firstMatch(of: body) != nil { bodyIndent = indent }
        }
        return found
    }
}
