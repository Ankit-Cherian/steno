import Foundation
import Testing
@testable import StenoKit

/// Keep the directory with the fixture so locks, backups and partial writes
/// have the same lifetime as the primary file.
final class TestDirectory: Sendable {
    let url: URL

    init() throws {
        url = try Self.create()
    }

    static func create() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("StenoTest-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    deinit {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Issue.record(error)
        }
    }
}

func sessionFiles() throws -> (directory: URL, audio: URL, history: HistoryStore) {
    let directory = try TestDirectory.create()
    let audio = directory.appendingPathComponent("audio.wav")
    do {
        try Data().write(to: audio)
    } catch {
        try? FileManager.default.removeItem(at: directory)
        throw error
    }
    return (directory, audio, HistoryStore(storageURL: directory.appendingPathComponent("history.json")))
}
