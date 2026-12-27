import AppKit

/// How long a hosted test waits for something that must happen. Only a broken
/// behavior reaches it: on a loaded machine a one-second timer has been seen to
/// fire after 47 s, so a short ceiling fails tests whose behavior is correct.
let hangGuardCeiling: Duration = .seconds(120)

/// Waits until `condition` holds, or returns false at `hangGuardCeiling`.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + hangGuardCeiling
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// The processor time `work` takes on this thread. What else the Mac is running doesn't count, so a
/// busy one can't fail a test of how much work something is.
func processorTime(_ work: () -> Void) -> Duration {
    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    work()
    return .nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
}

/// `eventually` for state owned by the main actor.
@MainActor
func eventuallyOnMain(_ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + hangGuardCeiling
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// The pointer of whoever is using this Mac. A window that ignores the mouse lets clicks through, but
/// still hears the pointer come, move and go, and then shows its buttons or holds a result.
@MainActor
enum RealPointer {
    private static var monitor: Any?
    static var isIgnored: Bool { monitor != nil }

    /// Keeps it out of every window of this test process. A test that needs a pointer calls the view.
    static func ignore() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseEntered, .mouseExited, .mouseMoved]) { _ in nil }
    }
}
