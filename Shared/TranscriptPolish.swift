import Foundation

enum TranscriptPolish {
    struct Rule: Sendable, Codable, Equatable, Identifiable {
        var id: UUID = UUID()
        var trigger: String
        var replacement: String
        var caseSensitive: Bool = false
        var isSnippet: Bool = false
        var enabled: Bool = true
    }

    struct Options: Sendable {
        var rules: [Rule] = []
        var removeFillers: Bool = false
        var capitalizeSentences: Bool = false
    }

    private static let maxStoredRulesBytes = 256 * 1024

    /// Decodes saved dictionary rules. `failed` means data exists but is oversized, unreadable,
    /// or repeats a rule ID. Decoding never changes the stored bytes.
    static func decodeStoredRules(_ data: Data?) -> (rules: [Rule], failed: Bool) {
        guard let data else { return ([], false) }
        guard data.count <= maxStoredRulesBytes,
              let rules = try? JSONDecoder().decode([Rule].self, from: data),
              hasUniqueIDs(rules) else { return ([], true) }
        return (rules, false)
    }

    /// The bytes to save, or `nil` when `rules` must be rejected.
    static func encodeRules(_ rules: [Rule]) -> Data? {
        guard hasUniqueIDs(rules),
              let data = try? JSONEncoder().encode(rules),
              data.count <= maxStoredRulesBytes else { return nil }
        return data
    }

    private static func hasUniqueIDs(_ rules: [Rule]) -> Bool {
        Set(rules.map(\.id)).count == rules.count
    }

    static func apply(_ text: String, options: Options) -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let rules = options.rules.compactMap { rule -> Rule? in
            var rule = rule
            rule.trigger = rule.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            return rule.enabled && !rule.trigger.isEmpty ? rule : nil
        }.sorted { $0.trigger.count > $1.trigger.count }
        guard !rules.isEmpty || options.removeFillers || options.capitalizeSentences else { return source }

