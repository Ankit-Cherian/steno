#if DEBUG
import AppKit
import StenoKit

/// `--overlay-benchmark`, with `--isolated-ui-preview`: shows the
/// listening overlay with a synthetic 30 Hz level for 60 seconds, then hides it and quits, so
/// its cost can be sampled from outside (`top -pid`). It uses no microphone, History or
/// settings. Debug builds only.
@MainActor
enum OverlayBenchmark {
    static let duration: TimeInterval = 60

    private static var presenter: WaveformOverlayPresenter?
    private static var levelTimer: Timer?

    static func runIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        guard !IsolatedAppPreview.isTestHost, arguments.contains("--isolated-ui-preview"),
              arguments.contains("--overlay-benchmark") else { return }
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: true)
        presenter.setLiveTranscriptEnabled(false)
        presenter.setStopAction {}
        presenter.setCancelAction {}
        self.presenter = presenter
        presenter.show(state: .listening(handsFree: false, elapsedSeconds: 0))

        // A speech-like level at 30 Hz: syllables rising and falling, with short pauses.
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor in
                let t = CACurrentMediaTime() - start
                let syllable = max(0, sin(t * 2 * .pi * 3.1))
                let phrase = max(0, sin(t * 2 * .pi * 0.35) + 0.25)
                presenter.updateInputLevel(Float(min(1, 0.85 * syllable * phrase)))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        levelTimer = timer

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            Task { @MainActor in
                levelTimer?.invalidate()
                levelTimer = nil
                presenter.hide()
                self.presenter = nil
                NSApp.terminate(nil)
            }
        }
    }
}
#endif
