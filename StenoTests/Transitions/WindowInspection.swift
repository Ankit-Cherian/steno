import AppKit
import StenoKit
import SwiftUI
import Vision
@testable import Steno

/// Looks at a window the way a person does, with no list of what should be in it: every element
/// VoiceOver finds, where it is, and what is drawn there. Returns a sentence for each fault.
@MainActor
struct WindowInspection {
    let host: TransitionHost
    let nodes: [TransitionHost.Node]
    let controls: [TransitionHost.Node]
    private let window: CGRect

    init(_ host: TransitionHost) {
        self.host = host
        window = host.window.frame
        // The parts of a scroll bar are AppKit's own.
        nodes = host.nodes().filter { $0.screenFrame.width > 1 && $0.screenFrame.height > 1 && !($0.object is NSScroller)
            && !NSStringFromClass(type(of: $0.object)).contains("ScrollerPart") }
        controls = nodes.filter { AccessibilityNamesTransitionTests.controlRoles.contains($0.role) }
    }

    private func describe(_ node: TransitionHost.Node) -> String {
        "\(node.role) “\((node.name.isEmpty ? node.text : node.name).prefix(60))”"
    }

    /// What must hold for any page, in any state.
    var faults: [String] { tooWide() + outOfReach() + overlapping() + silent() + dead() + chosenTwice() + emptyMenus() + misplacedWords() }

    // MARK: Reach

    /// The scroll views in the window: the opening, and the content that can be brought into it.
    private var scrollers: [(opening: CGRect, content: CGRect)] {
        host.views(NSScrollView.self).compactMap { scroll in
            guard let owner = scroll.window, let content = scroll.documentView else { return nil }
            let opening = owner.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            guard window.insetBy(dx: -1, dy: -1).contains(opening) else { return nil }
            var all = owner.convertToScreen(content.convert(content.bounds, to: nil)).insetBy(dx: -2, dy: -2)
            // A page that only goes up and down has to fit from side to side.
            if !scroll.hasHorizontalScroller { all = all.intersection(CGRect(x: opening.minX - 2, y: all.minY, width: opening.width + 4, height: all.height)) }
            return (opening, all)
        }
    }

    /// What a person can see of `node` now, before scrolling.
    private func shown(_ node: TransitionHost.Node, in scrollers: [(opening: CGRect, content: CGRect)]) -> CGRect {
        let frame = node.screenFrame
        return scrollers.filter { $0.content.contains(frame) }.reduce(frame) { $0.intersection($1.opening) }
    }

