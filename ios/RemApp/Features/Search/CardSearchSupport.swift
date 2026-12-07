import SwiftUI

struct CardSearchEntry: Identifiable {
    let hit: CardSearchHitDto
    let meta: CardSearchResultMeta
    var id: String { hit.card.id }
}

struct CardSearchResultMeta: Equatable {
    let displayDeckName: String
    let frontPreview: String
    let backPreview: String?
    let clozeBadge: String?
    let clozeBadgeEmphasized: Bool
    let rationalePreview: String?
    let visibleTags: [String]
    let matchingTags: Set<String>
    let highlightTerms: [String]
    let highlightedFront: AttributedString
    let highlightedBack: AttributedString?
    let highlightedRationale: AttributedString?

    static let defaultFrontSnippetLimit = 120
    static let defaultBackSnippetLimit = 120
    static let defaultRationaleSnippetLimit = 110

    private static let quoteTrimCharacters = CharacterSet(charactersIn: "\"'\u{2018}\u{2019}\u{201C}\u{201D}")

    static func formatDeckPath(_ name: String) -> String {
        name.replacingOccurrences(of: DeckTreeBuilder.separator, with: " / ")
    }

    static func matchesDeck(name: String, query: String) -> Bool {
        let normalized = normalizeSmartPunctuation(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return true }
        let normalizedName = normalizeSmartPunctuation(name)
        let formatted = formatDeckPath(normalizedName)
        if normalizedName.range(of: normalized, options: .caseInsensitive) != nil
            || formatted.range(of: normalized, options: .caseInsensitive) != nil {
            return true
        }
        if hasCodePunctuation(normalized) {
            return false
        }
        let words = normalized
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: quoteTrimCharacters) }
            .filter { !$0.isEmpty }
        return words.count > 1 && words.allSatisfy { formatted.range(of: $0, options: .caseInsensitive) != nil }
    }

    static func build(hit: CardSearchHitDto, query: String) -> CardSearchResultMeta {
        let card = hit.card
        let terms = searchTerms(from: query)
        let isOcclusion = ImageOcclusionParser.hasOcclusion(card.front)

        let backPlain = MarkdownBlockParser.plainTextPreview(card.back)
        let backRaw = backPlain.isEmpty ? card.back.trimmingCharacters(in: .whitespacesAndNewlines) : backPlain

        let frontRaw: String
        let frontPreview: String
        let highlightedFront: AttributedString
        var usedBackAsFrontFallback = false

        if isOcclusion {
            let ioPreview = ImageOcclusionParser.cardPreviewText(front: card.front, back: card.back) ?? ""
            frontRaw = ioPreview.isEmpty ? card.front.trimmingCharacters(in: .whitespacesAndNewlines) : ioPreview
            usedBackAsFrontFallback = !backRaw.isEmpty && frontRaw == backRaw
            frontPreview = frontRaw.isEmpty
                ? "(empty front)"
                : windowedSnippet(frontRaw, terms: terms, maxLength: defaultFrontSnippetLimit)
            highlightedFront = highlighted(frontPreview, terms: terms)
        } else if let clozeIdx = card.clozeIndex, clozeIdx > 0 {
            let clozeResult = MarkdownBlockParser.clozeAwarePreview(
                card.front,
                activeClozeIndex: clozeIdx,
                maxLength: defaultFrontSnippetLimit,
                searchTerms: terms
            )
            let frontPlain = MarkdownBlockParser.plainTextPreview(card.front)
            frontRaw = frontPlain.isEmpty ? card.front.trimmingCharacters(in: .whitespacesAndNewlines) : frontPlain
            if !clozeResult.activeRanges.isEmpty {
                frontPreview = clozeResult.text
                highlightedFront = clozeResult.attributed
            } else {
                frontPreview = frontRaw.isEmpty
                    ? "(empty front)"
                    : windowedSnippet(frontRaw, terms: terms, maxLength: defaultFrontSnippetLimit)
                highlightedFront = highlighted(frontPreview, terms: terms)
            }
        } else {
            let frontPlain = MarkdownBlockParser.plainTextPreview(card.front)
            frontRaw = frontPlain.isEmpty ? card.front.trimmingCharacters(in: .whitespacesAndNewlines) : frontPlain
            frontPreview = frontRaw.isEmpty
                ? "(empty front)"
                : windowedSnippet(frontRaw, terms: terms, maxLength: defaultFrontSnippetLimit)
            highlightedFront = highlighted(frontPreview, terms: terms)
        }

        let backPreview: String? = (backRaw.isEmpty || usedBackAsFrontFallback)
            ? nil
            : windowedSnippet(backRaw, terms: terms, maxLength: defaultBackSnippetLimit)

        let badge = ImageOcclusionParser.badgeDescriptor(for: card)
        let clozeBadge = badge?.text
        let clozeBadgeEmphasized = badge?.isEmphasized ?? false

        let matchingTagList = card.tags.filter { matchesAny($0, terms: terms) }
        let matchingTags = Set(matchingTagList)
        let orderedTags = matchingTagList + card.tags.filter { !matchingTags.contains($0) }
        let visibleTags = Array(orderedTags.prefix(3))

        let matchedPrimary = matchesAny(frontRaw, terms: terms)
            || matchesAny(card.front, terms: terms)
            || (!backRaw.isEmpty && matchesAny(backRaw, terms: terms))
            || matchesAny(card.back, terms: terms)
            || !matchingTags.isEmpty

        let rationalePlain = card.rationale.map { MarkdownBlockParser.plainTextPreview($0) } ?? ""
        let rationaleRaw = rationalePlain.isEmpty
            ? (card.rationale?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            : rationalePlain
        let rationalePreview: String? = (!matchedPrimary && !rationaleRaw.isEmpty && matchesAny(rationaleRaw, terms: terms))
            ? windowedSnippet(rationaleRaw, terms: terms, maxLength: defaultRationaleSnippetLimit)
            : nil

        return CardSearchResultMeta(
            displayDeckName: formatDeckPath(hit.deckName),
            frontPreview: frontPreview,
            backPreview: backPreview,
            clozeBadge: clozeBadge,
            clozeBadgeEmphasized: clozeBadgeEmphasized,
            rationalePreview: rationalePreview,
            visibleTags: visibleTags,
            matchingTags: matchingTags,
            highlightTerms: terms,
            highlightedFront: highlightedFront,
            highlightedBack: backPreview.map { highlighted($0, terms: terms) },
            highlightedRationale: rationalePreview.map { highlighted($0, terms: terms) }
        )
    }

    static func matchesInDeckFilter(card: CardDto, query: String) -> Bool {
        let normalized = normalizeSmartPunctuation(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return true }
        let haystack = normalizeSmartPunctuation([
            card.front,
            card.back,
            card.tags.joined(separator: " "),
            card.rationale ?? ""
        ].joined(separator: "\n"))

        if haystack.range(of: normalized, options: .caseInsensitive) != nil { return true }
        if hasCodePunctuation(normalized) { return false }

        let words = normalized
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: quoteTrimCharacters) }
            .filter { !$0.isEmpty }
        return words.count > 1 && words.allSatisfy { haystack.range(of: $0, options: .caseInsensitive) != nil }
    }

    static func rationaleOnlyPreview(card: CardDto, query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let rawRationale = card.rationale, !rawRationale.isEmpty else {
            return nil
        }
        let terms = searchTerms(from: trimmed)
        let matchedPrimary = matchesAny(card.front, terms: terms)
            || matchesAny(card.back, terms: terms)
            || card.tags.contains { matchesAny($0, terms: terms) }
        guard !matchedPrimary else { return nil }
        let plain = MarkdownBlockParser.plainTextPreview(rawRationale)
        let resolved = plain.isEmpty ? rawRationale.trimmingCharacters(in: .whitespacesAndNewlines) : plain
        guard matchesAny(resolved, terms: terms) else { return nil }
        return windowedSnippet(resolved, terms: terms, maxLength: defaultRationaleSnippetLimit)
    }

    /// Returns a <= maxLength snippet, centering a window around the earliest query match
    /// when that match falls past the visible prefix.
    static func windowedSnippet(_ plain: String, terms: [String], maxLength: Int = 120) -> String {
        guard maxLength > 2 else { return plain }
        let totalCount = plain.count
        guard totalCount > maxLength else { return plain }

        if !terms.isEmpty {
            let matchVariants = expandedMatchVariants(for: terms)
            var earliestMatch: Range<String.Index>?
            for term in matchVariants where !term.isEmpty {
                if let range = plain.range(of: term, options: .caseInsensitive) {
                    if let current = earliestMatch {
                        if range.lowerBound < current.lowerBound {
                            earliestMatch = range
                        }
                    } else {
                        earliestMatch = range
                    }
                }
            }

            if let match = earliestMatch {
                let matchStart = plain.distance(from: plain.startIndex, to: match.lowerBound)
                let matchLen = plain.distance(from: match.lowerBound, to: match.upperBound)
                if matchStart + matchLen > maxLength - 8 {
                    let lead = max(0, (maxLength - matchLen) / 3)
                    let startOffset = max(0, matchStart - lead)
                    let leadingEllipsis = startOffset > 0 ? 1 : 0
                    let preliminaryBudget = max(1, maxLength - leadingEllipsis)
                    let needsTrailingEllipsis = startOffset + preliminaryBudget < totalCount
                    let trailingEllipsis = needsTrailingEllipsis ? 1 : 0
                    let sliceBudget = max(1, maxLength - leadingEllipsis - trailingEllipsis)
                    let endOffset = min(totalCount, startOffset + sliceBudget)
                    let startIdx = plain.index(plain.startIndex, offsetBy: startOffset)
                    let endIdx = plain.index(plain.startIndex, offsetBy: endOffset)
                    let slice = String(plain[startIdx..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let prefix = leadingEllipsis > 0 ? "…" : ""
                    let suffix = endOffset < totalCount ? "…" : ""
                    return "\(prefix)\(slice)\(suffix)"
                }
            }
        }

        let endIdx = plain.index(plain.startIndex, offsetBy: maxLength - 1)
        let prefix = String(plain[..<endIdx]).trimmingTrailingWhitespace()
        return "\(prefix)…"
    }

    static func deckHighlightTerms(from query: String) -> [String] {
        let trimmed = normalizeSmartPunctuation(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.contains(DeckTreeBuilder.separator) {
            let normalized = formatDeckPath(trimmed)
            let parts = trimmed
                .components(separatedBy: DeckTreeBuilder.separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return uniqueSortedLongestFirst([normalized] + parts)
        }
        return searchTerms(from: trimmed)
    }

    static func searchTerms(from query: String) -> [String] {
        let normalized = normalizeSmartPunctuation(query).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        if hasCodePunctuation(normalized) {
            return [normalized]
        }
        let rawTokens = normalized
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: quoteTrimCharacters) }
            .filter { !$0.isEmpty }
        var expanded: [String] = []
        for token in rawTokens {
            expanded.append(token)
            if token.contains("-") {
                for part in token.split(separator: "-") where !part.isEmpty {
                    expanded.append(String(part))
                }
            }
        }
        return uniqueSortedLongestFirst(expanded.isEmpty ? [normalized] : expanded)
    }

    /// Computes sorted, non-overlapping case-insensitive match ranges valid in `text`.
    static func highlightRanges(in text: String, terms: [String]) -> [Range<String.Index>] {
        guard !text.isEmpty, !terms.isEmpty else { return [] }
        let matchVariants = expandedMatchVariants(for: terms)
        var rawRanges: [Range<String.Index>] = []
        for term in matchVariants where !term.isEmpty {
            var cursor = text.startIndex
            while cursor < text.endIndex,
                  let range = text.range(of: term, options: .caseInsensitive, range: cursor..<text.endIndex) {
                if !range.isEmpty {
                    rawRanges.append(range)
                }
                cursor = range.upperBound > cursor ? range.upperBound : text.index(after: cursor)
            }
        }
        guard !rawRanges.isEmpty else { return [] }
        rawRanges.sort {
            if $0.lowerBound != $1.lowerBound {
                return $0.lowerBound < $1.lowerBound
            }
            return $0.upperBound > $1.upperBound
        }

        var merged: [Range<String.Index>] = []
        for range in rawRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    static func highlighted(
        _ text: String,
        terms: [String],
        accentColor: Color = RemColor.searchHighlightText,
        highlightBackground: Color = RemColor.accentTint
    ) -> AttributedString {
        var attributed = AttributedString(text)
        let ranges = highlightRanges(in: text, terms: terms)
        guard !ranges.isEmpty else { return attributed }
        for range in ranges {
            guard let attrRange = Range(range, in: attributed) else { continue }
            attributed[attrRange].foregroundColor = accentColor
            attributed[attrRange].backgroundColor = highlightBackground
        }
        return attributed
    }

    private static func normalizeSmartPunctuation(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    /// Expands normalized ASCII apostrophes so queries match cards containing typographic `’`.
    private static func expandedMatchVariants(for terms: [String]) -> [String] {
        var variants: [String] = []
        var seen = Set<String>()
        for term in terms where !term.isEmpty {
            let candidates = term.contains("'")
                ? [term, term.replacingOccurrences(of: "'", with: "\u{2019}")]
                : [term]
            for candidate in candidates {
                let key = candidate.lowercased()
                if seen.insert(key).inserted {
                    variants.append(candidate)
                }
            }
        }
        return variants
    }

    private static func uniqueSortedLongestFirst(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let key = item.lowercased()
            if seen.insert(key).inserted {
                result.append(item)
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    private static func hasCodePunctuation(_ query: String) -> Bool {
        let allowed = CharacterSet.alphanumerics
            .union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: "-'\"\u{2018}\u{2019}\u{201C}\u{201D}"))
        return query.unicodeScalars.contains { !allowed.contains($0) }
    }

    private static func matchesAny(_ text: String, terms: [String]) -> Bool {
        guard !text.isEmpty, !terms.isEmpty else { return false }
        let normalized = normalizeSmartPunctuation(text)
        return terms.contains { normalized.range(of: $0, options: .caseInsensitive) != nil }
    }
}

private extension String {
    func trimmingTrailingWhitespace() -> String {
        var end = endIndex
        while end > startIndex {
            let prev = index(before: end)
            if self[prev].isWhitespace || self[prev].isNewline {
                end = prev
            } else {
                break
            }
        }
        return String(self[..<end])
    }
}

struct CardSearchResultRow: View {
    let entry: CardSearchEntry
    let onTap: () -> Void

    var body: some View {
        let hit = entry.hit
        let meta = entry.meta
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    DeckIconView(
                        icon: hit.deckIcon,
                        size: 12,
                        slotWidth: 15,
                        fallbackColor: RemColor.muted
                    )
                    Text(meta.displayDeckName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if meta.rationalePreview != nil {
                        RemPillBadge(text: "Rationale", tone: .neutral)
                    }
                    if hit.card.suspended {
                        RemPillBadge(text: "Suspended", tone: .neutral)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let badge = meta.clozeBadge {
                        Text(badge)
                            .font(.caption2.weight(.bold).monospaced())
                            .foregroundStyle(meta.clozeBadgeEmphasized ? RemColor.accent : RemColor.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(meta.clozeBadgeEmphasized ? RemColor.accentTint : RemColor.bgInset)
                            .clipShape(Capsule())
                    }
                    Text(meta.highlightedFront)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(hit.card.suspended ? RemColor.muted : RemColor.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if let back = meta.highlightedBack {
                    Text(back)
                        .font(.footnote)
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }

                if let rationale = meta.highlightedRationale {
                    Text(rationale)
                        .font(.caption.italic())
                        .foregroundStyle(RemColor.muted)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }

                if !meta.visibleTags.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(meta.visibleTags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption.weight(meta.matchingTags.contains(tag) ? .semibold : .regular))
                                .foregroundStyle(
                                    meta.matchingTags.contains(tag) ? RemColor.accent : RemColor.faint
                                )
                        }
                    }
                    .padding(.top, 1)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
