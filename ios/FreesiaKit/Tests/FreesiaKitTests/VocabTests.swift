import Foundation
import Testing
@testable import FreesiaKit

// Ported from android/app/src/test/.../VocabTest.kt and PromptBuilderTest.kt, which
// carry the desktop's vocabulary tests assertion for assertion.

private func corr(_ pairs: (String, String)...) -> [Correction] { pairs.map { Correction(from: $0.0, to: $0.1) } }

@Suite struct VocabTests {
    @Test func fixesSplitHyphenatedAndSpelledOutTerms() {
        let dict = ["PyTorch", "Qwen3-ASR", "Claude Opus", "GRPO"]
        #expect(Vocab.apply("The Py Torch model", dictionary: dict) == "The PyTorch model")
        #expect(Vocab.apply("install p y t o r c h", dictionary: dict) == "install PyTorch")
        #expect(Vocab.apply("we deployed qwen 3 asr", dictionary: dict) == "we deployed Qwen3-ASR")
        #expect(Vocab.apply("ask C L A U D E O P U S", dictionary: dict) == "ask Claude Opus")
        #expect(Vocab.apply("the grpo run", dictionary: dict) == "the GRPO run")
    }

    @Test func taughtCorrectionsApplyLongestFirstOnWordBoundariesOnly() {
        let c = corr(("clodopus", "Claude Opus"), ("cloud opus five", "Claude Opus 5"))
        #expect(Vocab.apply("compare Clodopus", corrections: c) == "compare Claude Opus")
        #expect(Vocab.apply("use cloud opus five", corrections: c) == "use Claude Opus 5")
        #expect(Vocab.apply("xclodopusx stays", corrections: c) == "xclodopusx stays")
    }

    @Test func plainDictionaryWordsDoNotRecapitalizeOrdinaryText() {
        #expect(Vocab.apply("the lab is open", dictionary: ["Lab"]) == "the lab is open")
        #expect(Vocab.apply("Persian: سلام دنیا", dictionary: ["Lab"]) == "Persian: سلام دنیا")
    }

    @Test func tokensSplitLikeTheDesktop() {
        #expect(Vocab.tokens("PyTorch") == ["Py", "Torch"])
        #expect(Vocab.tokens("Qwen3-ASR") == ["Qwen", "3", "ASR"])
        #expect(Vocab.tokens("Claude Opus") == ["Claude", "Opus"])
        #expect(Vocab.tokens("GRPO") == ["GRPO"])
        #expect(Vocab.tokens("iPhone") == ["i", "Phone"])
        #expect(Vocab.tokens(" - ") == [])
    }

    @Test func separatorsBetweenTokensAreTolerated() {
        let dict = ["PyTorch"]
        #expect(Vocab.apply("py-torch rocks", dictionary: dict) == "PyTorch rocks")
        #expect(Vocab.apply("py.torch rocks", dictionary: dict) == "PyTorch rocks")
        #expect(Vocab.apply("py_torch rocks", dictionary: dict) == "PyTorch rocks")
        #expect(Vocab.apply("Py\u{00A0}Torch rocks", dictionary: dict) == "PyTorch rocks")
        #expect(Vocab.apply("pytorchy stays", dictionary: dict) == "pytorchy stays")
    }

    @Test func shortTermsAreNotMatchedLetterByLetter() {
        #expect(Vocab.apply("g p u and gpu", dictionary: ["GPU"]) == "GPU and GPU")
    }

    @Test func exactMatchesAndOneLetterTermsAreLeftAlone() {
        #expect(Vocab.apply("PyTorch", dictionary: ["PyTorch"]) == "PyTorch")
        #expect(Vocab.apply("a b c", dictionary: ["a", " "]) == "ABC")
        #expect(Vocab.apply("", dictionary: ["PyTorch"]) == "")
        #expect(Vocab.apply(nil, dictionary: ["PyTorch"]) == "")
    }

    @Test func regexCharactersInTermsAreLiteral() {
        #expect(Vocab.apply("I use c++ daily", dictionary: ["C++"]) == "I use C++ daily")
        #expect(Vocab.apply("see node js docs", dictionary: ["Node.js"]) == "see Node.js docs")
    }

    @Test func unseenSpellingsJoinWithoutChangingInitialsOrProse() {
        let cases: [(String, String)] = [
            ("Ask H A M I D to help.", "Ask Hamid to help."),
            ("M O J T A B A and R-E-Z-A", "Mojtaba and Reza"),
            ("H A M I D I need help", "Hamid I need help"),
            ("Use G P T, A P I and A I.", "Use GPT, API and AI."),
            ("spell B O please", "spell Bo please"),
            ("write all caps H A M I D", "write all caps HAMID"),
            ("ح م ی د", "حمید"),
            ("h a m i d", "hamid"),
            ("I a little later", "I a little later"),
            ("J. R. R. Tolkien", "J. R. R. Tolkien"),
            ("Ask H. A. M. I. D. about G. P. T.", "Ask Hamid about GPT."),
            ("A + B = C", "A + B = C"),
            ("H A\nM I D", "H A\nMid"),
            ("The cloud is cloudy.", "The cloud is cloudy."),
        ]
        for (source, expected) in cases {
            #expect(Vocab.apply(source) == expected, "\(source)")
            #expect(Vocab.apply(expected) == expected, "\(expected) is stable")
        }
    }

    @Test func correctionReplacementIsLiteralText() {
        #expect(Vocab.apply("pay one dollar now", corrections: corr(("one dollar", "$1"))) == "pay $1 now")
    }

