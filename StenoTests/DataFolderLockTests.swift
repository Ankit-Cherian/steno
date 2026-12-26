import Darwin
import Foundation
import Testing
@testable import Steno

/// Two copies of Steno and one data folder. Each copy is a process of its own, started from the
/// app's own executable, which claims the folder as the app does and stops there with no window.
@Suite("One copy of Steno for each data folder", .serialized)
struct DataFolderLockTests {
    private final class Copy {
        let process = Process()
        let input = Pipe(), output = Pipe()
        var pid: pid_t { process.processIdentifier }

        /// A preview as well, so a copy that missed the test's folder still couldn't open real data.
        init(_ folder: URL) throws {
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--isolated-ui-preview"]
            process.environment = ["STENO_LOCK_FOLDER": folder.path, "STENO_LOCK_PROBE": "1"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func answer() -> String {
            String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .newlines)
        }

        /// Whether it has said anything yet that hasn't been read.
        var hasAnswered: Bool {
            var file = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            return poll(&file, 1, 0) > 0
        }

        func say(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }

        func quit() {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }

        /// Ends it with no chance to clean up.
        func crash() {
            kill(pid, SIGKILL)
            process.waitUntilExit()
        }
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("StenoLock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer {
            chmod(parent.path, 0o700)
            try? FileManager.default.removeItem(at: parent)
        }
        try body(parent.appendingPathComponent("Steno", isDirectory: true))
    }

    @Test("A second copy is refused while the first runs, and told which process has the folder")
    func secondIsRefused() throws {
        try withFolder { folder in
            let first = try Copy(folder)
            defer { first.quit() }
            #expect(first.answer() == "held")
            let second = try Copy(folder)
            defer { second.quit() }
            #expect(second.answer() == "taken by \(first.pid)")
            #expect(first.process.isRunning, "the second copy must leave the first alone")
        }
    }

    @Test("A crash frees the folder, and so does an ordinary quit", arguments: [true, false])
    func endingFreesTheFolder(crashes: Bool) throws {
        try withFolder { folder in
            let first = try Copy(folder)
            #expect(first.answer() == "held")
            if crashes { first.crash() } else { first.quit() }
            let next = try Copy(folder)
            defer { next.quit() }
            #expect(next.answer() == "held")
        }
    }

    @Test("Copies with different folders don't block each other")
    func otherFoldersAreFree() throws {
        try withFolder { folder in
            let first = try Copy(folder)
            defer { first.quit() }
            #expect(first.answer() == "held")
            let other = try Copy(folder.deletingLastPathComponent().appendingPathComponent("Steno Acceptance", isDirectory: true))
            defer { other.quit() }
            #expect(other.answer() == "held")
        }
    }

    @Test("A copy opened while the last one is closing waits for it, then opens")
    func reopeningWhileClosing() throws {
        try withFolder { folder in
            let first = try Copy(folder)
            #expect(first.answer() == "held")
            first.say("close")
            #expect(first.answer() == "closing")
            let next = try Copy(folder)
            defer { next.quit() }
            Thread.sleep(forTimeInterval: 0.5)
            #expect(!next.hasAnswered, "it didn't wait")
            first.quit()
            #expect(next.answer() == "held")
        }
    }

    @Test("A copy that never finishes closing is waited for only so long")
    func closingHasALimit() throws {
        try withFolder { folder in
            let first = try Copy(folder)
            defer { first.quit() }
            #expect(first.answer() == "held")
            first.say("close")
            #expect(first.answer() == "closing")
            guard case .takenBy(let pid) = DataFolderLock.claim(folder, closingLimit: 0.2) else {
                Issue.record("the folder was not refused")
                return
            }
            #expect(pid == first.pid)
        }
    }

    @Test("Steno still opens when the lock can't be made")
    func unavailable() throws {
        try withFolder { folder in
            chmod(folder.deletingLastPathComponent().path, 0o500)
            let copy = try Copy(folder)
            defer { copy.quit() }
            #expect(copy.answer() == "unavailable")
        }
    }

    @Test("Claiming doesn't make the folder, whose absence brings over the older app's data")
    func leavesTheFolderAlone() throws {
        try withFolder { folder in
            guard case .held = DataFolderLock.claim(folder) else {
                Issue.record("the folder was not claimed")
                return
            }
            #expect(!FileManager.default.fileExists(atPath: folder.path))
        }
    }

    @Test("The hosted tests leave the real data folder unlocked") @MainActor
    func hostedTestsHoldNothing() {
        #expect(StenoLauncher.folderLock == nil)
    }
}
