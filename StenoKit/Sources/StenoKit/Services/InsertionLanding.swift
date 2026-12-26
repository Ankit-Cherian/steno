#if os(macOS)
import AppKit
import ApplicationServices

/// Finds where inserted words landed: the text cursor, once the field shows that they arrived.
///
/// It is read-only and reads positions, never text. Nothing waits for it, and it changes neither
/// the insertion nor how the result is reported.
public struct InsertionLanding: Sendable, Equatable {
    /// How long to keep looking before giving up.
    static let patience: Duration = .milliseconds(150)
    private let patience: Duration
    private static let interval: Duration = .milliseconds(12)

    private let id = UUID()
    private let read: @Sendable () -> CaretReading

    init(patience: Duration = patience, read: @escaping @Sendable () -> CaretReading) {
        self.patience = patience
        self.read = read
    }

    init(before snapshot: MacAXTargetSnapshot, inserted text: String, client: any MacAccessibilityClient) {
        let expected = snapshot.selection.location + text.utf16.count
        self.init { client.caret(at: expected, in: snapshot) }
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// The text cursor in screen coordinates (origin at the bottom left), or nil when the field
    /// doesn't show in time that the words arrived.
    @concurrent
    public func caret() async -> CGRect? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: patience)
        while !Task.isCancelled {
            switch read() {
            case .arrived(let caret): return clock.now < deadline + .milliseconds(60) ? caret : nil
            case .unknown: return nil
            case .waiting: break
            }
            guard clock.now < deadline else { return nil }
            try? await Task.sleep(for: Self.interval)
        }
        return nil
    }
}

enum CaretReading: Sendable, Equatable {
    /// The cursor isn't past the words yet.
    case waiting
    case arrived(CGRect)
    /// Another field or app is focused, or the field doesn't say where its cursor is.
    case unknown
}

extension MacAccessibilityClient {
    func caret(at _: Int, in _: MacAXTargetSnapshot) -> CaretReading { .unknown }
}

extension SystemMacAccessibilityClient {
    /// Seconds one question to the other app may take.
    private static let caretDeadline: Float = 0.05

    func caret(at location: Int, in snapshot: MacAXTargetSnapshot) -> CaretReading {
        let pid = snapshot.process.processIdentifier
        guard pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .unknown }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.caretDeadline)
        guard let focused = copy(kAXFocusedUIElementAttribute, of: application),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, Self.caretDeadline)
        guard MacAXElementReference(nativeElement: element).isSameElement(as: snapshot.element),
              let selection = range(copy(kAXSelectedTextRangeAttribute, of: element)) else { return .unknown }
        guard selection.location == location, selection.length == 0 else { return .waiting }
        guard let window = frame(ofWindowHolding: element) else { return .unknown }
        // Many apps give no size for an empty range, so the cursor is the far edge of the last
        // character instead.
        if let rect = bounds(of: CFRange(location: location, length: 0), in: element), let caret = Self.usable(rect, in: window) {
            return .arrived(caret)
        }
        guard location > 0, let last = bounds(of: CFRange(location: location - 1, length: 1), in: element),
              let caret = Self.usable(CGRect(x: last.maxX, y: last.minY, width: 0, height: last.height), in: window) else { return .unknown }
        return .arrived(caret)
    }

    /// Accessibility measures from the top left of the main display, and AppKit from the bottom left.
    private static func usable(_ rect: CGRect, in window: CGRect) -> CGRect? {
        guard isInside(rect, window: window) else { return nil }
        let main = CGDisplayBounds(CGMainDisplayID())
        let flipped = CGRect(x: rect.minX, y: main.height - rect.maxY, width: rect.width, height: rect.height)
        return isPlausible(flipped) ? flipped : nil
    }

    /// A cursor is about as tall as a line of text and next to no width.
    static func isPlausible(_ caret: CGRect) -> Bool {
        caret.minX.isFinite && caret.minY.isFinite && (4...200).contains(caret.height) && caret.width <= 40
            && !(caret.minX == 0 && caret.minY == 0)
    }

    /// Some apps report a cursor that isn't in the window it is typed in.
    static func isInside(_ caret: CGRect, window: CGRect) -> Bool {
        window.contains(CGPoint(x: caret.midX, y: caret.midY))
    }

    private func frame(ofWindowHolding element: AXUIElement) -> CGRect? {
        guard let window = copy(kAXWindowAttribute, of: element), CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let holder = unsafeDowncast(window, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(holder, Self.caretDeadline)
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = copy(kAXPositionAttribute, of: holder), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = copy(kAXSizeAttribute, of: holder), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func copy(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private func range(_ value: AnyObject?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) ? range : nil
    }

    private func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(
                  element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &value
              ) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cgRect, &rect) ? rect : nil
    }
}
#endif
