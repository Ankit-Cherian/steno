import AppKit
import Foundation
import OSLog
import Testing
@testable import Steno
@testable import StenoKit

/// Why something about a dictation must stay private.
enum Secret: CaseIterable {
    /// Its recording began while a password field had the focus.
    case beganInPasswordField
    /// The password field was found when the words were about to go in.
    case refusedAtPasswordField
    /// The words are ordinary, and what they push off the clipboard is a password.
    case passwordOnTheClipboard
}

/// Every way a dictation gets onto the clipboard again later. A new one that writes there itself
/// is refused by the `plain-clipboard-copy` rule in scripts/ci/code-rules.toml.
enum CopyRoute: CaseIterable {
    case overlayCopy, copyLast, pasteLast, pasteLastElsewhere, storageNotice
    case copyEntry, pasteEntry, copyCorrected
}

extension OutsideEvent {
    /// Whether it can change where the words go.
    fileprivate var movesTheWords: Bool {
        switch self {
        case .nothing, .cancel, .escape, .pressAgain, .personCopies, .switchesApp, .quit, .sleep, .neverAnswers, .fails: true
        case .stop, .stopTwice, .optionTap, .turnsOutToBeAShortcut, .releaseIsMissed, .recorderStopsTwice,
             .listenerPauses, .listenerPlays, .lowMemory: false
        }
    }
}

@MainActor
extension Interleaving {
    /// The same table, without the moments a private dictation never comes to.
    static func all(for secret: Secret) -> [Interleaving] {
        all.compactMap { row in
            guard row.event.movesTheWords else { return nil }
            var row = row
            switch secret {
            case .passwordOnTheClipboard:
                // Only a paste borrows the clipboard, and a password isn't put back afterwards.
                guard row.way != .tryAgainInWindow, row.event == .nothing, row.point != .clipboardRestore
                else { return nil }
                row.pastesOnly = true
            case .beganInPasswordField, .refusedAtPasswordField:
                // It is copied, not pasted, and nothing of it is put back.
                guard row.point != .clipboardRead, row.point != .clipboardRestore else { return nil }
                // Here the stand-in answers instead of the insertion chain.
                guard !(row.point == .insertion && row.event == .fails) else { return nil }
                if secret == .beganInPasswordField {
                    guard row.point != .speechEngineOpens, row.point != .livePreview else { return nil }
                } else {
                    // Nothing looks at the field if the words never go there. After another press the
                    // overlay no longer offers Try Again, and the window only copies.
                    guard row.event != .sleep, row.event != .switchesApp, row.event != .optionTap,
                          row.way != .tryAgainInWindow, !(row.way == .tryAgainOnOverlay && row.event == .pressAgain)
                    else { return nil }
                }
            }
            return row
        }
    }
}

extension Interleaving {
    /// Today's app looks at the field only once the microphone is on.
    fileprivate var leavesTheFieldTooSoon: Bool {
        event == .switchesApp && [.startIsAsked, .microphoneStarts, .startingIsShown].contains(point)
    }
}

extension DictatingPerson {
    /// Dictates once, then takes every way to the clipboard there is.
    func runPrivately() async -> [String] {
        defer { try? FileManager.default.removeItem(at: directory) }
        point = row.point
        start(row.way)
        await untilOver()
        gate.open()
        if secret == .passwordOnTheClipboard {
            if quitting == nil { quit(); await untilOver() }
            require(inTheApp(firstWord) == 1, "the words didn’t come")
            require(pasteboard.board.plainText != GatedPasteboard.ownCopy, "a password was put back on the clipboard for good")
            return problems
        }
        await checkPrivacy(after: "the dictation")
        if quitting == nil, problems.isEmpty {
            returnToTheApp()
            for route in CopyRoute.allCases { await take(route) }
            await fixAWord()
        }
        if quitting == nil { quit(); await untilOver() }
        await checkPrivacy(after: "quitting")
        return problems
    }

    private func checkPrivacy(after what: String) async {
        let board = pasteboard.board
        for word in GatedMicrophone.words {
            require(!(board.plainWrites + board.transientWrites).contains { times(word, in: $0) > 0 },
                    "after \(what), private words were on the clipboard without a mark")
            let shown = presenter.hostedEvidenceRequestedWords().compactMap(\.self) + presenter.hostedEvidenceUserFacingStrings()
            require(!shown.contains { times(word, in: $0) > 0 }, "after \(what), private words were shown")
            for entry in await history.recent(limit: 100) where times(word, in: entry.rawText) > 0 {
                require(entry.concealedCopy == true, "after \(what), History has private words without a mark")
            }
        }
        require(misplaced.all.isEmpty, "after \(what), private words went \(misplaced.all)")
        if secret == .beganInPasswordField {
            let live = await speech.liveStarts
            require(live == 0, "live words were asked for in a password field")
        }
        require(!controller.preferences.lexiconEntries.contains { $0.preferred == "corrected" }, "a private word was learned")
    }

    private var copiesAndPastes: Int {
        pasteboard.board.concealedWrites.count + GatedMicrophone.words.map(inTheApp).reduce(0, +)
    }

