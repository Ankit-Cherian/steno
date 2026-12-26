import Foundation

/// Keeps two running copies of Steno off the same data. The copy that opens a data folder holds
/// this until it ends, and the system lets go of it then, however the copy ended.
///
/// The lock file sits beside the folder, not in it: a missing folder is how Steno knows to bring
/// over the data of the app it used to be.
final class DataFolderLock {
    enum Claim {
        case held(DataFolderLock)
        /// Another copy has the folder. Its process identifier, when it could be read.
        case takenBy(pid_t?)
        /// The file couldn't be made or locked, as in a read-only folder.
        case unavailable
    }

    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
        write(isClosing: false)
    }

    deinit { close(descriptor) }

    /// Claims `folder` for this process. A copy that is on its way out is waited for, up to
    /// `closingLimit` seconds, so quitting Steno and opening it again works.
    static func claim(_ folder: URL, closingLimit: TimeInterval = 20) -> Claim {
        let descriptor = open(url(for: folder).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return .unavailable }
        let deadline = Date(timeIntervalSinceNow: closingLimit)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            guard errno == EWOULDBLOCK else {
                close(descriptor)
                return .unavailable
            }
            let holder = holder(in: descriptor)
            guard holder.isClosing, Date() < deadline else {
                close(descriptor)
                return .takenBy(holder.pid)
            }
            usleep(50_000)
        }
        return .held(DataFolderLock(descriptor: descriptor))
    }

    /// Tells a copy that is starting to wait for this one, which has begun to quit.
    func markClosing() { write(isClosing: true) }

    static func url(for folder: URL) -> URL {
        folder.deletingLastPathComponent().appendingPathComponent(".\(folder.lastPathComponent).lock")
    }

    // MARK: What the file says

    private static let closing = "closing"

    private func write(isClosing: Bool) {
        let text = Data("\(getpid()) \(isClosing ? Self.closing : "open")\n".utf8)
        ftruncate(descriptor, 0)
        _ = text.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
    }

    private static func holder(in descriptor: Int32) -> (pid: pid_t?, isClosing: Bool) {
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = max(0, pread(descriptor, &bytes, bytes.count, 0))
        let words = String(decoding: bytes.prefix(count), as: UTF8.self).split(whereSeparator: \.isWhitespace)
        return (words.first.flatMap { pid_t($0) }, words.dropFirst().first.map { $0 == closing } ?? false)
    }
}
