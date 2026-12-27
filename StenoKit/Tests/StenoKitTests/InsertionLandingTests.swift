#if os(macOS)
import Foundation
import os
import Testing
@testable import StenoKit

@Suite("Where inserted words landed")
struct InsertionLandingTests {
    private func landing(_ readings: [CaretReading], patience: Duration = InsertionLanding.patience) -> (InsertionLanding, OSAllocatedUnfairLock<Int>) {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        return (InsertionLanding(patience: patience) { reads.withLock { count in
            defer { count += 1 }
            return readings[min(count, readings.count - 1)]
        } }, reads)
    }

    private let caret = CGRect(x: 300, y: 400, width: 0, height: 17)

    @Test("The cursor is found once the field shows it past the words")
    func arrives() async {
        // Tests share the processors, so this one is given all the time it needs.
        let (landing, reads) = landing([.waiting, .waiting, .arrived(caret)], patience: eventualityCeiling)
        #expect(await landing.caret() == caret)
        #expect(reads.withLock { $0 } == 3)
    }

    @Test("A field that never answers is given up on, and another field at once")
    func givesUp() async {
        let clock = ContinuousClock()
        let (never, _) = landing([.waiting])
        let start = clock.now
        #expect(await never.caret() == nil)
        #expect(clock.now - start >= .milliseconds(140))
        let (other, reads) = landing([.unknown])
        #expect(await other.caret() == nil)
        #expect(reads.withLock { $0 } == 1)
    }

    /// A field whose cursor the test moves. It answers as the system client does.
    private final class Field: MacAccessibilityClient, @unchecked Sendable {
        let cursor = OSAllocatedUnfairLock(initialState: 0)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let caret = CGRect(x: 300, y: 400, width: 0, height: 17)
        func isProcessTrusted() -> Bool { true }
        func captureFocusedTarget(expectedBundleIdentifier: String) throws -> MacAXTargetSnapshot { throw EditorTargetUnavailableReason.accessibilityError }
        func string(for range: EditorTextSelection, in element: MacAXElementReference) throws -> String {
            Issue.record("the field's text is never read")
            return ""
        }
        func isSelectedTextSettable(in element: MacAXElementReference) throws -> Bool { true }
        func setSelectedText(_ text: String, in element: MacAXElementReference) -> MacAXSetTextResult { .rejected }
        func caret(at location: Int, in snapshot: MacAXTargetSnapshot) -> CaretReading {
            reads.withLock { $0 += 1 }
            return cursor.withLock { $0 } == location ? .arrived(caret) : .waiting
        }
    }

    private func snapshot(selecting selection: EditorTextSelection) -> MacAXTargetSnapshot {
        MacAXTargetSnapshot(
            process: EditorTargetProcessIdentity(processIdentifier: 7, launchMarker: 1, bundleIdentifier: "com.example.editor"),
            window: MacAXElementReference(testIdentifier: "window"), element: MacAXElementReference(testIdentifier: "field"),
            role: "AXTextArea", subrole: nil, isProtected: false, selection: selection, characterCount: 200)
    }

    @Test("The cursor must be exactly where the words left it, counted in UTF-16, also over replaced text", arguments: [
        (0, "Hello."), (12, "Hello."), (0, "Café 👩🏽‍💻 done."),
    ])
    func distance(selected: Int, text: String) async {
        let field = Field()
        let landing = InsertionLanding(before: snapshot(selecting: .init(location: 40, length: selected)), inserted: text, client: field)
        field.cursor.withLock { $0 = 40 + text.utf16.count }
        // An answer slower than the overlay's patience is refused, so a busy machine may need to ask again.
        #expect(await eventually { await landing.caret() == field.caret })
        // One place short, one past, and what a click or an arrow key leaves.
        for elsewhere in [40 + text.utf16.count - 1, 40 + text.utf16.count + 1, 40, 41, 3, 190] {
            field.cursor.withLock { $0 = elsewhere }
            #expect(await landing.caret() == nil, "cursor at \(elsewhere)")
        }
    }

    @Test("Nothing is read until the overlay asks, which is after the words are in")
    func readsNothingBeforehand() async {
        let field = Field()
        let landing = InsertionLanding(before: snapshot(selecting: .init(location: 0, length: 0)), inserted: "Hello.", client: field)
        #expect(field.reads.withLock { $0 } == 0)
        field.cursor.withLock { $0 = 6 }
        let asked = OSAllocatedUnfairLock(initialState: 0)
        #expect(await eventually {
            asked.withLock { $0 += 1 }
            return await landing.caret() == field.caret
        })
        #expect(field.reads.withLock { $0 } == asked.withLock { $0 })
    }

    @Test("A cursor outside the window it is typed in doesn't count")
    func insideWindow() {
        typealias Client = SystemMacAccessibilityClient
        let window = CGRect(x: 100, y: 100, width: 600, height: 400)
        #expect(Client.isInside(CGRect(x: 300, y: 200, width: 0, height: 17), window: window))
        #expect(!Client.isInside(CGRect(x: 20, y: 200, width: 0, height: 17), window: window))
        #expect(!Client.isInside(CGRect(x: 300, y: 900, width: 0, height: 17), window: window))
    }

    @Test("Only something the size of a text cursor counts")
    func plausible() {
        typealias Client = SystemMacAccessibilityClient
        #expect(Client.isPlausible(caret))
        #expect(!Client.isPlausible(.zero))
        #expect(!Client.isPlausible(CGRect(x: 10, y: 10, width: 600, height: 17)))
        #expect(!Client.isPlausible(CGRect(x: 10, y: 10, width: 0, height: 900)))
    }

    @Test("A result never saves where it landed")
    func neverSaved() throws {
        var result = InsertResult(status: .inserted, method: .direct, insertedText: "Hello.")
        let without = try JSONEncoder().encode(result)
        result.landing = landing([.waiting]).0
        #expect(try JSONEncoder().encode(result).count == without.count)
        #expect(try JSONDecoder().decode(InsertResult.self, from: without).insertedText == "Hello.")
    }
}
#endif
