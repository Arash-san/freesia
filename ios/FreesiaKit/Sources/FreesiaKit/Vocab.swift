import Foundation

/// A taught fix: whenever Freesia writes `from`, it should have written `to`.
public struct Correction: Codable, Equatable, Hashable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) { self.from = from; self.to = to }
}

/// Vocabulary corrector, a port of the desktop's src/renderer/js/vocab.js (and of
/// the Android core/Vocab.kt). It runs after speech recognition and again after
/// formatting, with no model involved:
///  1. taught corrections ("clodopus" -> "Claude Opus"), longest first, on word boundaries;
///  2. spacing/spelling-tolerant matches of dictionary terms
///     ("Py Torch", "py-torch", "P Y T O R C H" -> "PyTorch").
///
/// The whitespace set is spelled out so all three ports match the same characters.
public enum Vocab {
    private static let jsSpace = "\\s\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"
    private static let sep = "[\(jsSpace)\\-_.'’]*"
    private static let notWordBefore = "(?<![\\p{L}\\p{N}])"
    private static let notWordAfter = "(?![\\p{L}\\p{N}])"

    private static let split = rx("[\(jsSpace)\\-_.]+")
    private static let token = rx("[A-Z]+(?![a-z])|[A-Z]?[a-z]+|\\d+|[^\(jsSpace)A-Za-z\\d]+")
    private static let notAlnum = rx("[^A-Za-z\\d]")
    private static let hasLetter = rx("[A-Za-z]")
    private static let hasDigit = rx("\\d")
    private static let allCaps = rx("^[A-Z]{2,}$")
    private static let innerCap = rx(".[A-Z]")
    private static let upperWord = rx("^[A-Z]+$")
    private static let letter = rx("\\p{L}")
    private static let acronyms: Set<String> = Set(
        "AI ML UI UX API CPU GPU GPT LLM ASR STT TTS NAS UPS USB URL HTTP HTTPS HTML CSS JSON SQL SSH SSL TLS DNS TCP UDP IP ID PDF CSV XML YAML NASA USA UK EU OU OK ABC DNA RNA MRI"
            .split(separator: " ").map(String.init))
    private static let spellingRun = rx("(?<![\\p{L}\\p{N}_.])\\p{L}(?:(?:[ \\t]+|[ \\t]*[-‐‑–][ \\t]*)\\p{L})+(?![\\p{L}\\p{N}_])")
    private static let spellingDotted = rx("(?<![\\p{L}\\p{N}_.])\\p{L}\\.(?:[ \\t]*\\p{L}\\.)+(?![\\p{L}\\p{N}_])")
    private static let pronoun = rx("^[ \\t]+(?:am|was|have|had|will|would|can|could|should|need|want|think|know|said|mean|like|love|use|do|did|don't|didn't)\\b", ci: true)
    private static let explicitSpelling = rx("\\b(?:spell(?:ed|ing)?|letters?)\\b[^.!?\\n]*$", ci: true)
    private static let capsRequest = rx("\\b(?:all caps|uppercase|upper case|capital letters|acronym|initialism)\\b[^.!?\\n]*$", ci: true)

    // MARK: regex plumbing (NSRegularExpression works in UTF-16, like JavaScript and Java)

