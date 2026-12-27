import Foundation

/// The selected provider handles both recognition and style formatting.
public protocol SpeechEngine: Sendable {
    func transcribe(audio: URL, mime: String, language: String?, prompt: String?, durationSec: Double, translate: Bool) async throws -> Transcription
    func format(prompt: String) async throws -> String
}

public struct CloudSpeechEngine: SpeechEngine {
    private let api: FreesiaAPI

    public init(api: FreesiaAPI) { self.api = api }

    public func transcribe(audio: URL, mime: String, language: String?, prompt: String?, durationSec: Double, translate: Bool) async throws -> Transcription {
        try await api.transcribe(audio: audio, mime: mime, language: language, prompt: prompt, durationSec: durationSec, translate: translate)
    }

    public func format(prompt: String) async throws -> String { try await api.chat(prompt: prompt) }
}

/// What one dictation needs from the settings.
public struct PipelineOptions: Equatable, Sendable {
    public var styleId: String
    public var language: String
    public var nativeLanguage: String
    public var dictionary: [String]
    public var corrections: [Correction]

    public init(styleId: String, language: String = "auto", nativeLanguage: String = "fa", dictionary: [String] = [], corrections: [Correction] = []) {
        self.styleId = styleId; self.language = language; self.nativeLanguage = nativeLanguage
        self.dictionary = dictionary; self.corrections = corrections
    }
}

/// `raw` is empty when the server heard no speech.
public struct PipelineResult: Equatable, Sendable {
    public let raw: String
    public let text: String
    public let formatted: Bool
}

public enum PipelineStage: Equatable, Sendable {
    case transcribing
    case retrying(attempt: Int, delay: TimeInterval)
    case formatting
}

/// Audio file → text, shared by live dictation and "Retry" on a saved recording.
///
///  1. Speech recognition with the dictionary as the `prompt` hint, retried with
///     backoff when the failure may pass on its own (`RetryPolicy`). An ApiError
///     after that means the recording must be kept for a later retry.
///  2. The vocabulary corrector on the raw transcript.
///     Native Language asks /v1/audio/translations instead: the server's speech and
///     translation models return English, and step 3 is skipped.
///  3. Style formatting. Any failure, including an expired session, falls back to
///     the corrected raw transcript: text is never lost.
///  4. The vocabulary corrector again, because the formatter may reintroduce a
///     spelling the speech model produced.
public struct TranscriptPipeline: Sendable {
    private let engine: SpeechEngine
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(engine: SpeechEngine,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.engine = engine; self.sleep = sleep
    }

    public func run(audio: URL, mime: String, durationSec: Double, options: PipelineOptions,
                    retry: RetryPolicy = RetryPolicy(),
                    onStage: @escaping @Sendable (PipelineStage) -> Void = { _ in }) async throws -> PipelineResult {
        let style = Styles.byId(options.styleId)
        onStage(.transcribing)
        let transcription = try await retry.run(sleep: sleep, onRetry: { attempt, delay, _ in onStage(.retrying(attempt: attempt, delay: delay)) }) {
            try await engine.transcribe(
                audio: audio, mime: mime,
                language: PromptBuilder.transcriptionLanguage(style: style, dictationLanguage: options.language, nativeLanguage: options.nativeLanguage),
                prompt: PromptBuilder.vocabularyPrompt(options.dictionary),
                durationSec: durationSec,
                translate: style.id == "native")
        }
        let raw = Vocab.apply(transcription.text.trimmingCharacters(in: .whitespacesAndNewlines),
                              dictionary: options.dictionary, corrections: options.corrections)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return PipelineResult(raw: "", text: "", formatted: false) }
        // Already English from the translation model; the chat formatter would only paraphrase it
        if transcription.translated { return PipelineResult(raw: transcription.sourceText ?? raw, text: raw, formatted: true) }
        var formatted: String?
        if let prompt = PromptBuilder.formatPrompt(style: style, raw: raw, dictionary: options.dictionary) {
            onStage(.formatting)
            do {
                formatted = PromptBuilder.cleanModelOutput(try await engine.format(prompt: prompt), raw: raw)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                formatted = nil
            }
        }
        let corrected = Vocab.apply(formatted ?? raw, dictionary: options.dictionary, corrections: options.corrections)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return PipelineResult(raw: raw, text: corrected.isEmpty ? raw : corrected, formatted: formatted != nil)
    }
}
