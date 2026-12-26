import AppKit
import StenoKit

/// Where the app starts. It claims the data folder before anything else exists, so a second copy
/// never reaches the shortcuts, the microphone, a player, History or Insights.
@main
@MainActor
enum StenoLauncher {
    /// Held until the app ends.
    private(set) static var folderLock: DataFolderLock?

    static func main() {
        guard let folder = dataFolder else { return StenoApp.main() }
        let claim = DataFolderLock.claim(folder)
        #if DEBUG
        if ProcessInfo.processInfo.environment[lockProbeKey] != nil { return answerProbe(claim) }
        #endif
        switch claim {
        case .held(let lock): folderLock = lock
        case .unavailable: break
        case .takenBy(let pid): return SecondCopy.sayAlreadyOpen(folder: folder, first: pid)
        }
        SecondCopy.answerOthers(folder: folder)
        StenoApp.main()
    }

    /// The folder this copy keeps its data in. Nil for hosted tests, previews and benchmarks,
    /// which each make one of their own.
    private static var dataFolder: URL? {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment[lockFolderKey] { return URL(fileURLWithPath: path, isDirectory: true) }
        if IsolatedAppPreview.isTestHost || IsolatedAppPreview.isRequested || PipelineBenchmark.isRequested { return nil }
        #endif
        return LaunchConfiguration.current.storage.dataDirectory
    }

    #if DEBUG
    /// Names the folder to lock in place of the real one, for a test or a preview.
    static let lockFolderKey = "STENO_LOCK_FOLDER"
    /// Says how the claim went and stops there, with no app. For tests that need two processes.
    static let lockProbeKey = "STENO_LOCK_PROBE"

    private static func answerProbe(_ claim: DataFolderLock.Claim) {
        switch claim {
        case .held(let lock):
            print("held")
            fflush(stdout)
            // Until the test closes the pipe or ends this process.
            while let line = readLine() { if line == "close" { lock.markClosing(); print("closing"); fflush(stdout) } }
            withExtendedLifetime(lock) {}
        case .takenBy(let pid): print("taken by \(pid ?? 0)")
        case .unavailable: print("unavailable")
        }
    }
    #endif
}

/// What a copy of Steno does when another one already has its data: brings that one forward,
/// says so, and ends. It never quits or changes the other.
@MainActor
enum SecondCopy {
    static let title = "Steno is already open"
    static let message = "Only one copy of Steno can use your dictations and settings at a time, so this one will close."

    private static let showRequest = Notification.Name("io.stenoapp.steno.show-main-window")

    static func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Show Steno")
        return alert
    }

    static func sayAlreadyOpen(folder: URL, first pid: pid_t?) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        app.activate(ignoringOtherApps: true)
        alert().runModal()
        // The first copy opens its window if it was closed. macOS lets it come forward because
        // this copy, which is in front, gives way to it.
        if let pid, let first = NSRunningApplication(processIdentifier: pid), first.bundleIdentifier == Bundle.main.bundleIdentifier {
            if #available(macOS 14.0, *) { app.yieldActivation(to: first) }
            first.activate(options: .activateAllWindows)
        }
        DistributedNotificationCenter.default().postNotificationName(
            showRequest, object: folder.standardizedFileURL.path, userInfo: nil, deliverImmediately: true)
    }

    /// Shows the main window when a second copy using the same folder asks.
    static func answerOthers(folder: URL) {
        DistributedNotificationCenter.default().addObserver(
            forName: showRequest, object: folder.standardizedFileURL.path, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SettingsRouter.shared.openMainWindow() }
        }
    }
}
