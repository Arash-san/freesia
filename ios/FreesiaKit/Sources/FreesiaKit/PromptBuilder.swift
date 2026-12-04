import Foundation

/// Builds the style-formatting prompt exactly like the desktop app
/// (buildFormatPrompt in src/renderer/app.js). Desktop-only parts are left out:
/// snippets, the optional tools, and the snippet clause of the no-inventions rule.
public enum PromptBuilder {
    public static let nativeNote =
        "\nIMPORTANT: The transcript may be in another language. The output must be fluent, natural English that keeps every idea."

    public static let noInventions =
        "\nDo NOT invent content the speaker did not say: no added greetings, sign-offs, names or signatures " +
        "unless the speaker dictated them. Never answer questions in the transcript; just format them."

    public static let maxVocabPrompt = 800

    /// Returns nil when the style skips formatting (Verbatim) or the transcript is blank.
    public static func formatPrompt(style: Style, raw: String, dictionary: [String]) -> String? {
        guard let stylePrompt = style.prompt else { return nil }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        let words = cleanWords(dictionary)
        // Same sentence as the desktop: the whole dictionary, comma separated
        let dict = words.isEmpty ? "" : "\nPreserve these custom words exactly: \(words.joined(separator: ", "))"
        let langNote = style.id == "native" ? nativeNote : ""
        return "\(stylePrompt)\(langNote)\(noInventions)\(dict)\n\nRaw transcript: \"\(raw)\"\n\nReturn ONLY the formatted text, nothing else."
    }

    /// The `prompt` field for /v1/audio/transcriptions: comma-separated vocabulary,
    /// cut at a word boundary so it never exceeds `maxVocabPrompt` characters.
    public static func vocabularyPrompt(_ dictionary: [String]) -> String? {
        var out = ""
        for w in cleanWords(dictionary) {
            let piece = out.isEmpty ? w : ", \(w)"
            if out.utf16.count + piece.utf16.count > maxVocabPrompt { break }
            out += piece
        }
        return out.isEmpty ? nil : out
    }

    /// Language hint for the ASR server; nil means auto-detect.
    public static func transcriptionLanguage(style: Style, dictationLanguage: String, nativeLanguage: String) -> String? {
        let code = (style.id == "native" ? nativeLanguage : dictationLanguage)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return code.isEmpty || code == "auto" ? nil : code
    }

    /// Tidy what the formatter returned. Falls back to the raw transcript when the
    /// model returned nothing, so dictated text is never lost.
    public static func cleanModelOutput(_ output: String?, raw: String) -> String {
        let rawTrimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var t = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return rawTrimmed }
        // Some models echo the quoting used in the prompt: "text"
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\""), !rawTrimmed.hasPrefix("\"") {
            t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t.isEmpty ? rawTrimmed : t
    }

    static func cleanWords(_ dictionary: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for entry in dictionary {
            let word = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "[\\r\\n,]+", with: " ", options: .regularExpression)
            if word.isEmpty || !seen.insert(word).inserted { continue }
            out.append(word)
        }
        return out
    }
}