    /// Pages that go past the sides of the window.
    func tooWide() -> [String] {
        host.views(NSScrollView.self).filter { $0.window === host.window && !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: nil) }
            .filter { $0.minX < -1 || $0.maxX > window.width + 1 }
            .map { "a page \($0.width) pt wide, from \($0.minX), in a window of \(window.width)" }
    }

    /// Controls that are neither in the window nor in something that scrolls to them.
    func outOfReach() -> [String] {
        let scrollers = scrollers, room = window.insetBy(dx: -1, dy: -1)
        return controls.filter { node in
            let frame = node.screenFrame
            return !room.contains(frame) && !scrollers.contains { scroller in
                // A long list guesses the height of rows it has not built, so only its sides and its top hold.
                frame.minX >= scroller.content.minX && frame.maxX <= scroller.content.maxX && frame.maxY <= scroller.content.maxY
                    && scroller.content.height > scroller.opening.height
            } && !host.popoverWindows.contains { $0.frame.contains(frame) }
        }.map { "\(describe($0)) is out of reach at \(host.hostingRect(fromScreen: $0.screenFrame)) in \(window.size)" }
    }

    /// Two controls in the same place, when neither holds the other.
    func overlapping() -> [String] {
        let scrollers = scrollers
        let places = controls.filter { $0.role != "AXScrollBar" }.map { node in
            (node: node, rect: shown(node, in: scrollers), scrolls: scrollers.contains { $0.content.contains(node.screenFrame) })
        }.filter { window.intersects($0.rect) && $0.rect.width > 1 && $0.rect.height > 1 }
        var found: [String] = []
        for (index, a) in places.enumerated() {
            // What scrolls passes under a bar that doesn't, and comes out again.
            for b in places.dropFirst(index + 1) where a.scrolls == b.scrolls {
                let shared = a.rect.intersection(b.rect)
                guard shared.width > 3, shared.height > 3 else { continue }
                let smaller = min(a.rect.width * a.rect.height, b.rect.width * b.rect.height)
                // One inside the other is a control with a part, such as a field with its Clear button.
                guard shared.width * shared.height < 0.95 * smaller else { continue }
                found.append("\(describe(a.node)) and \(describe(b.node)) overlap by \(shared.size)")
            }
        }
        return found
    }

    // MARK: What VoiceOver says

    /// Controls with no name, and values nobody can read: an element of no kind keeps its value to itself.
    func silent() -> [String] {
        controls.filter { $0.name.isEmpty && $0.help.isEmpty && !["AXIncrementArrow", "AXDecrementArrow"].contains($0.subrole) }
            .map { "\($0.role) at \(host.hostingRect(fromScreen: $0.screenFrame)) has no name" }
            + nodes.filter { ($0.role.isEmpty || $0.role == "AXUnknown") && !($0.value + $0.valueDescription).isEmpty }
                .map { "“\(($0.value + $0.valueDescription).prefix(60))” has no role, so it can’t be read" }
    }

    /// Settings that can't be changed and don't say why, and pictures that sound like a button but can't be pressed.
    func dead() -> [String] {
        controls.filter { ["AXCheckBox", "AXPopUpButton", "AXRadioButton"].contains($0.role) && !$0.isEnabled && $0.help.isEmpty }
            .map { "\(describe($0)) can’t be changed and doesn’t say why" }
            + nodes.filter { node in
                let word = node.name.split(separator: " ").first.map(String.init) ?? ""
                return node.role == "AXImage" && ["Expand", "Collapse", "Show", "Hide", "Open", "Close", "More", "Copy", "Delete", "Edit"].contains(word)
            }.map { "\(describe($0)) sounds like a button and does nothing" }
    }

    /// Controls of one kind side by side, one of them chosen, or so many that they are a list to choose from.
    var choices: [[TransitionHost.Node]] {
        nodes.compactMap { parent in
            let children = parent.children.map(TransitionHost.Node.init)
            let chosen = children.first(where: \.isSelected)
            guard let role = chosen?.role ?? children.first(where: { $0.role == "AXButton" })?.role else { return nil }
            let group = children.filter { $0.role == role && !$0.name.isEmpty }
            return group.count > (chosen == nil ? 7 : 1) ? group : nil
        }
    }

    /// Neighbours of one kind that all say they are the chosen one.
    func chosenTwice() -> [String] {
        ([TransitionHost.Node(object: host.hosting)] + nodes).compactMap { parent in
            let chosen = parent.children.map(TransitionHost.Node.init).filter { $0.isSelected && !$0.role.isEmpty }
            guard chosen.count > 1 else { return nil }
            return "all chosen at once: \(chosen.map(describe).joined(separator: ", "))"
        }
    }

    /// Menus that show nothing as their choice.
    func emptyMenus() -> [String] {
        nodes.filter { $0.role == "AXPopUpButton" && ($0.value + $0.valueDescription).isEmpty }.map { "the menu “\($0.name)” shows no choice" }
    }

    // MARK: What is drawn

    /// Dictations that start at the wrong side for their language, or are taller than the window
    /// before anyone asked for all of the words.
    func misplacedWords() -> [String] {
        host.transcriptViews().flatMap { view -> [String] in
            guard let text = view.textStorage, text.length > 0, let layout = view.layoutManager, let container = view.textContainer else { return [] }
            var found: [String] = []
            if view.bounds.height > window.height { found.append("“\(text.string.prefix(30))” is \(view.bounds.height) pt tall in a window of \(window.height)") }
            let line = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            let leads = text.string.unicodeScalars.first { $0.properties.isAlphabetic }
            let isRightToLeft = leads.map { (0x0590...0x08FF).contains($0.value) } ?? false
            let before = line.minX, after = container.size.width - line.maxX
            if isRightToLeft ? after > 12 && before < after : before > 12 && after < before {
                found.append("“\(text.string.prefix(30))” starts at the wrong side: \(before) pt before it, \(after) pt after it")
            }
            return found
        }
    }

    /// Words fainter than the design record allows on what is really behind them: 7:1 for text,
    /// 5:1 for a status, which is written in its color, and 4.5:1 on a button. A control that
    /// can't be used now, and the words beside it, may be faint.
    func faint(in picture: DrawnWindow) -> [String] {
        let scrollers = scrollers, off = controls.filter { !$0.isEnabled }.map(\.screenFrame)
        return nodes.compactMap { node in
            let isText = node.role == "AXStaticText"
            guard isText || ["AXButton", "AXPopUpButton", "AXMenuButton"].contains(node.role), isText || node.isEnabled, !node.text.isEmpty else { return nil }
            let frame = node.screenFrame
            if isText, off.contains(where: { $0.minY < frame.maxY && frame.minY < $0.maxY }) { return nil }
            // Half of a line under an edge is not a fair sample of it.
            guard shown(node, in: scrollers) == frame, window.contains(frame),
                  let contrast = picture.contrast(in: host.hostingRect(fromScreen: frame)) else { return nil }
            let floor = !isText ? 4.5 : contrast.isColored ? 5 : 7
            return contrast.ratio < floor ? "\(describe(node)) has \(String(format: "%.1f", contrast.ratio)):1, under \(floor):1" : nil
        }
    }

    /// Controls whose spoken name is not what is written on them, or whose writing is cut off.
    /// A row of a list writes the start of a dictation, so only short names are held to the second.
    func misnamed(in picture: DrawnWindow) throws -> [String] {
        let words = try picture.words(), scrollers = scrollers
        return controls.compactMap { node in
            let frame = node.screenFrame
            guard shown(node, in: scrollers) == frame, window.contains(frame) else { return nil }
            let rect = host.hostingRect(fromScreen: frame).insetBy(dx: -3, dy: -3)
            let written = words.filter { rect.contains($0.rect) }.map(\.text).joined(separator: " ")
            let spoken = [node.name, node.value, node.valueDescription, node.help].joined(separator: " ")
            let drawn = Self.letters(written), said = Self.letters(spoken)
            // The reader knows the Latin alphabet, and makes words up from the others.
            guard !drawn.isEmpty, !spoken.unicodeScalars.contains(where: { $0.value >= 0x0590 && $0.properties.isAlphabetic }) else { return nil }
            // One short word can be misread. Several, or a long one, are another name.
            let other = drawn.filter { word in !said.contains { Self.isNearly(word, $0) } }
            if other.count * 2 > drawn.count, other.count > 1 || (other.first?.count ?? 0) > 5 { return "\(describe(node)) has “\(written)” written on it" }
            // What an empty field shows is a hint, not its name.
            if node.role != "AXTextField", node.name.count < 40, !(node.name + node.value).contains("…"), written.hasSuffix("…") || written.hasSuffix("...") {
                return "\(describe(node)) is cut off: “\(written)”"
            }
            return nil
        }
    }

    private static func letters(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 2 }
    }

    /// The same word, or one letter read wrongly.
    private static func isNearly(_ a: String, _ b: String) -> Bool {
        a == b || (a.count > 3 && a.count == b.count && zip(a, b).filter { $0 != $1 }.count == 1)
    }

    /// How tall the words on screen are, by what they say.
    var textHeights: [String: CGFloat] {
        Dictionary(nodes.filter { $0.role == "AXStaticText" && !$0.text.isEmpty }.map { ($0.text, $0.screenFrame.height) }, uniquingKeysWith: max)
    }
}

