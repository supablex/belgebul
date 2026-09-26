import Foundation

/// Text matching shared by FTS candidates and highlighting.
public enum TextMatcher {
    struct Query {
        let tokens: [String]
        let separators: [String]
        let leading: String
        let trailing: String
        let phrase: Bool
        let quoted: Bool
        let finalTokenPrefix: Bool
    }
    struct RelevanceTerm: Equatable { let value: String; let prefix: Bool }
    struct TermStats {
        var matchedMask: UInt64 = 0
        var exactMask: UInt64 = 0
        var counts: [Int]
        /// Smallest token span containing every matched term; nil below two distinct terms.
        var windowSpan: Int?
        var windowStart: Int?
        var phraseStarts: [Int] = []
        /// A phrase occurrence also keeps the query's own separators (spaces or punctuation).
        var strictPhrase = false
        var matchedTokens: [Int] = []
    }
    private struct Token { let value: String; let start: String.Index; let end: String.Index }

    static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().replacingOccurrences(of: "ı", with: "i")
    }

    static func parse(_ query: String) -> Query {
        var value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var quoted = false
        if value.count >= 2, let first = value.first, let last = value.last,
           (first == "\"" && last == "\"") || (first == "“" && last == "”") {
            quoted = true; value.removeFirst(); value.removeLast()
        }
        let found = tokenRanges(in: value)
        let tokens = found.map { normalized(String(value[$0.start..<$0.end])) }
        let separators = found.dropFirst().enumerated().map { i, _ in
            String(value[found[i].end..<found[i + 1].start])
        }
        let leading = found.first.map { String(value[..<$0.start]) } ?? value
        let trailing = found.last.map { String(value[$0.end...]) } ?? ""
        // A bare multiword query behaves like a phrase while allowing only
        // its final token to be a prefix. Punctuation after that token makes
        // the token complete (and is checked by the edge matcher below).
        let finalTokenPrefix = !quoted && tokens.count > 1 && trailing.isEmpty
        return Query(tokens: tokens, separators: separators, leading: leading, trailing: trailing,
                     phrase: quoted || tokens.count > 1, quoted: quoted, finalTokenPrefix: finalTokenPrefix)
    }

    /// Unquoted multiword queries are ranked by relevance instead of requiring an adjacent phrase.
    static func isRelevanceQuery(_ query: String) -> Bool {
        let parsed = parse(query)
        return !parsed.quoted && parsed.tokens.count > 1
    }

    /// Distinct query terms. Terms of three or more letters, and the last term, also match word prefixes.
    static func relevanceTerms(_ query: String) -> [RelevanceTerm] {
        let tokens = parse(query).tokens
        var result: [RelevanceTerm] = []
        for (index, token) in tokens.enumerated() {
            let prefix = token.count >= 3 || index == tokens.count - 1
            if let existing = result.firstIndex(where: { $0.value == token }) {
                if prefix { result[existing] = RelevanceTerm(value: token, prefix: true) }
            } else { result.append(RelevanceTerm(value: token, prefix: prefix)) }
        }
        return result
    }

    /// The query words in order, used to reward adjacent phrase occurrences.
    static func relevanceSequence(_ query: String) -> [RelevanceTerm] {
        let tokens = parse(query).tokens
        return tokens.enumerated().map { RelevanceTerm(value: $1, prefix: $1.count >= 3 || $0 == tokens.count - 1) }
    }

    static func ftsTerm(_ term: RelevanceTerm) -> String {
        "\"" + term.value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" + (term.prefix ? "*" : "")
    }

    /// Fast tokenizer for already normalized text; used only for scoring.
    static func scoringTokens(_ text: String) -> [Substring] {
        var result: [Substring] = []
        var start: String.Index?
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index != scalars.endIndex {
            let scalar = scalars[index]
            let isWord: Bool
            if scalar.value < 128 {
                let v = scalar.value
                isWord = (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || (v >= 65 && v <= 90)
            } else {
                isWord = scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar.properties.generalCategory == .nonspacingMark
            }
            if isWord { if start == nil { start = index } }
            else if let begin = start { result.append(text[begin..<index]); start = nil }
            index = scalars.index(after: index)
        }
        if let begin = start { result.append(text[begin..<text.endIndex]) }
        return result
    }

    static func termStats<S: StringProtocol>(tokens: [S], terms: [RelevanceTerm], sequence: [RelevanceTerm],
                                             separatorMatches: ((Int, Int) -> Bool)? = nil) -> TermStats {
        var stats = TermStats(counts: Array(repeating: 0, count: terms.count))
        var occurrences: [(token: Int, term: Int)] = []
        for (index, token) in tokens.enumerated() {
            var matched = false
            for (termIndex, term) in terms.enumerated() {
                if token == term.value { stats.exactMask |= 1 << UInt64(termIndex) }
                else if !(term.prefix && token.hasPrefix(term.value)) { continue }
                stats.matchedMask |= 1 << UInt64(termIndex)
                stats.counts[termIndex] += 1
                occurrences.append((index, termIndex))
                matched = true
            }
            if matched { stats.matchedTokens.append(index) }
        }
        let needed = stats.matchedMask.nonzeroBitCount
        if needed >= 2 {
            var inWindow = Array(repeating: 0, count: terms.count)
            var have = 0, left = 0
            for right in occurrences.indices {
                let term = occurrences[right].term
                if inWindow[term] == 0 { have += 1 }
                inWindow[term] += 1
                while have == needed {
                    let span = occurrences[right].token - occurrences[left].token + 1
                    if span < (stats.windowSpan ?? .max) { stats.windowSpan = span; stats.windowStart = occurrences[left].token }
                    let leftTerm = occurrences[left].term
                    inWindow[leftTerm] -= 1
                    if inWindow[leftTerm] == 0 { have -= 1 }
                    left += 1
                }
            }
        }
        if sequence.count > 1, tokens.count >= sequence.count {
            var start = 0
            while start <= tokens.count - sequence.count {
                var matches = true
                for offset in sequence.indices {
                    let token = tokens[start + offset], expected = sequence[offset]
                    if !(token == expected.value || (expected.prefix && token.hasPrefix(expected.value))) { matches = false; break }
                }
                if matches {
                    stats.phraseStarts.append(start)
                    if !stats.strictPhrase, let separatorMatches {
                        stats.strictPhrase = (0..<(sequence.count - 1)).allSatisfy { separatorMatches(start + $0, $0) }
                    }
                    start += sequence.count
                } else { start += 1 }
            }
        }
        return stats
    }

    /// Scoring statistics for text stored in the index's normalized column.
    static func scoringStats(normalizedText text: String, terms: [RelevanceTerm], sequence: [RelevanceTerm], separators: [String]) -> TermStats {
        let tokens = scoringTokens(text)
        return termStats(tokens: tokens, terms: terms, sequence: sequence) { token, offset in
            separatorMatches(String(text[tokens[token].endIndex..<tokens[token + 1].startIndex]), separators[offset])
        }
    }

    static func relevanceSeparators(_ query: String) -> [String] { parse(query).separators }

    /// The page whose text best matches the words around `anchor` in an indexed section.
    /// Used to find a hit inside a rendered copy of the document, whose page breaks differ from the index.
    public static func bestPage(pageTexts: [String], segmentText: String, anchor: NSRange, hint: Int? = nil) -> Int? {
        guard !pageTexts.isEmpty else { return nil }
        let source = segmentText as NSString
        let lower = max(0, min(anchor.location, source.length) - 300)
        let upper = min(source.length, max(lower, NSMaxRange(anchor) + 300))
        let context = scoringTokens(normalized(source.substring(with: NSRange(location: lower, length: upper - lower)))).map(String.init)
        let contextWords = Set(context.filter { $0.count >= 3 })
        let contextPairs = Set(zip(context, context.dropFirst()).map { $0 + " " + $1 })
        var best: (index: Int, score: Double)?
        for (index, text) in pageTexts.enumerated() {
            let tokens = scoringTokens(normalized(text)).map(String.init)
            let pairs = Set(zip(tokens, tokens.dropFirst()).map { $0 + " " + $1 })
            var score = Double(contextPairs.intersection(pairs).count) + 0.2 * Double(contextWords.intersection(tokens).count)
            if let hint { score -= 0.01 * Double(abs(index - hint)) }
            if score > (best?.score ?? -.infinity) { best = (index, score) }
        }
        return best?.index
    }

    /// Term statistics on the original text, with highlight ranges and a snippet anchor.
    static func relevanceMatch(in text: String, terms: [RelevanceTerm], sequence: [RelevanceTerm]) -> (stats: TermStats, ranges: [NSRange], anchor: Int) {
        let tokens = tokenRanges(in: text)
        let stats = termStats(tokens: tokens.map { normalized($0.value) }, terms: terms, sequence: sequence)
        var ranges: [NSRange] = []
        var covered = Set<Int>()
        for start in stats.phraseStarts {
            let end = start + sequence.count - 1
            ranges.append(NSRange(tokens[start].start..<tokens[end].end, in: text))
            covered.formUnion(start...end)
        }
        for index in stats.matchedTokens where !covered.contains(index) {
            ranges.append(NSRange(tokens[index].start..<tokens[index].end, in: text))
        }
        ranges.sort { $0.location < $1.location }
        let anchorToken = stats.phraseStarts.first ?? stats.windowStart ?? stats.matchedTokens.first
        let anchor = anchorToken.map { NSRange(tokens[$0].start..<tokens[$0].end, in: text).location } ?? 0
        return (stats, ranges, anchor)
    }

    private static func tokenRanges(in text: String) -> [Token] {
        var result: [Token] = []; var start: String.Index?
        for index in text.indices {
            if text[index].isLetter || text[index].isNumber {
                if start == nil { start = index }
            } else if let begin = start {
                result.append(Token(value: String(text[begin..<index]), start: begin, end: index)); start = nil
            }
        }
        if let begin = start { result.append(Token(value: String(text[begin..<text.endIndex]), start: begin, end: text.endIndex)) }
        return result
    }

    static func words(_ query: String) -> [String] { parse(query).tokens }

    static func ftsQuery(_ query: String) -> String {
        let parsed = parse(query)
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        if parsed.tokens.count > 1 {
            let phrase = quoted(parsed.tokens.joined(separator: " "))
            return parsed.finalTokenPrefix ? phrase + "*" : phrase
        }
        return parsed.phrase ? quoted(parsed.tokens.joined(separator: " "))
            : parsed.tokens.map { quoted($0) + "*" }.joined(separator: " AND ")
    }

    public static func ranges(in text: String, query: String) -> [NSRange] {
        let parsed = parse(query); guard !parsed.tokens.isEmpty else { return [] }
        let tokens = tokenRanges(in: text)
        if !parsed.phrase {
            return tokens.compactMap { token in normalized(token.value).hasPrefix(parsed.tokens[0]) ? NSRange(token.start..<token.end, in: text) : nil }
        }
        guard tokens.count >= parsed.tokens.count else { return [] }
        var result: [NSRange] = []
        for start in 0...(tokens.count - parsed.tokens.count) {
            var matches = true
            for offset in 0..<parsed.tokens.count {
                let actual = normalized(tokens[start + offset].value)
                let expected = parsed.tokens[offset]
                let tokenMatches = offset == parsed.tokens.count - 1 && parsed.finalTokenPrefix
                    ? actual.hasPrefix(expected)
                    : actual == expected
                if !tokenMatches { matches = false; break }
                if offset > 0 {
                    let between = String(text[tokens[start + offset - 1].end..<tokens[start + offset].start])
                    let expected = parsed.separators[offset - 1]
                    if !separatorMatches(between, expected) { matches = false; break }
                }
            }
            var matchStart = tokens[start].start
            var matchEnd = tokens[start + parsed.tokens.count - 1].end
            if matches, !parsed.leading.isEmpty {
                let gapStart = start == 0 ? text.startIndex : tokens[start - 1].end
                let gap = String(text[gapStart..<matchStart])
                if let edge = edgeRange(in: gap, expected: parsed.leading, suffix: true),
                   let range = Range(edge, in: gap) {
                    matchStart = text.index(gapStart, offsetBy: gap.distance(from: gap.startIndex, to: range.lowerBound))
                } else { matches = false }
            }
            if matches, !parsed.trailing.isEmpty {
                let end = start + parsed.tokens.count - 1
                let gapEnd = end + 1 == tokens.count ? text.endIndex : tokens[end + 1].start
                let gap = String(text[matchEnd..<gapEnd])
                if let edge = edgeRange(in: gap, expected: parsed.trailing, suffix: false),
                   let range = Range(edge, in: gap) {
                    matchEnd = text.index(matchEnd, offsetBy: gap.distance(from: gap.startIndex, to: range.upperBound))
                } else { matches = false }
            }
            if matches { result.append(NSRange(matchStart..<matchEnd, in: text)) }
        }
        return result
    }

    static func separatorMatches(_ actual: String, _ expected: String) -> Bool {
        let actualScalars = actual.unicodeScalars, expectedScalars = expected.unicodeScalars
        var a = "", e = ""; var aSpace = false, eSpace = false
        for scalar in actualScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { if !aSpace { a.append(" "); aSpace = true } }
            else { a.append(String(scalar)); aSpace = false }
        }
        for scalar in expectedScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { if !eSpace { e.append(" "); eSpace = true } }
            else { e.append(String(scalar)); eSpace = false }
        }
        return normalized(a) == normalized(e)
    }

    /// Match just the adjacent punctuation, preserving the original offsets.
    private static func edgeRange(in actual: String, expected: String, suffix: Bool) -> NSRange? {
        var pattern = ""
        var inWhitespace = false
        for character in expected {
            if character.isWhitespace {
                if !inWhitespace { pattern += "\\s+" }
                inWhitespace = true
            } else {
                pattern += NSRegularExpression.escapedPattern(for: String(character))
                inWhitespace = false
            }
        }
        let anchored = suffix ? pattern + "\\z" : "\\A" + pattern
        guard let regex = try? NSRegularExpression(pattern: anchored) else { return nil }
        return regex.firstMatch(in: actual, range: NSRange(actual.startIndex..., in: actual))?.range
    }
}