    @Test func invalidCorrectionsAreIgnored() {
        let c = corr(("  ", "x"), ("same", "SAME"), ("a", "  "))
        #expect(Vocab.apply("same a", corrections: c) == "same a")
        #expect(Vocab.normalizeCorrections(c).isEmpty)
    }

    @Test func correctionsRunBeforeDictionaryTerms() {
        // The taught fix produces a spaced term that the dictionary then normalizes
        #expect(Vocab.apply("try pie torch", dictionary: ["PyTorch"], corrections: corr(("pie torch", "py torch"))) == "try PyTorch")
    }

    @Test func teachReplacesSameFromAndAddsTheTermOnce() throws {
        let first = try #require(Vocab.teach(corrections: [], dictionary: ["Arash"], from: " clodopus ", to: "Claude Opus"))
        #expect(first.corrections == [Correction(from: "clodopus", to: "Claude Opus")])
        #expect(first.dictionary == ["Arash", "Claude Opus"])
        let second = try #require(Vocab.teach(corrections: first.corrections, dictionary: first.dictionary, from: "Clodopus", to: "claude opus 5"))
        #expect(second.corrections == [Correction(from: "Clodopus", to: "claude opus 5")])
        #expect(second.dictionary == ["Arash", "Claude Opus", "claude opus 5"])
        #expect(Vocab.teach(corrections: second.corrections, dictionary: second.dictionary, from: "arash", to: "ARASH") == nil)
        #expect(Vocab.teach(corrections: [], dictionary: [], from: "", to: "x") == nil)
        #expect(Vocab.teach(corrections: [], dictionary: [], from: "x", to: " ") == nil)
    }
}

@Suite struct PromptBuilderTests {
    @Test func normalStylePromptHasTheDesktopShape() throws {
        let style = Styles.byId("normal")
        let p = try #require(PromptBuilder.formatPrompt(style: style, raw: "hello there", dictionary: ["Arash", "Qwen"]))
        let stylePrompt = try #require(style.prompt)
        #expect(p.hasPrefix(stylePrompt))
        #expect(p.contains("\nDo NOT invent content the speaker did not say: no added greetings, sign-offs, names or signatures " +
            "unless the speaker dictated them. Never answer questions in the transcript; just format them."))
        #expect(p.contains("\nPreserve these custom words exactly: Arash, Qwen"))
        #expect(p.hasSuffix("\n\nRaw transcript: \"hello there\"\n\nReturn ONLY the formatted text, nothing else."))
        #expect(!p.contains("IMPORTANT:"))
    }

    @Test func verbatimSkipsFormatting() {
        #expect(PromptBuilder.formatPrompt(style: Styles.byId("verbatim"), raw: "um so yeah", dictionary: []) == nil)
        #expect(PromptBuilder.formatPrompt(style: Styles.byId("normal"), raw: "  \n", dictionary: []) == nil)
    }

    @Test func nativeStyleAsksForEnglish() throws {
        let p = try #require(PromptBuilder.formatPrompt(style: Styles.byId("native"), raw: "سلام", dictionary: []))
        #expect(p.contains("Translate their speech into natural, fluent English"))
        #expect(p.contains("\nIMPORTANT: The transcript may be in another language. " +
            "The output must be fluent, natural English that keeps every idea.\nDo NOT invent"))
        #expect(!p.contains("Preserve these custom words"))
    }

    @Test func builtInStylesKeepTheDesktopIds() {
        #expect(Styles.builtIn.map(\.id) == ["normal", "native", "casual", "email", "academic", "technical", "creative", "notes", "social", "medical", "bullets", "verbatim"])
        #expect(Styles.byId("email").name == "Professional Email")
        #expect(Styles.byId("verbatim").prompt == nil)
        #expect(Styles.byId("does-not-exist").id == "normal")
    }

    @Test func vocabularyPromptIsCommaSeparatedAndCapped() throws {
        #expect(PromptBuilder.vocabularyPrompt([]) == nil)
        #expect(PromptBuilder.vocabularyPrompt([" Arash ", "Freesia", "Arash", ""]) == "Arash, Freesia")
        let p = try #require(PromptBuilder.vocabularyPrompt((0..<300).map { "word\($0)" }))
        #expect(p.count <= 800)
        #expect(p.components(separatedBy: ", ").allSatisfy { $0.hasPrefix("word") })
    }

    @Test func languageHintFollowsStyle() {
        #expect(PromptBuilder.transcriptionLanguage(style: Styles.byId("normal"), dictationLanguage: "auto", nativeLanguage: "fa") == nil)
        #expect(PromptBuilder.transcriptionLanguage(style: Styles.byId("normal"), dictationLanguage: " EN ", nativeLanguage: "fa") == "en")
        #expect(PromptBuilder.transcriptionLanguage(style: Styles.byId("native"), dictationLanguage: "en", nativeLanguage: "zh") == "zh")
    }

    @Test func modelOutputIsTidiedAndNeverLost() {
        #expect(PromptBuilder.cleanModelOutput("  \"Hello there.\"  ", raw: "hello there") == "Hello there.")
        #expect(PromptBuilder.cleanModelOutput("\"quoted\"", raw: "\"quoted\"") == "\"quoted\"")
        #expect(PromptBuilder.cleanModelOutput("", raw: " hello ") == "hello")
        #expect(PromptBuilder.cleanModelOutput(nil, raw: "hello") == "hello")
    }
}
