#if os(macOS)
import CoreGraphics
import Foundation
import Testing
@testable import StenoKit

/// Random typing on a made-up keyboard, sent through the callback that the real event tap uses.
/// The app in front sees a whole key press, repeats and release included, or none of it. Steno
/// takes only its own keys, answers each taken press once, and an Option press is a dictation only
/// when nothing else was pressed with it.
@Suite("Keys that Steno takes, and keys it leaves alone", .serialized)
@MainActor
struct KeyboardRandomWalkTests {
    @Test("A press is taken whole or left alone", arguments: 0..<8)
    func randomTyping(group: UInt64) async throws {
        var taken = 0
        for seed in (group * 40)..<(group * 40 + 40) {
            let keyboard = try RandomKeyboard(seed: seed)
            let problems = try await keyboard.type(steps: 60)
            taken += keyboard.takenPresses
            guard problems.isEmpty else {
                Issue.record(GuardProblem("Seed \(seed): \(problems.joined(separator: "; "))"), "\(keyboard.log.joined(separator: "\n"))")
                return
            }
        }
        // Typing that never touched one of Steno's keys would prove nothing.
        #expect(taken > 10)
    }

    /// The cases the walk above sets aside: a repeat is judged by the modifiers of the moment, not
    /// by what happened to the press it belongs to.
    @Test("A held key's repeats follow its key-down, whatever modifier comes or goes", arguments: [
        HeldKey(key: .handsFree, before: [], after: [.shift]),
        HeldKey(key: .handsFree, before: [.shift], after: []),
        HeldKey(key: .letterV, before: [], after: [.control, .option]),
    ])
    private func repeatsFollowTheirPress(held: HeldKey) throws {
        let keyboard = try RandomKeyboard(seed: 0)
        keyboard.set(held.before)
        try keyboard.press(held.key)
        keyboard.set(held.after)
        try keyboard.repeatKey(held.key)
        #expect(keyboard.problems.isEmpty)
        withKnownIssue("Repeats are matched with the modifiers held now, not with the press they belong to") {
            #expect(keyboard.knownProblems.isEmpty)
        }
        keyboard.stop()
    }
}

private struct HeldKey: Sendable {
    let key: RandomKeyboard.Key
    let before: PressToTalkKeyFilter.Modifiers
    let after: PressToTalkKeyFilter.Modifiers
}

@MainActor
private final class RandomKeyboard {
    enum Key: UInt16, CaseIterable {
        case handsFree = 79, otherHandsFree = 80, escape = 53, letterV = 9, letterK = 40, arrow = 123
    }

    /// What became of a press when it went down.
    private struct Press {
        let wasTaken: Bool
        let modifiers: PressToTalkKeyFilter.Modifiers
    }

    private(set) var log: [String] = []
    private(set) var takenPresses = 0
    private(set) var problems: [String] = []
    /// What today's app gets wrong. See `repeatsFollowTheirPress`.
    private(set) var knownProblems: [String] = []
    private var random: SeededGenerator
    private var refcon: UnsafeMutableRawPointer?
    private var monitor: MacHotkeyMonitor!

    private var modifiers: PressToTalkKeyFilter.Modifiers = []
    /// The monitor hasn't heard of the last change yet.
    private var isLate = false
    private var down: [Key: Press] = [:]
    /// Seconds since startup, a little ahead of the real clock, so debouncing never applies.
    private var now = ProcessInfo.processInfo.systemUptime

    /// Answers from the monitor, in the order they came.
    private var answers: [String] = []
    private var expectedAnswers = 0

    /// The presses that began with Option alone, and whether another key went down during each.
    /// The monitor answers a little later, so its answers are matched by their order.
    private var optionPresses: [Bool] = []
    private var optionPressIsOn = false
    private var recording = false
    private var starts = 0

    init(seed: UInt64) throws {
        random = SeededGenerator(seed: seed)
        monitor = MacHotkeyMonitor(
            currentModifierFlags: { [weak self] in self?.modifiers.contains(.option) == true ? .option : [] },
            makeEventTap: { [weak self] refcon in
                self?.refcon = refcon
                return CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
            },
            isTapEnabled: { _ in true },
            enableTap: { _ in }
        )
        monitor.typedCharacter = { code, _ in code == Key.letterV.rawValue ? "v" : nil }
        monitor.globalToggleKeyCode = Key.handsFree.rawValue
        monitor.pasteLastShortcut = GlobalShortcut(preferenceValue: "control+option+9")
        monitor.onToggleHandsFree = { [weak self] in self?.answers.append("toggle") }
        monitor.onHandsFreeEscape = { [weak self] in self?.answers.append("escape") }
        monitor.onPasteLastShortcut = { [weak self] in
            guard let self else { return }
            answers.append("paste")
            if recording { problems.append("Paste Last came while an Option press was still recording") }
        }
        monitor.onPressToTalkStart = { [weak self] in
            guard let self else { return }
            log.append("  → starts")
            if recording { problems.append("a second start before the first press ended") }
            recording = true
            starts += 1
        }
        monitor.onPressToTalkConfirmed = { [weak self] in
            guard let self else { return }
            log.append("  → is a dictation")
            if !recording { problems.append("confirmed without a start") }
        }
        monitor.onPressToTalkStop = { [weak self] in
            guard let self else { return }
            log.append("  → stops")
            if !recording { problems.append("a stop without a start") }
            if optionPresses[starts - 1] { problems.append("an Option shortcut was taken for a dictation") }
            recording = false
        }
        monitor.onPressToTalkDiscarded = { [weak self] in
            guard let self else { return }
            log.append("  → is thrown away")
            if !recording { problems.append("a discard without a start") }
            recording = false
        }
        monitor.start()
    }

