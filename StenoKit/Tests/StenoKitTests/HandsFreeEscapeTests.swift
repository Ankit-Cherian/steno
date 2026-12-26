#if os(macOS)
import CoreGraphics
import Foundation
import Testing
@testable import StenoKit

@Suite("Escape during a hands-free recording")
struct HandsFreeEscapeFilterTests {
    private let escape = HandsFreeEscapeFilter.escapeKeyCode

    private func down(_ code: UInt16? = nil, repeats: Bool = false, modifiers: Bool = false) -> HandsFreeKeyFilter.Event {
        .keyDown(keyCode: code ?? escape, isRepeat: repeats, hasModifiers: modifiers)
    }

    @Test("Discards once, and swallows the press, its repeats and its key-up")
    func discardsAndSwallows() {
        var filter = HandsFreeEscapeFilter()
        filter.isArmed = true
        #expect(filter.handle(down()) == .init(swallow: true, discard: true))
        // The recording has ended by the time the key repeats and comes up.
        filter.isArmed = false
        #expect(filter.handle(down(repeats: true)) == .init(swallow: true))
        #expect(filter.handle(.keyUp(keyCode: escape)) == .init(swallow: true, ended: true))
        #expect(filter.handle(down()) == .pass)
        #expect(filter.handle(.keyUp(keyCode: escape)) == .pass)
    }

    @Test("Passes through with a modifier, for other keys, and when nothing is recording hands-free")
    func passesThrough() {
        var filter = HandsFreeEscapeFilter()
        #expect(filter.handle(down()) == .pass)
        filter.isArmed = true
        // This press began before the recording, so the app has already seen its key-down.
        #expect(filter.handle(down(repeats: true)) == .pass)
        #expect(filter.handle(.keyUp(keyCode: escape)) == .pass)
        #expect(filter.handle(down(modifiers: true)) == .pass)
        #expect(filter.handle(.keyUp(keyCode: escape)) == .pass)
        #expect(filter.handle(down(36)) == .pass)
    }

    @Test("A lost key-up never keeps a later Escape from the app")
    func lostKeyUp() {
        var filter = HandsFreeEscapeFilter()
        filter.isArmed = true
        _ = filter.handle(down())
        filter.isArmed = false
        #expect(filter.handle(down()) == .init(ended: true))
        #expect(filter.handle(.keyUp(keyCode: escape)) == .pass)
    }
}

@MainActor
@Suite("The discard button and Escape", .serialized)
struct OverlayEscapeDiscardTests {
    private func makePresenter() -> (WaveformOverlayPresenter, () -> Int) {
        let presenter = WaveformOverlayPresenter(observeAccessibilityChanges: false)
        presenter.hostedEvidencePrepareOffscreen()
        final class Count { var value = 0 }
        let count = Count()
        presenter.setCancelAction { count.value += 1 }
        return (presenter, { count.value })
    }

    @Test("Escape does what the discard button does while listening, and nothing at any other time")
    func escapeActsOnlyWhileListening() {
        let (presenter, cancels) = makePresenter()
        defer { presenter.hide() }
        presenter.discardRecording()
        #expect(cancels() == 0)
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 1))
        presenter.discardRecording()
        #expect(cancels() == 1)
        presenter.show(state: .discarded(undoUntil: Date().addingTimeInterval(5)))
        presenter.discardRecording()
        presenter.show(state: .transcribing)
        presenter.discardRecording()
        presenter.show(state: .inserted)
        presenter.discardRecording()
        #expect(cancels() == 1)
    }

    @Test("The button names Escape only while Escape works")
    func helpFollowsAvailability() {
        let (presenter, _) = makePresenter()
        defer { presenter.hide() }
        presenter.show(state: .listening(handsFree: true, elapsedSeconds: 1))
        #expect(presenter.hostedEvidenceDiscardHelp().toolTip == "Discard")
        presenter.setEscapeDiscards(true)
        #expect(presenter.hostedEvidenceDiscardHelp().toolTip == "Discard (Esc)")
        #expect(presenter.hostedEvidenceDiscardHelp().help == "You can also press Escape to discard.")
        presenter.setEscapeDiscards(false)
        #expect(presenter.hostedEvidenceDiscardHelp().toolTip == "Discard")
        #expect(presenter.hostedEvidenceDiscardHelp().help?.isEmpty != false)
    }
}

@MainActor
@Suite("MacHotkeyMonitor with Escape for hands-free")
struct MacHotkeyMonitorEscapeTests {
    /// Sends keys through the monitor's own callback, as the event tap does.
    @MainActor
    private final class Tap {
        var accepts = true
        private(set) var isInstalled = false
        private(set) var installs = 0
        private(set) var enableRequests = 0
        private var refcon: UnsafeMutableRawPointer?

