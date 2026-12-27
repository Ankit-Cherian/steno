import Darwin

/// Counts what the main thread does, by the pieces of memory it asks for: every view, row, string,
/// regular expression and drawn shape takes some. Unlike time, the count is the same on a slow or
/// busy Mac.
@MainActor
enum MainThreadWork {
    private typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    /// Only the main thread writes or reads it.
    private nonisolated(unsafe) static let pieces: UnsafeMutablePointer<Int> = {
        let pointer = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        pointer.initialize(to: 0)
        return pointer
    }()

    /// Where the system calls back for each allocation and release, as its own memory tools use it.
    private static let hook = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")?.assumingMemoryBound(to: Logger?.self)

    /// How many pieces of memory the main thread asks for during `body`.
    static func count(_ body: () async throws -> Void) async throws -> Int {
        guard let hook else { throw CountingUnavailable() }
        pieces.pointee = 0
        hook.pointee = { type, _, _, _, _, _ in
            // 2 is an allocation; it runs inside malloc, so it may ask for nothing itself.
            if type & 2 != 0, pthread_main_np() == 1 { MainThreadWork.pieces.pointee += 1 }
        }
        defer { hook.pointee = nil }
        try await body()
        return pieces.pointee
    }

    struct CountingUnavailable: Error {}
}
