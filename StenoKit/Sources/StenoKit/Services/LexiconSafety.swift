import Foundation

enum LexiconSafety {
    private static let guardedCommonLiteralTerms: Set<String> = [
        "actually",
        "basic",
        "basically",
        "call",
        "cloud",
        "code",
        "kind",
        "like",
        "mail",
        "mean",
        "no",
        "note",
        "notes",
        "open",
        "period",
        "sort",
        "storage",
    ]

    static func shouldSkipLiteralReplacement(entry: LexiconEntry, variant: String) -> Bool {
        // Casing-only entries are guarded too: they now apply, and a guarded word must stay as spoken.
        let source = normalized(variant)
        guard source.isEmpty == false else { return false }
        guard source.split(separator: " ").count == 1 else { return false }
        return guardedCommonLiteralTerms.contains(source)
    }

    static func shouldExposeHotTerm(_ entry: LexiconEntry) -> Bool {
        let variants = [entry.term] + entry.aliases
        return variants.contains { shouldSkipLiteralReplacement(entry: entry, variant: $0) } == false
    }

    private static func normalized(_ text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9\s]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// How a saved vocabulary entry behaves when cleanup runs.
public enum LexiconEntryStatus: Sendable, Equatable {
    /// The entry applies. `keptSpokenForms` lists forms Steno always keeps as spoken.
    case active(keptSpokenForms: [String])
    /// Every spoken form is a common word Steno always keeps as spoken, so the entry never applies.
    case keptAsSpoken(spokenForms: [String])
    /// App scope without a bundle ID, which never matches an app.
    case missingApp
    /// Another entry in the same scope claims the same spoken form with a different spelling and
    /// takes precedence.
    case conflict(with: LexiconEntry)
}

/// The result of checking a new vocabulary entry before it is saved.
public struct LexiconEntryReview: Sendable, Equatable {
    public enum Rejection: Sendable, Equatable {
        case blankTerm
        case blankSpelling
        case missingApp
        /// An entry for the same spoken form in the same scope exists, written differently.
        case duplicate(existing: LexiconEntry)
    }

    public var rejection: Rejection?
    /// Spoken forms that are common English words and would be replaced in every dictation.
    public var commonWords: [String]
    /// Spoken forms Steno always keeps as spoken, so they will not be replaced.
    public var keptSpokenForms: [String]

    public var needsConfirmation: Bool {
        rejection == nil && (commonWords.isEmpty == false || keptSpokenForms.isEmpty == false)
    }
}

public enum LexiconEntryValidator {
    public static func review(_ candidate: LexiconEntry, existing: [LexiconEntry]) -> LexiconEntryReview {
        var review = LexiconEntryReview(rejection: nil, commonWords: [], keptSpokenForms: [])

        if candidate.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            review.rejection = .blankTerm
            return review
        }
        if candidate.preferred.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            review.rejection = .blankSpelling
            return review
        }
        if case .app(let bundleID) = candidate.scope,
           bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            review.rejection = .missingApp
            return review
        }
        let spokenForm = LexiconMatcher.normalizedSpokenForm(candidate.term)
        if let duplicate = existing.first(where: {
            normalizedScope($0.scope) == normalizedScope(candidate.scope)
                && LexiconMatcher.normalizedSpokenForm($0.term) == spokenForm
                && $0.term != candidate.term
        }) {
            review.rejection = .duplicate(existing: duplicate)
            return review
        }

        review.keptSpokenForms = keptSpokenForms(of: candidate)
        review.commonWords = ([candidate.term] + candidate.aliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.split(whereSeparator: \.isWhitespace).count == 1 }
            .filter { $0.caseInsensitiveCompare(candidate.preferred) != .orderedSame }
            .filter { CommonEnglishWords.contains($0) }
            .filter { form in review.keptSpokenForms.contains { $0.caseInsensitiveCompare(form) == .orderedSame } == false }
        return review
    }

    /// How each entry behaves, in the order given. One pass over the entries, so a long list
    /// costs little more than reading it.
    public static func statuses(of entries: [LexiconEntry]) -> [LexiconEntryStatus] {
        var scopes: [(scope: Scope, offsets: [Int])] = []
        var scopeIndex: [String: Int] = [:]
        for (offset, entry) in entries.enumerated() {
            let key = switch entry.scope {
            case .global: ""
            case .app(let bundleID): "app:" + bundleID
            }
            if let index = scopeIndex[key] {
                scopes[index].offsets.append(offset)
            } else {
                scopeIndex[key] = scopes.count
                scopes.append((entry.scope, [offset]))
            }
        }

        var statuses = [LexiconEntryStatus](repeating: .missingApp, count: entries.count)
        for (scope, offsets) in scopes {
            if case .app(let bundleID) = scope,
               bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            let winners = winners(in: offsets.map { entries[$0] })
            for (offset, winner) in zip(offsets, winners) {
                let entry = entries[offset]
                let kept = keptSpokenForms(of: entry)
                let variants = LexiconMatcher.spokenVariants(for: entry)
                if variants.isEmpty == false, kept.count == variants.count {
                    statuses[offset] = .keptAsSpoken(spokenForms: kept)
                } else if let winner {
                    statuses[offset] = .conflict(with: winner)
                } else {
                    statuses[offset] = .active(keptSpokenForms: kept)
                }
            }
        }
        return statuses
    }

    /// For each entry of one scope, the first entry ahead of it in precedence that gives one of
    /// its spoken forms a different spelling. Of equal entries, the first one's place counts.
    private static func winners(in entries: [LexiconEntry]) -> [LexiconEntry?] {
        /// The first entry to claim a spoken form, and the first after it to spell it differently.
        /// One of the two is the first with a spelling other than any given one.
        struct Claim {
            var first: Int
            var other: Int?
        }
        let order = LexiconMatcher.precedenceOrder(of: entries)
        var claims: [String: Claim] = [:]
        var winners = [LexiconEntry?](repeating: nil, count: entries.count)
        var placed: [String: [Int]] = [:]

        for (place, offset) in order.enumerated() {
            let entry = entries[offset]
            if let equal = placed[entry.term]?.first(where: { entries[$0] == entry }) {
                winners[offset] = winners[equal]
                continue
            }
            placed[entry.term, default: []].append(offset)
            let forms = LexiconMatcher.spokenVariants(for: entry).map(LexiconMatcher.normalizedSpokenForm)
            var winner: Int?
            for form in forms {
                guard let claim = claims[form] else {
                    claims[form] = Claim(first: place)
                    continue
                }
                let differs = entries[order[claim.first]].preferred != entry.preferred
                if differs, claim.other == nil { claims[form]?.other = place }
                if let rival = differs ? claim.first : claim.other { winner = min(winner ?? rival, rival) }
            }
            winners[offset] = winner.map { entries[order[$0]] }
        }
        return winners
    }

    private static func keptSpokenForms(of entry: LexiconEntry) -> [String] {
        LexiconMatcher.spokenVariants(for: entry).filter {
            LexiconSafety.shouldSkipLiteralReplacement(entry: entry, variant: $0)
        }
    }

    private static func normalizedScope(_ scope: Scope) -> Scope {
        switch scope {
        case .global:
            return .global
        case .app(let bundleID):
            return .app(bundleID: bundleID.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
