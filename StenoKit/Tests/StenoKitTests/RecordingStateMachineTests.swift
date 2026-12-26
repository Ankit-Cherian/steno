import Foundation
import Testing
@testable import StenoKit

@Test("RecordingStateMachine enforces hands-free toggle start/stop semantics")
func recordingStateMachineHandsFreeToggle() {
    var machine = RecordingStateMachine()

    let first = machine.handleHandsFreeToggle()
    #expect(first == .start(mode: .handsFree))
    #expect(machine.state == .recordingHandsFree)

    let second = machine.handleHandsFreeToggle()
    #expect(second == .stop(mode: .handsFree))
    #expect(machine.state == .transcribing)

    let blocked = machine.handleHandsFreeToggle()
    switch blocked {
    case .ignore(let reason):
        #expect(!reason.isEmpty)
    default:
        Issue.record("Expected toggle to be ignored during transcribing")
    }

    machine.markTranscriptionCompleted()
    #expect(machine.state == .idle)
}

@Test("RecordingStateMachine keeps Option hold-to-talk independent")
func recordingStateMachineOptionFlow() {
    var machine = RecordingStateMachine()

    let start = machine.handleOptionKeyDown()
    #expect(start == .start(mode: .pressToTalk))
    #expect(machine.state == .recordingPressToTalk)

    let ignoreToggle = machine.handleHandsFreeToggle()
    switch ignoreToggle {
    case .ignore(let reason):
        #expect(!reason.isEmpty)
    default:
        Issue.record("Expected hands-free toggle to be ignored during Option recording")
    }

    let stop = machine.handleOptionKeyUp()
    #expect(stop == .stop(mode: .pressToTalk))
    #expect(machine.state == .transcribing)

    machine.markTranscriptionFailed()
    #expect(machine.state == .idle)
}

@Test("RecordingStateMachine cancels hands-free recording back to idle")
func recordingStateMachineCancelsHandsFree() {
    var machine = RecordingStateMachine()

    let start = machine.handleHandsFreeToggle()
    #expect(start == .start(mode: .handsFree))
    #expect(machine.state == .recordingHandsFree)

    let cancel = machine.handleCancel()
    #expect(cancel == .cancel(mode: .handsFree))
    #expect(machine.state == .idle)
}

@Test("RecordingStateMachine cancels press-to-talk recording back to idle")
func recordingStateMachineCancelsPressToTalk() {
    var machine = RecordingStateMachine()

    let start = machine.handleOptionKeyDown()
    #expect(start == .start(mode: .pressToTalk))
    #expect(machine.state == .recordingPressToTalk)

    let cancel = machine.handleCancel()
    #expect(cancel == .cancel(mode: .pressToTalk))
    #expect(machine.state == .idle)
}

@Test("RecordingStateMachine ignores idle cancel and cancels active transcription")
func recordingStateMachineIgnoresInvalidCancel() {
    var machine = RecordingStateMachine()

    switch machine.handleCancel() {
    case .ignore(let reason):
        #expect(!reason.isEmpty)
    default:
        Issue.record("Expected idle cancel to be ignored")
    }

    _ = machine.handleHandsFreeToggle()
    _ = machine.handleHandsFreeToggle()
    #expect(machine.state == .transcribing)

    #expect(machine.handleCancel() == .cancelTranscription)
    #expect(machine.state == .idle)
}

@Test("Recording length is capped at 30 minutes with a one-minute warning")
func recordingDurationLimitWarnsThenStops() {
    let limit = RecordingDurationLimit.standard
    #expect(limit.action(forElapsed: 0) == .none)
    #expect(limit.action(forElapsed: 28 * 60 + 59) == .none)
    #expect(limit.action(forElapsed: 29 * 60) == .warn(remainingSeconds: 60))
    #expect(limit.action(forElapsed: 29 * 60 + 30.5) == .warn(remainingSeconds: 30))
    #expect(limit.action(forElapsed: 30 * 60) == .stop)
    #expect(limit.action(forElapsed: 3 * 60 * 60) == .stop)
}

@Test("The stop is at 30 minutes exactly; only a late check moves it, to one minute after that check")
func recordingStopTime() {
    let limit = RecordingDurationLimit.standard
    let minute: TimeInterval = 60
    // Checks run once a second, so the first one past 29 minutes is always a little late.
    for late in [0, 0.02, 1, 2] { #expect(limit.stopTime(warnedAt: 29 * minute + late) == 30 * minute) }
    // A stall that ends before the limit runs past it by less than a minute.
    #expect(limit.stopTime(warnedAt: 29 * minute + 30) == 30 * minute + 30)
    #expect(limit.stopTime(warnedAt: 30 * minute) == 31 * minute)
    // A stall that ends after the limit: one minute from the first check, and no more.
    #expect(limit.stopTime(warnedAt: 35 * minute) == 36 * minute)
}