        // Backtick runs, email addresses, links, paths, mentions, hashtags, and technical tokens are indivisible.
        // Dotted names may contain hyphens (docker-compose.yml) unless they start with a digit, so 3.5-4.5 stays two numbers.
        // A digit-led hyphenated name still counts when it has a letter before the dot and ends in a lowercase label
        // (7-eleven.com), so 10-20.Then and 7-eleven.Then stay open to rules.
        let tokens = source.matches(of: #/
            (?<ticks>\x60+)(?!\x60)(?:[^\x60]|\x60+(?!\x60))*?(?:\k<ticks>(?!\x60)|\z)
            | \w+(?:(?:[.'’-]|\++)\w+)*@(?!\d+\.\d)(?>(?:\w+(?:-\w+)*\.(?=\w))+)[A-Za-z]{2,}(?![\w/\\-])
            | (?:[A-Za-z][A-Za-z0-9+.-]*://|www\.)[^\s\x60<>"“”]*[^\s\x60<>"“”'’.,!?;:)\]}]
            | (?:[\w.~-]+[/\\]|/|[A-Za-z]:\\)(?:[^\s\x60<>"“”]*[^\s\x60<>"“”'’.,!?;:)\]}])?
            | (?=[\d-]*[^\W\d])\d\w*(?:-\w+)+(?:\.\w+(?:-\w+)*)*\.[a-z]{2,}(?!\w)
            | (?!\d)\w+(?:-\w+)*(?:\.\w+(?:-\w+)*)+
            | \w+(?:\.\w+)+
            | \.\w+
            | (?:@(?=[^\W\d])|\#(?=\d*[^\W\d]))\w+(?:[-'’]\w+)*
            | --?\w[\w-]*(?:=[^\s\x60<>"“”]*[^\s\x60<>"“”'’.,!?;:)\]}])?
            | (?<word>\w+(?:[-'’]\w+)*)
            /#)
        let fillers: Set<String> = ["um", "umm", "uh", "uhh", "er", "erm"]
        let openingDelimiters = "\"'“‘([{¿¡"
        var result = ""
        var cursor = source.startIndex
        var tokenIndex = 0
        var sentenceStart = true
        transcript: while cursor < source.endIndex {
            while tokenIndex < tokens.count && tokens[tokenIndex].range.upperBound <= cursor {
                tokenIndex += 1
            }
            let nextToken = tokenIndex < tokens.count ? tokens[tokenIndex] : nil
            if cursor == source.startIndex || !isWordCharacter(source[source.index(before: cursor)]) {
                for rule in rules {
                    let comparison: String.CompareOptions = rule.caseSensitive ? [.anchored] : [.anchored, .caseInsensitive]
                    guard let range = source.range(of: rule.trigger, options: comparison, range: cursor..<source.endIndex)
                    else { continue }
                    let end = range.upperBound
                    guard end == source.endIndex || !isWordCharacter(source[end]) else { continue }
                    if let followingToken = tokens[tokenIndex...].first(where: { $0.range.upperBound > end }),
                       followingToken.range.lowerBound < end {
                        continue
                    }
                    // Spoken spaces around a line break would indent or trail the line.
                    if rule.replacement.first?.isNewline == true {
                        while result.last == " " { result.removeLast() }
                    }
                    result += rule.replacement
                    if rule.replacement.contains(where: { !$0.isWhitespace }), let last = result.lastIndex(where: { !$0.isWhitespace }) {
                        sentenceStart = ".!?".contains(result[last]) && !endsInAbbreviation(result[...last])
                    }
                    cursor = end
                    // A deleted word must not leave two spaces behind.
                    if rule.replacement.isEmpty ? (result.last?.isWhitespace ?? true) : rule.replacement.last?.isNewline == true {
                        while cursor < source.endIndex, source[cursor] == " " { cursor = source.index(after: cursor) }
                    }
                    continue transcript
                }
            }

            if let token = nextToken, token.range.contains(cursor) {
                cursor = token.range.upperBound
                if let word = token.output.word {
                    // All-caps matches are acronyms such as ER, not fillers.
                    if options.removeFillers && fillers.contains(word.lowercased()) && word != word.uppercased() {
                        cursor = skipFillerSeparator(
                            in: source, from: cursor, result: &result,
                            sentenceStart: sentenceStart, openingDelimiters: openingDelimiters
                        )
                        continue
                    }
                    if options.capitalizeSentences && sentenceStart, !(cursor < source.endIndex && source[cursor] == "@"),
                       let first = word.first, first.isLetter, first.isLowercase,
                       word.allSatisfy({ ($0.isLetter && $0.isLowercase) || $0 == "'" || $0 == "’" }) {
                        result += first.uppercased()
                        result += word.dropFirst()
                        sentenceStart = false
                        continue
                    }
                }
                result += token.output.0
                sentenceStart = false
                continue
            }

            let character = source[cursor]
            cursor = source.index(after: cursor)
            result.append(character)
            if endsSentence(source, at: cursor) {
                sentenceStart = true
            } else if !character.isWhitespace && !openingDelimiters.contains(character) {
                sentenceStart = false
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func contextualVocabulary(from rules: [Rule]) -> [String] {
        var seen = Set<String>()
        return rules.compactMap { rule in
            let value = rule.replacement
            guard rule.enabled, !rule.isSnippet, value.count <= 64,
                  rule.trigger.contains(where: { !$0.isWhitespace }),
                  value.contains(where: { !$0.isWhitespace }),
                  value.rangeOfCharacter(from: .newlines) == nil, seen.insert(value).inserted else { return nil }
            return value
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    private static func endsSentence(_ source: String, at index: String.Index) -> Bool {
        guard index < source.endIndex, source[index].isWhitespace, ".!?".contains(source[source.index(before: index)]) else { return false }
        return !endsInAbbreviation(source[..<index])
    }

    private static func endsInAbbreviation(_ text: Substring) -> Bool {
        ["e.g.", "i.e.", " vs.", "vs."].contains(text.suffix(4).lowercased())
    }

    private static func skipFillerSeparator(
        in source: String, from end: String.Index, result: inout String,
        sentenceStart: Bool, openingDelimiters: String
    ) -> String.Index {
        var next = end
        if next < source.endIndex && source[next] == "," {
            next = source.index(after: next)
        }
        let separatorStart = next
        while next < source.endIndex && source[next].isWhitespace && !source[next].isNewline {
            next = source.index(after: next)
        }
        if next == source.endIndex || source[next].isNewline || ".,!?…;:)]}".contains(source[next]) {
            while let last = result.last, last.isWhitespace && !last.isNewline {
                result.removeLast()
            }
            if result.last == "," {
                result.removeLast()
                while let last = result.last, last.isWhitespace && !last.isNewline {
                    result.removeLast()
                }
            }
            // A filler that was the whole sentence takes its end punctuation with it, including "..." and "…".
            if sentenceStart {
                while next < source.endIndex, ".!?…".contains(source[next]) { next = source.index(after: next) }
            }
            return next
        }
        if let last = result.last, !last.isWhitespace, !openingDelimiters.contains(last) {
            return separatorStart
        }
        return next
    }
}
