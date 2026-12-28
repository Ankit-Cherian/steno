import AppKit
import StenoKit
import SwiftUI
import Testing
@testable import Steno

/// The work the window does, counted, with little and with a lot in it. Opening something long may
/// cost more; whatever happens while it is open may not.
@Suite("Work with a lot in the window", .serialized)
@MainActor
struct WorkWithALongHistoryTests {
    typealias F = TransitionFixtures

    /// What can happen while a page is open. The first three happen many times a second.
    enum Update: CaseIterable {
        case level, liveWords, scrolling, status, dictationArrives, searching
        var isFrequent: Bool { [.level, .liveWords, .scrolling].contains(self) }
    }

    @Test("Nothing that happens while a page is open costs more for the 1,000 dictations in it, or for one an hour long", arguments: StenoTab.allCases)
    func updates(tab: StenoTab) async throws {
        var spent: [Int: [String: Int]] = [:]
        for count in [0, 1, 100, 1_000] {
            // A hundred on each day, a very full one.
            spent[count] = try await work(on: tab, with: (0..<count).map {
                F.entry("Send Dana the notes, number \($0), before Friday.", minutesAgo: Double($0) * 7)
            })
        }
        let hour = try await work(on: tab, with: [F.entry(Self.dictation(paragraphs: 700))])
        var faults: [String] = []
        // What happens all the time takes what it takes with one short dictation, and little next to opening the page.
        for update in Update.allCases where update.isFrequent {
            let alone = spent[1]?["\(update)"] ?? 0
            for (what, work) in spent.map({ ("\($0.key) dictations", $0.value) }) + [("an hour-long dictation", hour)] {
                let once = work["\(update)", default: 0], opening = work["opening", default: 0]
                if once * 6 >= opening { faults.append("with \(what) \(update) takes \(once), and opening the page \(opening)") }
                if once >= alone * 3 / 2 + 2_000 { faults.append("\(update) takes \(once) with \(what), \(alone) with a short one") }
            }
        }
        // The rest takes a good deal less than ten times as much with ten times the dictations.
        for (name, some) in spent[100] ?? [:] {
            let many = spent[1_000]?[name] ?? 0
            if many >= some * 3 + 500 { faults.append("\(name) takes \(many) with 1,000 dictations, \(some) with 100") }
        }
        try Found.nothing(in: faults.sorted(), tab.title)
    }

    /// Words too long to be kept without memory of their own, so each one handled counts.
    private static func dictation(paragraphs: Int) -> String {
        (0..<paragraphs).map {
            "Internationalization considerations notwithstanding, telecommunications infrastructure um deteriorates unexpectedly. Paragraph identification \($0). "
        }.joined()
    }

    /// The work of opening `tab`, and of each update once it has settled.
    private func work(on tab: StenoTab, with entries: [TranscriptEntry]) async throws -> [String: Int] {
        let controller = F.sampleController(entries)
        controller.stageIsolatedPreviewLifecycle(.recordingHandsFree)
        var host: TransitionHost!
        var spent: [String: Int] = [:]
        spent["opening"] = try await MainThreadWork.count {
            host = TransitionHost(controller: controller) { ContentView(initialTab: tab) }
            await host.settle()
        }
        defer { host.close() }
        // Read once, as VoiceOver does: until then some rows are only planned.
        await host.settle { !host.nodes().isEmpty }
        for update in Update.allCases {
            var rounds: [Int] = []
            for round in 1...(update.isFrequent ? 4 : 2) {
                rounds.append(try await MainThreadWork.count {
                    switch update {
                    case .level: controller.inputLevels.send(Float(round) * 0.2)
                    case .liveWords: controller.stageIsolatedPreviewRecording(targetApp: "Mail", words: .init(stable: "Word \(round) of what was said", tail: " so far"))
                    case .scrolling:
                        let clip = host.views(NSScrollView.self).max { $0.frame.height < $1.frame.height }?.contentView
                        clip?.scroll(to: CGPoint(x: 0, y: CGFloat(round) * 3))
                    case .status: controller.status = "Status \(round)"
                    case .dictationArrives: controller.recentEntries.insert(F.entry("New one \(round)", minutesAgo: -Double(round)), at: 0)
                    case .searching:
                        guard tab == .history else { break }
                        try await host.type(String("Fri".prefix(round + 1)), into: "Search dictations")
                    }
                    for _ in 0..<3 { await host.pump(.milliseconds(1)) }
                })
            }
            // The first round doesn't count. The middle one of the rest does: on a slow Mac something that
            // a page does only once can still land in one of them.
            let settled = rounds.dropFirst().sorted()
            spent["\(update)"] = settled[settled.count / 2]
        }
        return spent
    }

    /// What someone can make longer in one place.
    enum Long: CaseIterable { case corrections, shortcuts, appStyles, dictationAsWritten, dictationCleanedAgain }

    @Test("Eight times as much in one place adds about eight times the work to opening it, not sixty", arguments: Long.allCases)
    func opening(long: Long) async throws {
        // What the page takes anyway is in all three, so only what each size adds is compared.
        let one = try await opening(long, size: 1), eight = try await opening(long, size: 8), many = try await opening(long, size: 64)
        try Found.nothing(in: many - eight < 14 * max(0, eight - one) + 50_000 ? [] : ["8 added \(eight - one), and 64 added \(many - eight)"], "\(long)")
    }

    private func opening(_ long: Long, size: Int) async throws -> Int {
        let raw = Self.dictation(paragraphs: size)
        let cleaned = raw.replacingOccurrences(of: " um", with: "")
        let entry = F.entry(cleaned, raw: raw, original: long == .dictationCleanedAgain ? raw : nil)
        let controller = F.sampleController([entry])
        var section: SettingsSection?
        switch long {
        case .corrections:
            section = .corrections
            controller.preferences.lexiconEntries = (0..<size).map { .init(term: "a spoken name of \($0)", preferred: "The preferred spelling \($0)", scope: .global) }
        case .shortcuts:
            section = .shortcuts
            controller.preferences.snippets = (0..<size).map { .init(trigger: "a spoken shortcut \($0)", expansion: "The text that it expands to \($0)") }
        case .appStyles:
            section = .cleanup
            for index in 0..<size { controller.preferences.appStyleProfiles["com.example.application-\(index)"] = controller.preferences.globalStyleProfile }
        case .dictationAsWritten, .dictationCleanedAgain: break
        }
        var host: TransitionHost!
        let spent = try await MainThreadWork.count {
            if let section {
                let session = SettingsSession(previewDraft: SettingsDraftState(saved: controller.preferences), section: section)
                host = TransitionHost(size: CGSize(width: 860, height: 1_000), controller: controller) { SettingsView(session: session) }
            } else {
                host = TransitionHost(controller: controller) { ContentView(initialTab: .history) }
            }
            await host.settle()
            if long == .dictationAsWritten { await host.keyPress(34, characters: "i", modifiers: .command) }
        }
        host.close()
        return spent
    }
}
