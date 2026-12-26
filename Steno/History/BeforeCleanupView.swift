import StenoKit
import SwiftUI

/// Before cleanup: the recognized words, with what cleanup removed struck and what it added
/// underlined, so the difference never relies on colour alone.
struct BeforeCleanupView: View {
    let before: String
    let after: String
    /// Whether the words came from a password field: copying a selection marks it concealed.
    var concealsCopy = false
    @Binding var isExpanded: Bool
    @Environment(\.quillTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 11)
                    Text("Before cleanup")
                        .font(.system(size: 13, weight: isExpanded ? .semibold : .regular))
                }
                .foregroundStyle(isExpanded ? theme.ink : theme.ink2)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.groveQuiet(cornerRadius: 6))
            .accessibilityAddTraits(isExpanded ? [.isSelected] : [])
            .accessibilityHint(isExpanded ? "Hides the words before cleanup" : "Shows the words before cleanup")
            if isExpanded {
                BeforeCleanupWords(before: before, after: after, concealsCopy: concealsCopy)
            }
        }
    }

    /// Says what the marks mean, naming only the kinds of change this dictation has.
    nonisolated static func legend(for segments: [CleanupDiff.Segment]) -> String {
        let removed = segments.contains { $0.kind == .removed }
        let added = segments.contains { $0.kind == .added }
        switch (removed, added) {
        case (true, true): return "Cleanup removed the struck-out words and added the underlined ones."
        case (true, false): return "Cleanup removed the struck-out words."
        case (false, true): return "Cleanup added the underlined words."
        case (false, false): return "Cleanup changed nothing in this dictation."
        }
    }

    /// The legend for VoiceOver, which does not read a strike or an underline: it names the words
    /// themselves, the first few of each kind.
    nonisolated static func spokenLegend(for segments: [CleanupDiff.Segment]) -> String {
        func words(_ kind: CleanupDiff.Kind) -> String? {
            let runs = segments.filter { $0.kind == kind }
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { text in text.contains { $0.isLetter || $0.isNumber } }
            guard !runs.isEmpty else { return nil }
            let shown = runs.prefix(spokenRunLimit).map { "“\($0)”" }.joined(separator: ", ")
            return runs.count > spokenRunLimit ? "\(shown) and \(runs.count - spokenRunLimit) more" : shown
        }
        let parts = [words(.removed).map { "Cleanup removed \($0)." }, words(.added).map { "Cleanup added \($0)." }].compactMap { $0 }
        if !parts.isEmpty { return parts.joined(separator: " ") }
        return segments.contains { $0.kind != .same } ? "Cleanup changed only punctuation or spacing." : legend(for: segments)
    }

    nonisolated private static let spokenRunLimit = 12

    nonisolated static func marks(for segments: [CleanupDiff.Segment]) -> TranscriptTextMarks {
        var marks = TranscriptTextMarks(isSecondary: true)
        var location = 0
        for segment in segments {
            let range = NSRange(location: location, length: segment.text.utf16.count)
            location = NSMaxRange(range)
            switch segment.kind {
            case .same: break
            case .removed: marks.removed.append(range)
            case .added: marks.added.append(range)
            }
        }
        return marks
    }
}

/// The recognized words with the marks, and the line that says what the marks mean.
struct BeforeCleanupWords: View {
    let before: String
    let after: String
    var concealsCopy = false
    var legendSize: CGFloat = 12
    @Environment(\.quillTheme) private var theme
    @State private var diff = CleanupDiffMemo()
    @State private var width: CGFloat = 560

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let segments = diff.segments(before: before, after: after)
            GroveFlowText(text: segments.map(\.text).joined(), size: 15, marks: BeforeCleanupView.marks(for: segments),
                          concealsCopy: concealsCopy, width: $width)
            Text(BeforeCleanupView.legend(for: segments))
                .font(.system(size: legendSize))
                .foregroundStyle(theme.ink3)
                .frame(minHeight: 28)
                .accessibilityLabel(BeforeCleanupView.spokenLegend(for: segments))
        }
    }
}