    private static func rx(_ pattern: String, ci: Bool = false) -> NSRegularExpression {
        // Patterns are fixed or built from escaped text, so a failure is a programming error
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: ci ? [.caseInsensitive] : [])
    }

    private static func tryRx(_ pattern: String, ci: Bool) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: ci ? [.caseInsensitive] : [])
    }

    private static func full(_ s: NSString) -> NSRange { NSRange(location: 0, length: s.length) }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, options: [], range: full(s as NSString)) != nil
    }

    private static func findAll(_ re: NSRegularExpression, _ s: String) -> [String] {
        let ns = s as NSString
        return re.matches(in: s, options: [], range: full(ns)).map { ns.substring(with: $0.range) }
    }

    /// Replaces every match with what `transform` returns (literal text, no templates).
    private static func replace(_ re: NSRegularExpression, in text: String, _ transform: (NSRange, NSString) -> String) -> String {
        let ns = text as NSString
        let found = re.matches(in: text, options: [], range: full(ns))
        if found.isEmpty { return text }
        var out = ""
        var cursor = 0
        for m in found {
            out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            out += transform(m.range, ns)
            cursor = m.range.location + m.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    private static func esc(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }

    private static func isBlank(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: spelled-out words

    /// Join unseen spellings after dictionary corrections, and after formatting.
    private static func normalizeRuns(_ text: String, _ pattern: NSRegularExpression) -> String {
        replace(pattern, in: text) { range, ns in
            let value = ns.substring(with: range)
            let after = ns.substring(from: range.location + range.length)
            var letters = findAll(letter, value)
            var suffix = ""
            if letters.count >= 4, letters.last == "I", matches(pronoun, after) {
                letters.removeLast()
                suffix = " I"
            }
            var word = letters.joined()
            let beforeStart = max(0, range.location - 60)
            let before = ns.substring(with: NSRange(location: beforeStart, length: range.location - beforeStart))
            let explicit = matches(explicitSpelling, before)
            let dotted = value.contains(".")
            if (letters.count < 3 || (dotted && letters.count < 4)) && !acronyms.contains(word.uppercased()) && !explicit {
                return value
            }
            let caps = matches(capsRequest, before)
            if acronyms.contains(word.uppercased()) || caps {
                word = word.uppercased()
            } else if matches(upperWord, word) {
                word = String(word.prefix(1)) + word.dropFirst().lowercased()
            }
            if dotted && isBlank(after) { suffix += "." }
            return word + suffix
        }
    }

    public static func normalizeSpelling(_ text: String) -> String {
        normalizeRuns(normalizeRuns(text, spellingDotted), spellingRun)
    }

    // MARK: dictionary terms

    /// "PyTorch" -> [Py, Torch], "Qwen3-ASR" -> [Qwen, 3, ASR].
    public static func tokens(_ term: String) -> [String] {
        let ns = term as NSString
        var words: [String] = []
        var cursor = 0
        for m in split.matches(in: term, options: [], range: full(ns)) {
            words.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            cursor = m.range.location + m.range.length
        }
        words.append(ns.substring(from: cursor))
        return words.flatMap { findAll(token, $0) }
    }

    /// Whole tokens with optional separators between them, or letter-by-letter spelling for longer terms.
    static func termPattern(_ term: String) -> NSRegularExpression? {
        let toks = tokens(term)
        if toks.isEmpty { return nil }
        let byToken = toks.map(esc).joined(separator: sep)
        let letters = replace(notAlnum, in: toks.joined()) { _, _ in "" }
        var alts = [byToken]
        // Letter-by-letter spelling, only for terms long enough to be unambiguous
        if letters.count >= 4, matches(hasLetter, letters) {
            alts.append(letters.map { esc(String($0)) }.joined(separator: "[\(jsSpace)\\-.]?"))
        }
        return tryRx("\(notWordBefore)(?:\(alts.joined(separator: "|")))\(notWordAfter)", ci: true)
    }

    public static func normalizeCorrections(_ list: [Correction]?) -> [Correction] {
        (list ?? [])
            .map { Correction(from: $0.from.trimmingCharacters(in: .whitespacesAndNewlines),
                              to: $0.to.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.from.isEmpty && !$0.to.isEmpty && $0.from.lowercased() != $0.to.lowercased() }
    }

    /// Longest first, keeping the original order for equal lengths.
    private static func longestFirst<T>(_ items: [T], _ text: (T) -> String) -> [T] {
        items.enumerated()
            .sorted { a, b in
                let la = text(a.element).utf16.count, lb = text(b.element).utf16.count
                return la != lb ? la > lb : a.offset < b.offset
            }
            .map(\.element)
    }

    public static func apply(_ text: String?, dictionary: [String] = [], corrections: [Correction] = []) -> String {
        var out = text ?? ""
        if out.isEmpty { return out }
        // Longest first so "Claude Opus 5" wins over "Claude"
        for c in longestFirst(normalizeCorrections(corrections), { $0.from }) {
            let toks = tokens(c.from)
            let body = toks.isEmpty ? esc(c.from) : toks.map(esc).joined(separator: sep)
            guard let re = tryRx("\(notWordBefore)\(body)\(notWordAfter)", ci: true) else { continue }
            out = replace(re, in: out) { _, _ in c.to }
        }
        var seen = Set<String>()
        let terms = longestFirst(
            dictionary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.utf16.count >= 2 && seen.insert($0).inserted },
            { $0 })
        for term in terms {
            guard let re = termPattern(term) else { continue }
            // A plain word like "Lab" must not recapitalize every ordinary "lab";
            // case-only fixes are for terms whose casing is distinctive.
            let distinctive = tokens(term).count > 1 || matches(hasDigit, term) ||
                matches(allCaps, term) || matches(innerCap, term)
            out = replace(re, in: out) { range, ns in
                let v = ns.substring(with: range)
                return (v == term || (!distinctive && v.lowercased() == term.lowercased())) ? v : term
            }
        }
        return normalizeSpelling(out)
    }

    /// "Teach a correction", as on the desktop: replaces any correction with the same
    /// `from` (ignoring case) and adds `to` to the dictionary if it is not there yet,
    /// so it also becomes a hint for the speech model. Returns nil when the pair is
    /// not usable (either side blank, or the same word).
    public static func teach(corrections: [Correction], dictionary: [String], from: String, to: String)
        -> (corrections: [Correction], dictionary: [String])? {
        let f = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = to.trimmingCharacters(in: .whitespacesAndNewlines)
        if f.isEmpty || t.isEmpty || f.lowercased() == t.lowercased() { return nil }
        let list = corrections.filter { $0.from.lowercased() != f.lowercased() } + [Correction(from: f, to: t)]
        let dict = dictionary.contains { $0.lowercased() == t.lowercased() } ? dictionary : dictionary + [t]
        return (list, dict)
    }
}