/// The window as drawn, read once.
@MainActor
struct DrawnWindow {
    private let bytes: [UInt8]
    fileprivate let width: Int
    private let height: Int
    fileprivate let scale: CGFloat
    private let image: CGImage

    init?(_ host: TransitionHost) {
        guard let bitmap = host.bitmap(), let image = bitmap.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        self.image = image
        width = image.width
        height = image.height
        scale = CGFloat(width) / max(1, host.hosting.bounds.width)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let size = (width, height)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: size.0 * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: size.0, height: size.1))
        }
        self.bytes = bytes
    }

    /// The strongest contrast between the commonest color in `rect` and any other there: the
    /// ground, and the middle of the thickest stroke.
    func contrast(in rect: CGRect) -> (ratio: Double, isColored: Bool)? {
        let xs = max(0, Int(rect.minX * scale))..<min(width, Int(rect.maxX * scale))
        let ys = max(0, Int(rect.minY * scale))..<min(height, Int(rect.maxY * scale))
        guard xs.count > 4, ys.count > 4 else { return nil }
        var counts: [UInt32: Int] = [:]
        bytes.withUnsafeBufferPointer { bytes in
            for y in ys {
                var last: UInt32 = 0, run = 0
                for x in xs {
                    let i = (y * width + x) * 4
                    let color = UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
                    if color == last { run += 1; continue }
                    if run > 0 { counts[last, default: 0] += run }
                    (last, run) = (color, 1)
                }
                counts[last, default: 0] += run
            }
        }
        guard let ground = counts.max(by: { $0.value < $1.value })?.key, counts.count > 1 else { return nil }
        let base = Self.luminance(ground)
        return counts.keys.map { color in
            let other = Self.luminance(color), parts = [color >> 16 & 0xFF, color >> 8 & 0xFF, color & 0xFF]
            return ((max(base, other) + 0.05) / (min(base, other) + 0.05), (parts.max() ?? 0) - (parts.min() ?? 0) > 48)
        }.max { $0.0 < $1.0 }
    }

    private static func luminance(_ color: UInt32) -> Double {
        func linear(_ byte: UInt32) -> Double {
            let value = Double(byte & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color >> 16) + 0.7152 * linear(color >> 8) + 0.0722 * linear(color)
    }

    /// The pixels drawn in another color in `other`, numbered along the rows.
    fileprivate func changes(to other: DrawnWindow) -> Set<Int> {
        guard bytes.count == other.bytes.count else { return [] }
        var changed: Set<Int> = []
        bytes.withUnsafeBytes { a in
            other.bytes.withUnsafeBytes { b in
                let rowBytes = width * 4
                for y in 0..<height where memcmp(a.baseAddress! + y * rowBytes, b.baseAddress! + y * rowBytes, rowBytes) != 0 {
                    for x in 0..<width {
                        let i = y * rowBytes + x * 4
                        let delta = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
                        if delta > 16 { changed.insert(y * width + x) }
                    }
                }
            }
        }
        return changed
    }

    func differs(from other: DrawnWindow, in rect: CGRect) -> Bool {
        let place = rect.insetBy(dx: -3, dy: -3)
        return changes(to: other).contains { place.contains(CGPoint(x: CGFloat($0 % width) / scale, y: CGFloat($0 / width) / scale)) }
    }

    /// The writing in the window, line by line, with where it is in the hosting view.
    func words() throws -> [(text: String, rect: CGRect)] {
        let request = VNRecognizeTextRequest()
        // The accurate reader takes half a minute to load on a Mac that has not used it.
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        return (request.results ?? []).compactMap { line in
            guard let read = line.topCandidates(1).first, read.confidence >= 0.5 else { return nil }
            let box = line.boundingBox
            return (read.string, CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height))
        }
    }
}

