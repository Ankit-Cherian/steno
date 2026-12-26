import AppKit
import Darwin
import Foundation
import StenoKit

/// The recordings Steno couldn't turn into text, newest failure first. How long they last is
/// decided here and nowhere else: until one is tried again and works, until it is discarded, or
/// until Steno quits. After a crash, the next launch deletes them.
struct KeptRecordings {
    struct Item: Identifiable {
        let recording: KeptRecording
        /// Stopped by the Mac going to sleep, or failed while its text was being inserted. Its text
        /// is copied and saved, never inserted.
        let neverInserts: Bool

        var id: SessionID { recording.id }
    }

    private(set) var items: [Item] = []
    /// Where the files go. Without one, as in tests and previews, they stay where they are.
    let folder: KeptRecordingFolder?

    init(folder: KeptRecordingFolder? = nil) { self.folder = folder }

    mutating func keep(_ item: Item) {
        var item = item
        // A file that can't be moved is still kept, where macOS may clear it out after some days.
        if let directory = folder?.claim(), let moved = try? item.recording.moved(into: directory) {
            item = Item(recording: moved, neverInserts: item.neverInserts)
        }
        items.removeAll { $0.id == item.id }
        items.insert(item, at: 0)
    }

    /// Hands a recording over to be tried again. The caller keeps it again if that fails.
    mutating func take(_ id: SessionID) -> Item? {
        items.firstIndex { $0.id == id }.map { items.remove(at: $0) }
    }

    mutating func discard(_ id: SessionID) {
        take(id)?.recording.discard()
    }

    mutating func quit() {
        items.forEach { $0.recording.discard() }
        items = []
        folder?.remove()
    }
}

/// Steno's own folder for kept recordings: only its owner can read it, and backups leave it out.
/// Each running Steno has a folder of its own inside, locked while it runs, so another one that
/// starts deletes what a crash left behind and never a recording that is still waiting.
final class KeptRecordingFolder {
    private let root: URL
    private var claimed: (directory: URL, lock: Int32)?

    init(root: URL) { self.root = root }

    deinit { if let claimed { close(claimed.lock) } }

    /// This run's folder, made the first time a recording is kept. Nil when it can't be made.
    func claim() -> URL? {
        if let claimed, FileManager.default.fileExists(atPath: claimed.directory.path) { return claimed.directory }
        remove()
        var root = root
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ownerOnly: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: ownerOnly)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: ownerOnly)
        } catch {
            return nil
        }
        guard let lock = Self.lock(directory) else { return nil }
        claimed = (directory, lock)
        return directory
    }

    /// Deletes this run's folder.
    func remove() {
        guard let claimed else { return }
        try? FileManager.default.removeItem(at: claimed.directory)
        close(claimed.lock)
        self.claimed = nil
    }

    /// Deletes the folders of runs that ended without doing it themselves.
    static func removeLeftovers(in root: URL) {
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for directory in contents where UUID(uuidString: directory.lastPathComponent) != nil {
            guard let held = lock(directory) else { continue }
            try? FileManager.default.removeItem(at: directory)
            close(held)
        }
    }

    /// Nil when it isn't a folder, or a running Steno holds it. The system lets go of a lock when
    /// the app holding it ends, however it ends.
    private static func lock(_ directory: URL) -> Int32? {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); return nil }
        return descriptor
    }
}

/// How a kept recording is named in the window and the menu bar panel. Says nothing of its file.
struct KeptRecordingSummary: Identifiable, Equatable {
    /// How many are listed at once. The others move up as these are dealt with.
    static let listed = 3

    let id: SessionID
    let startedAt: Date
    let durationMS: Int

    var time: String { ClockTime.string(startedAt) }

    var length: String {
        let seconds = max(1, Int((Double(durationMS) / 1000).rounded()))
        guard seconds >= 60 else { return seconds == 1 ? "1 second" : "\(seconds) seconds" }
        let minutes = Int((Double(seconds) / 60).rounded())
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}

extension KeptRecordingSummary {
    init(_ item: KeptRecordings.Item) {
        self.init(id: item.id, startedAt: item.recording.startedAt, durationMS: item.recording.durationMS)
    }
}

/// What Steno asks before it quits with recordings still waiting. Return and Escape both keep them.
@MainActor
enum KeptRecordingsQuitPrompt {
    static func title(count: Int) -> String {
        count == 1 ? "Quit and delete the recording Steno is keeping?" : "Quit and delete the \(count) recordings Steno is keeping?"
    }

    static func message(count: Int) -> String {
        count == 1
            ? "Steno hasn’t turned it into text yet. Quitting deletes it."
            : "Steno hasn’t turned them into text yet. Quitting deletes them."
    }

    static func alert(count: Int) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title(count: count)
        alert.informativeText = message(count: count)
        // The first button answers Return.
        alert.addButton(withTitle: "Don’t Quit")
        alert.addButton(withTitle: "Quit and Delete").hasDestructiveAction = true
        return alert
    }

    /// Asks, and returns whether to quit.
    static func confirms(count: Int) -> Bool {
        // An alert gives Escape only to a button named Cancel.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isEscape(event) else { return event }
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
            return nil
        }
        defer { escape.map(NSEvent.removeMonitor) }
        NSApp.activate(ignoringOtherApps: true)
        return alert(count: count).runModal() == .alertSecondButtonReturn
    }

    static func isEscape(_ event: NSEvent) -> Bool { event.keyCode == 53 }
}