        func makeMonitor() -> MacHotkeyMonitor {
            let monitor = MacHotkeyMonitor(
                makeEventTap: { refcon in
                    self.refcon = refcon
                    self.installs += 1
                    return CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
                },
                isTapEnabled: { _ in self.accepts && self.enableRequests > 0 },
                enableTap: { _ in self.enableRequests += 1 }
            )
            monitor.isOptionPressToTalkEnabled = false
            monitor.globalToggleKeyCode = nil
            return monitor
        }

        /// Returns whether the app in front would see the key.
        func press(_ type: CGEventType, key: CGKeyCode = 53, flags: CGEventFlags = [], repeats: Bool = false) throws -> Bool {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown))
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
            let proxy = try #require(OpaquePointer(bitPattern: 1))
            return MacHotkeyMonitor.eventTapCallback(proxy, type, event, refcon) != nil
        }
    }

    @Test("With no key set, the listener comes for the recording and goes after the swallowed key-up")
    func listenerComesAndGoes() async throws {
        let tap = Tap()
        let monitor = tap.makeMonitor()
        var available: [Bool] = []
        var discards = 0
        monitor.onHandsFreeEscapeAvailabilityChanged = { available.append($0) }
        monitor.onHandsFreeEscape = {
            discards += 1
            monitor.discardsHandsFreeWithEscape = false
        }
        monitor.start()
        defer { monitor.stop() }
        #expect(tap.installs == 0 && !monitor.hasEventTap)

        monitor.discardsHandsFreeWithEscape = true
        #expect(monitor.hasEventTap && available == [true])
        #expect(try !tap.press(.keyDown))
        #expect(await eventuallyOnMain { discards == 1 })
        #expect(available == [true, false])
        #expect(monitor.hasEventTap, "the listener has to stay for the key-up")
        #expect(try !tap.press(.keyDown, repeats: true))
        #expect(try !tap.press(.keyUp))
        #expect(await eventuallyOnMain { !monitor.hasEventTap })
        #expect(discards == 1)
    }

    @Test("Stopping the recording another way lets the listener go at once")
    func listenerGoesWithoutEscape() {
        let tap = Tap()
        let monitor = tap.makeMonitor()
        monitor.start()
        defer { monitor.stop() }
        monitor.discardsHandsFreeWithEscape = true
        #expect(monitor.hasEventTap)
        monitor.discardsHandsFreeWithEscape = false
        #expect(!monitor.hasEventTap)
    }

    @Test("Escape with a modifier reaches the app and discards nothing",
          arguments: [CGEventFlags.maskCommand, .maskAlternate, .maskControl, .maskShift])
    func modifiersPassThrough(flag: CGEventFlags) async throws {
        let tap = Tap()
        let monitor = tap.makeMonitor()
        var discards = 0
        monitor.onHandsFreeEscape = { discards += 1 }
        monitor.start()
        defer { monitor.stop() }
        monitor.discardsHandsFreeWithEscape = true
        #expect(try tap.press(.keyDown, flags: flag))
        #expect(try tap.press(.keyUp, flags: flag))
        try await Task.sleep(for: .milliseconds(20))
        #expect(discards == 0)
    }

    @Test("When only another key needs the listener, Escape reaches the app")
    func otherwisePassesThrough() async throws {
        let tap = Tap()
        let monitor = tap.makeMonitor()
        var discards = 0
        monitor.onHandsFreeEscape = { discards += 1 }
        monitor.globalToggleKeyCode = 79
        monitor.start()
        defer { monitor.stop() }
        #expect(try tap.press(.keyDown))
        #expect(try tap.press(.keyUp))
        try await Task.sleep(for: .milliseconds(20))
        #expect(discards == 0 && monitor.hasEventTap)
    }

    @Test("A refused listener is never reported as listening")
    func refusedListener() {
        let monitor = MacHotkeyMonitor(makeEventTap: { _ in nil })
        monitor.isOptionPressToTalkEnabled = false
        monitor.globalToggleKeyCode = nil
        var available: [Bool] = []
        monitor.onHandsFreeEscapeAvailabilityChanged = { available.append($0) }
        monitor.start()
        defer { monitor.stop() }
        monitor.discardsHandsFreeWithEscape = true
        #expect(available.isEmpty)
    }

    @Test("A listener macOS would not turn on is asked again, without a new recording or a restart")
    func refusedEnableIsRetried() async {
        let tap = Tap()
        tap.accepts = false
        let monitor = tap.makeMonitor()
        monitor.globalToggleKeyCode = 79
        var statuses: [HotkeyRegistrationStatus] = []
        monitor.onRegistrationStatusChanged = { statuses.append($0) }
        monitor.start()
        defer { monitor.stop() }
        #expect(statuses.count == 1 && statuses.last != .registered)
        tap.accepts = true
        #expect(await eventuallyOnMain { statuses.last == .registered })
    }

    @Test("Retries slow down and never stop")
    func retryDelays() {
        #expect((1...8).map(EventTapReenablePolicy.retryDelay(afterFailures:)) == [0.5, 1, 2, 4, 8, 16, 30, 30])
    }
}
#endif