/// What a page draws differently once the keyboard is somewhere on it.
@MainActor
struct FocusRing {
    /// The changes that touch each other, each with how much of its left, right, top and bottom edge is drawn.
    private(set) var shapes: [(rect: CGRect, sides: [Double])] = []

    /// `words` is where text is now: letters that appear with the keyboard are not a ring.
    init(before: DrawnWindow, after: DrawnWindow, words: [CGRect]) {
        var changed = before.changes(to: after)
        while let start = changed.first {
            var shape: Set<Int> = [], next = [start]
            changed.remove(start)
            while let at = next.popLast() {
                shape.insert(at)
                for dy in -2...2 {
                    for dx in -2...2 {
                        let near = at + dy * before.width + dx
                        if changed.remove(near) != nil { next.append(near) }
                    }
                }
            }
            let xs = shape.map { $0 % before.width }, ys = shape.map { $0 / before.width }
            guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max(), right - left > 16, bottom - top > 16 else { continue }
            // A ring is drawn along all of an edge but its round corners. Cut off, only its ends are left there.
            func share(_ along: [Int], _ across: [Int], _ holds: (Int) -> Bool) -> Double {
                var held: Set<Int> = []
                for (place, distance) in zip(along, across) where holds(distance) { held.insert(place) }
                let length: Int = (along.max() ?? 0) - (along.min() ?? 0) + 1
                return Double(held.count) / Double(length)
            }
            let place = CGRect(x: left, y: top, width: right - left, height: bottom - top).applying(.init(scaleX: 1 / before.scale, y: 1 / before.scale))
            guard !words.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(place) }) else { continue }
            shapes.append((place,
                           [share(ys, xs) { $0 <= left + 4 }, share(ys, xs) { $0 >= right - 4 }, share(xs, ys) { $0 <= top + 4 }, share(xs, ys) { $0 >= bottom - 4 }]))
        }
    }

    /// Some ring is drawn on all four sides, or on all but one where the page scrolls on.
    var isWhole: Bool {
        shapes.contains { shape in min(shape.sides[0], shape.sides[1], max(shape.sides[2], shape.sides[3])) > 0.6 }
    }
    var summary: String {
        shapes.isEmpty ? "nothing changed" : shapes.map { "\($0.rect.integral), sides \($0.sides.map { String(format: "%.2f", $0) })" }.joined(separator: "; ")
    }
}

/// Everything a check found wrong, thrown together so the failure itself says what it is.
struct Found: Error, CustomStringConvertible {
    let description: String

    static func nothing(in faults: [String], _ place: String) throws {
        if !faults.isEmpty { throw Found(description: "\(place): \(faults.joined(separator: "; "))".replacingOccurrences(of: "\n", with: " ")) }
    }
}