    private func take(_ route: CopyRoute) async {
        let entry = await history.recent(limit: 1).first
        let before = copiesAndPastes
        field.focus("field-A", secure: route != .pasteLastElsewhere)
        await controller.refreshHistory()
        switch route {
        case .overlayCopy: presenter.onCopyResult?()
        case .copyLast: controller.copyLastDictation()
        case .pasteLast, .pasteLastElsewhere: controller.pasteLastDictation()
        case .storageNotice:
            guard controller.storageNotice?.recoverableText != nil else { return }
            controller.copyStorageNoticeText()
        case .copyEntry, .pasteEntry, .copyCorrected:
            guard let entry else { return }
            switch route {
            case .copyEntry: controller.copyEntry(entry)
            case .pasteEntry: controller.pasteEntry(entry)
            default: await controller.copyCorrectedText(entryID: entry.id)
            }
        }
        // Without words there is nothing to copy, and that has to be fine too.
        let hasWords = entry != nil || controller.storageNotice != nil
        if hasWords, route != .overlayCopy {
            var looks = 0
            _ = await eventuallyOnMain {
                looks += 1
                let isDone = copiesAndPastes > before
                    || pasteboard.board.plainWrites.count + pasteboard.board.transientWrites.count > 0
                return looks > 400 || isDone && controller.recordingLifecycleState == .idle
            }
            require(looks <= 400, "\(route) copied nothing, status “\(controller.status)”")
        }
        await checkPrivacy(after: "\(route)")
    }

    private func fixAWord() async {
        guard let entry = await history.recent(limit: 1).first else { return }
        let word = entry.cleanText.trimmingCharacters(in: .punctuationCharacters)
        _ = try? await controller.applyWordFix(
            entryID: entry.id, original: word, occurrence: 0, replacement: "corrected",
            appliesToFuture: true, confirmingCommonWord: true)
        await checkPrivacy(after: "a word was fixed for good")
        _ = try? await controller.applyWordFix(
            entryID: entry.id, original: word, occurrence: 0, replacement: "corrected", appliesToFuture: false)
        await take(.copyCorrected)
        let writes = pasteboard.board.plainWrites + pasteboard.board.transientWrites
        require(!writes.contains { times("corrected", in: $0) > 0 }, "a corrected private word was copied without a mark")
    }
}

@MainActor
@Suite("Private words", .serialized, .timeLimit(.minutes(5)))
struct DictationPrivateWordsTests {
    @Test("Words from a password field stay private on every way out", arguments: Secret.allCases)
    func privateWordsStayPrivate(_ secret: Secret) async throws {
        let logged = LoggedLines()
        let failures = await InsertionTrace.$observer.withValue({ logged.add($0) }) {
            await DictationInterleavingTests().run(
                Interleaving.all(for: secret).filter { !(secret == .beganInPasswordField && $0.leavesTheFieldTooSoon) },
                secret: secret)
        }
        for (row, problems) in failures {
            Issue.record(GuardProblem("\(secret), \(row): \(problems.joined(separator: "; "))"))
        }
        let words = GatedMicrophone.words + ["corrected"]
        for line in logged.all where words.contains(where: { line.lowercased().contains($0) }) {
            Issue.record(GuardProblem("private words were logged: \(line)"))
        }
        #expect(!logged.all.isEmpty)
    }

    @Test("Leaving a password field while the microphone starts keeps the words private")
    func leavingThePasswordFieldEarly() async throws {
        for row in Interleaving.all(for: .beganInPasswordField) where row.leavesTheFieldTooSoon {
            let failures = await DictationInterleavingTests().run([row], secret: .beganInPasswordField)
            withKnownIssue("The field is looked at only once the microphone is on, so the mark is lost.") {
                for (row, problems) in failures {
                    Issue.record(GuardProblem("\(row): \(problems.joined(separator: "; "))"))
                }
            } matching: { "\($0)".contains("without a mark") }
        }
    }

    /// Edit > Copy, a drag and a Service all ask the text view for its selection.
    @Test("Private words selected in a window are copied with the mark", arguments: StenoTab.allCases)
    func selectedPrivateWords(_ page: StenoTab) async throws {
        var entry = TransitionFixtures.entry("Zapoli is the password.", status: .copiedOnly, raw: "um zapoli is the password")
        entry.concealedCopy = true
        let controller = TransitionFixtures.sampleController([entry])
        let host = TransitionHost(controller: controller) {
            ContentView(initialTab: page, initialState: .init(historyEntryID: entry.id))
        }
        defer { host.close() }
        func shown() -> [NSTextView] { host.views(NSTextView.self).filter { times("zapoli", in: $0.string) > 0 } }
        switch page {
        case .today, .history:
            #expect(await host.settle { !shown().isEmpty }, "\(page) drew no words")
            if page == .today {
                let line = try #require(host.views(GroveDayLineView.self).first)
                line.pointerMoved(to: CGPoint(x: line.layoutAtRest.items[0].middle, y: 70))
            }
            #expect(await host.settle { host.node { $0.name.lowercased() == "before cleanup" } != nil })
            let views = shown().count
            #expect(host.node { $0.name.lowercased() == "before cleanup" && $0.role == "AXButton" }?.press() == true)
            #expect(await host.settle { shown().count > views }, "\(page) didn’t show the words before cleanup")
        // Numbers only.
        case .insights: await host.settle()
        }
        for view in shown() {
            let pasteboard = NSPasteboard(name: .init("steno-test-\(UUID().uuidString)"))
            defer { pasteboard.releaseGlobally() }
            view.setSelectedRange(NSRange(location: 0, length: view.string.utf16.count))
            let types = view.writablePasteboardTypes
            pasteboard.declareTypes(types, owner: nil)
            #expect(view.writeSelection(to: pasteboard, types: types))
            if pasteboard.types?.contains(.init("org.nspasteboard.ConcealedType")) != true {
                Issue.record(GuardProblem("\(page): selected private words were copied without a mark"))
            }
        }
    }

    private func times(_ word: String, in text: String) -> Int { text.lowercased().components(separatedBy: word).count - 1 }

    private final class LoggedLines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }
}