    func type(steps: Int) async throws -> [String] {
        for _ in 0..<steps where problems.isEmpty {
            now = max(now + 0.3, ProcessInfo.processInfo.systemUptime)
            switch Int.random(in: 0..<20, using: &random) {
            case 0..<6: try press(freeKeys.randomElement(using: &random))
            case 6..<9: try repeatKey(down.keys.sorted { $0.rawValue < $1.rawValue }.randomElement(using: &random))
            case 9..<14: try release(down.keys.sorted { $0.rawValue < $1.rawValue }.randomElement(using: &random))
            case 14..<18: changeModifiers()
            case 18:
                monitor.discardsHandsFreeWithEscape.toggle()
                log.append("Escape \(monitor.discardsHandsFreeWithEscape ? "discards" : "is ordinary")")
            case _ where down[.handsFree] == nil && down[.otherHandsFree] == nil:
                let other = monitor.globalToggleKeyCode == Key.handsFree.rawValue ? Key.otherHandsFree : .handsFree
                monitor.globalToggleKeyCode = other.rawValue
                log.append("hands-free key is \(other)")
            default: break
            }
            // Sometimes the next key comes before Steno has answered the last one.
            if Bool.random(using: &random) { await mainQueueToDrain() }
        }
        for key in down.keys.sorted(by: { $0.rawValue < $1.rawValue }) { try release(key) }
        set([])
        await mainQueueToDrain()
        if recording { problems.append("an Option press never ended") }
        if starts != optionPresses.count { problems.append("\(optionPresses.count) Option presses, \(starts) starts") }
        if answers.count != expectedAnswers {
            problems.append("\(expectedAnswers) presses of Steno’s keys got \(answers.count) answers: \(answers)")
        }
        stop()
        return problems
    }

    func stop() { monitor.stop() }

    private var freeKeys: [Key] { Key.allCases.filter { down[$0] == nil } }

    func press(_ key: Key?) throws {
        guard let key else { return }
        let isStenos = switch key {
        case .handsFree, .otherHandsFree: key.rawValue == monitor.globalToggleKeyCode && modifiers.isEmpty
        case .escape: monitor.discardsHandsFreeWithEscape && modifiers.isEmpty
        case .letterV: modifiers == [.control, .option]
        case .letterK, .arrow: false
        }
        if optionPressIsOn { optionPresses[optionPresses.count - 1] = true }
        let taken = try send(.keyDown, key)
        log.append("\(key) down, \(taken ? "taken" : "seen")")
        down[key] = Press(wasTaken: taken, modifiers: modifiers)
        if taken { takenPresses += 1 }
        if isStenos { expectedAnswers += 1 }
        if taken != isStenos { problems.append("\(key) was \(taken ? "taken" : "left") with \(modifiers)") }
    }

    func repeatKey(_ key: Key?) throws {
        guard let key, let press = down[key] else { return }
        let taken = try send(.keyDown, key, repeats: true)
        log.append("\(key) repeats, \(taken ? "taken" : "seen")")
        guard taken != press.wasTaken else { return }
        let problem = "\(key) was \(press.wasTaken ? "taken" : "seen") when it went down, and its repeat was \(taken ? "taken" : "seen")"
        let isKnown = switch key {
        case .handsFree, .otherHandsFree: modifiers != press.modifiers
        case .letterV: !press.wasTaken
        case .escape, .letterK, .arrow: false
        }
        if isKnown { knownProblems.append(problem) } else { problems.append(problem) }
    }

    private func release(_ key: Key?) throws {
        guard let key, let press = down.removeValue(forKey: key) else { return }
        let taken = try send(.keyUp, key)
        log.append("\(key) up, \(taken ? "taken" : "seen")")
        if taken != press.wasTaken {
            problems.append("\(key) was \(press.wasTaken ? "taken" : "seen") when it went down, and its release was \(taken ? "taken" : "seen")")
        }
    }

    private func changeModifiers() {
        var changed = modifiers
        let one: PressToTalkKeyFilter.Modifiers = [.option, .option, .command, .control, .shift].randomElement(using: &random)!
        if changed.contains(one) { changed.remove(one) } else { changed.insert(one) }
        set(changed)
    }

    func set(_ changed: PressToTalkKeyFilter.Modifiers) {
        let hadOption = modifiers.contains(.option)
        if changed == [.option], !hadOption {
            optionPresses.append(false)
            optionPressIsOn = true
        }
        if !changed.contains(.option) { optionPressIsOn = false }
        modifiers = changed
        hearOfLateModifiers()
        // Keys and modifiers reach Steno by two ways, so a key can overtake the modifier before it.
        isLate = optionPressIsOn && hadOption && Bool.random(using: &random)
        log.append("modifiers \(changed.rawValue)\(isLate ? ", heard late" : "")")
        if !isLate { monitor.receive(.modifiersChanged(changed), at: now) }
    }

    private func hearOfLateModifiers() {
        if isLate { monitor.receive(.modifiersChanged(modifiers), at: now) }
        isLate = false
    }

    /// Returns whether the app in front never sees the key.
    private func send(_ type: CGEventType, _ key: Key, repeats: Bool = false) throws -> Bool {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key.rawValue, keyDown: type == .keyDown))
        var flags: CGEventFlags = []
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        event.flags = flags
        event.timestamp = CGEventTimestamp(now * 1_000_000_000)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeats ? 1 : 0)
        let proxy = try #require(OpaquePointer(bitPattern: 1))
        let isTaken = MacHotkeyMonitor.eventTapCallback(proxy, type, event, refcon) == nil
        // The key monitors hear only what the tap let through.
        if !isTaken, type == .keyDown { monitor.receive(.keyDown, at: now) }
        hearOfLateModifiers()
        return isTaken
    }
}
#endif
