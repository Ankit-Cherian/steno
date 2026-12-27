#if os(macOS)
import Foundation
import Testing
@testable import StenoKit

/// The real media service on a made-up Mac, while the person dictates once or twice and also
/// plays, pauses, quits and opens the players. Afterward every app that Steno paused plays again,
/// and no other app was ever sent a command.
@Suite("Media players keep to what the listener did", .serialized)
@MainActor
struct MediaPlayersRandomWalkTests {
    @Test("Steno plays what it paused and touches nothing else", arguments: 0..<8)
    func randomListening(group: UInt64) async {
        var commands = 0
        for seed in (group * 50)..<(group * 50 + 50) {
            let walk = Walk(seed: seed)
            let problems = await walk.run()
            commands += walk.mac.commandCount
            guard problems.isEmpty else {
                Issue.record(GuardProblem("Seed \(seed): \(problems.joined(separator: "; "))"), "\(walk.mac.log.joined(separator: "\n"))")
                return
            }
        }
        // A walk in which Steno never pauses anything would prove nothing.
        #expect(commands > 50)
    }

    /// The one thing the walk above leaves out, on every player that can be paused.
    @Test("An app that the listener played and paused again during a dictation stays paused",
          arguments: SimulatedMediaMac.Kind.allCases.filter { $0 != .noSession })
    func listenerTakesAnAppBack(kind: SimulatedMediaMac.Kind) async throws {
        let mac = SimulatedMediaMac()
        mac.addPlayer("Player", kind: kind, isPlaying: true)
        let service = mac.makeService()
        let token = try #require(await service.beginInterruption())
        await mac.wait(3)
        mac.listenerPlays("Player")
        await mac.wait(1)
        mac.listenerPauses("Player")
        await mac.wait(1)
        await service.endInterruption(token: token)
        await mac.wait(10)
        withKnownIssue("Steno plays everything it paused at the end, without looking at what the listener did since") {
            #expect(mac.startedAfterTakenBack.isEmpty)
        }
        #expect(mac.violations.isEmpty)
    }
}

/// One listener, two or three players and one or two dictations, all from one seed.
@MainActor
private final class Walk {
    let mac = SimulatedMediaMac()
    private let service: MacMediaInterruptionService
    private var random: SeededGenerator
    private let ids: [String]
    private var listenerIsBusy = true

    init(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        ids = (0..<Int.random(in: 2...3, using: &random)).map { "Player\($0)" }
        mac.electedSessionIsReadable = Bool.random(using: &random)
        for id in ids {
            mac.addPlayer(
                id,
                kind: SimulatedMediaMac.Kind.allCases.randomElement(using: &random)!,
                isPlaying: Int.random(in: 0..<3, using: &random) > 0,
                commandLag: [0.02, 0.1, 0.3, 0.7].randomElement(using: &random)!,
                streamTail: [0.3, 2, 8].randomElement(using: &random)!,
                assertionTail: [0, 0, 0.2].randomElement(using: &random)!
            )
        }
        service = mac.makeService()
        self.random = random
    }

    func run() async -> [String] {
        mac.whenTimeMoves = { [weak self] in self?.maybeListen() }
        let first = Task { await dictate("first") }
        if Bool.random(using: &random) {
            // Anywhere from during the first one to well after it, and often right when it ends.
            if Bool.random(using: &random) { await first.value }
            await mac.wait(.random(in: 0...8, using: &random) / (Bool.random(using: &random) ? 1 : 8))
            await dictate("second")
        }
        await first.value
        listenerIsBusy = false
        await mac.wait(10)
        await service.settle(within: .seconds(30))
        return mac.violations + mac.leftPaused.map { "\($0) stayed paused" }
    }

    private func dictate(_ name: String) async {
        let length = [0.05, 0.4, 1.2, 3, 6].randomElement(using: &random)!
        let givesUp = Int.random(in: 0..<6, using: &random) == 0
        mac.note("\(name) dictation starts")
        let service = service
        let begin = Task { await service.beginInterruption() }
        if givesUp { begin.cancel() }
        let token = await begin.value
        // In small steps, so the listener can act at any moment of it.
        for _ in 0..<Int((length / 0.25).rounded(.up)) { await mac.wait(min(length, 0.25)) }
        mac.note("\(name) dictation ends")
        if let token { await service.endInterruption(token: token) }
    }

    private func maybeListen() {
        guard listenerIsBusy, Int.random(in: 0..<6, using: &random) == 0,
              let id = ids.randomElement(using: &random) else { return }
        switch Int.random(in: 0..<9, using: &random) {
        case 0..<3: mac.listenerPlays(id)
        case 3..<6: mac.listenerPauses(id)
        case 6: mac.quit(id)
        case 7: mac.namelessSounds = 1 - mac.namelessSounds
        default: mac.openAgain(id)
        }
    }
}
#endif
