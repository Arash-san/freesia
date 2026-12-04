import Foundation
import Testing
@testable import FreesiaKit

/// Answers requests from a script and records what was sent.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    struct Sent { let request: URLRequest; let body: Data? }

    private let lock = NSLock()
    private var handler: (Sent) throws -> HTTPResult
    private var log: [Sent] = []

    init(_ handler: @escaping (Sent) throws -> HTTPResult) { self.handler = handler }

    var sent: [Sent] { lock.withLock { log } }

    func send(_ request: URLRequest, body: Data?, timeout: TimeInterval) async throws -> HTTPResult {
        let item = Sent(request: request, body: body)
        lock.withLock { log.append(item) }
        return try handler(item)
    }
}

func json(_ status: Int, _ object: Any, headers: [String: String] = [:]) -> HTTPResult {
    HTTPResult(status: status, data: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), headers: headers)
}

private func tempFile(_ name: String, _ bytes: Data) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("freesia-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try bytes.write(to: url)
    return url
}

private func cloud(_ transport: HTTPTransport, token: String? = "tok", onUnauthorized: @escaping @Sendable () -> Void = {}) -> FreesiaAPI {
    FreesiaAPI(transport: transport, server: { "https://voice.example.com" }, token: { token }, onUnauthorized: onUnauthorized)
}

@Suite struct FreesiaAPITests {
    @Test func serverAddressesAreNormalized() throws {
        #expect(try FreesiaAPI.normalizeServer(" voice.example.com/ ") == "https://voice.example.com")
        #expect(try FreesiaAPI.normalizeServer("HTTPS://Voice.Example.com:8443/path?x=1") == "https://voice.example.com:8443")
        #expect(try FreesiaAPI.normalizeServer("https://voice.example.com:443") == "https://voice.example.com")
        #expect(try FreesiaAPI.normalizeServer("http://localhost:8000") == "http://localhost:8000")
        #expect(throws: ApiError.self) { try FreesiaAPI.normalizeServer("http://voice.example.com") }
        #expect(throws: ApiError.self) { try FreesiaAPI.normalizeServer("") }
        #expect(throws: ApiError.self) { try FreesiaAPI.normalizeServer("ftp://voice.example.com") }
    }

    @Test func loginPostsCredentialsAndReturnsTheToken() async throws {
        let transport = MockTransport { _ in json(200, ["token": "abc", "username": "jo", "expiresInDays": 90]) }
        let result = try await cloud(transport, token: nil).login(server: "voice.example.com", username: "Jo", password: "pw", device: "iPhone")
        #expect(result == LoginResult(username: "jo", token: "abc", expiresInDays: 90))
        let sent = try #require(transport.sent.first)
        #expect(sent.request.url?.absoluteString == "https://voice.example.com/api/auth/login")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == nil)
        let sentBody = try #require(sent.body)
        let body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: String])
        #expect(body == ["username": "Jo", "password": "pw", "device": "iPhone"])
    }

    @Test func aWrongPasswordReportsTheServersMessageWithoutSigningOut() async {
        let signedOut = Flag()
        let transport = MockTransport { _ in json(401, ["error": ["message": "Wrong username or password."]]) }
        await #expect(throws: ApiError(.auth, "Wrong username or password.", httpStatus: 401)) {
            try await cloud(transport, onUnauthorized: { signedOut.set() }).login(server: "voice.example.com", username: "a", password: "b", device: "d")
        }
        #expect(!signedOut.value)
    }

    @Test func transcriptionUploadsMultipartWithLanguageAndVocabulary() async throws {
        let audio = try tempFile("take.aac", Data([0xFF, 0xF1, 1, 2, 3, 0x0D, 0x0A, 0x2D, 0x2D]))
        let transport = MockTransport { _ in json(200, ["text": " hello world ", "duration": 2.5, "model": "Qwen3-ASR-1.7B"]) }
        let result = try await cloud(transport).transcribe(audio: audio, mime: "audio/aac", language: "en", prompt: "PyTorch, Qwen", durationSec: 2.5)
        #expect(result == Transcription(text: "hello world", duration: 2.5, model: "Qwen3-ASR-1.7B"))

        let sent = try #require(transport.sent.first)
        #expect(sent.request.url?.path == "/v1/audio/transcriptions")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        let type = try #require(sent.request.value(forHTTPHeaderField: "Content-Type"))
        let boundary = try #require(type.components(separatedBy: "boundary=").last)
        let body = try #require(sent.body)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.hasPrefix("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.aac\"\r\nContent-Type: audio/aac\r\n\r\n"))
        #expect(text.contains("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nen\r\n"))
        #expect(text.contains("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"prompt\"\r\n\r\nPyTorch, Qwen\r\n"))
        #expect(text.hasSuffix("\r\n--\(boundary)--\r\n"))
        // The audio bytes arrive untouched, including CR LF and dashes inside them
        #expect(body.range(of: Data([0xFF, 0xF1, 1, 2, 3, 0x0D, 0x0A, 0x2D, 0x2D])) != nil)
    }

    @Test func autoLanguageAndEmptyVocabularyAreLeftOut() async throws {
        let audio = try tempFile("take.wav", Data([1, 2, 3]))
        let transport = MockTransport { _ in json(200, ["text": "ok"]) }
        _ = try await cloud(transport).transcribe(audio: audio, mime: "audio/wav", language: "auto", prompt: nil, durationSec: 1)
        let text = String(decoding: try #require(transport.sent.first?.body), as: UTF8.self)
        #expect(text.contains("filename=\"dictation.wav\""))
        #expect(!text.contains("name=\"language\""))
        #expect(!text.contains("name=\"prompt\""))
    }

    @Test func nativeLanguageFallsBackWhenTheServerHasNoTranslationEndpoint() async throws {
        let audio = try tempFile("take.wav", Data([1, 2, 3]))
        let transport = MockTransport { sent in
            sent.request.url?.path == "/v1/audio/translations" ? json(404, ["detail": "Not Found"]) : json(200, ["text": "سلام"])
        }
        let result = try await cloud(transport).transcribe(audio: audio, mime: "audio/wav", language: "fa", prompt: nil, durationSec: 1, translate: true)
        #expect(result.text == "سلام")
        #expect(!result.translated)
        #expect(transport.sent.map { $0.request.url?.path } == ["/v1/audio/translations", "/v1/audio/transcriptions"])
    }

    @Test func translationReturnsEnglishAndTheSourceText() async throws {
        let audio = try tempFile("take.wav", Data([1, 2, 3]))
        let transport = MockTransport { _ in json(200, ["text": "Hello", "source_text": "سلام", "model": "m"]) }
        let result = try await cloud(transport).transcribe(audio: audio, mime: "audio/wav", language: "fa", prompt: nil, durationSec: 1, translate: true)
        #expect(result == Transcription(text: "Hello", duration: 0, model: "m", translated: true, sourceText: "سلام"))
    }

    @Test func anExpiredSessionSignsOutAndOtherErrorsMapToTheirKind() async throws {
        let audio = try tempFile("take.wav", Data([1]))
        let signedOut = Flag()
        let expired = MockTransport { _ in json(401, ["error": ["message": "expired"]]) }
        await #expect(throws: ApiError(.auth, "Your Freesia session ended. Sign in again.", httpStatus: 401)) {
            try await cloud(expired, onUnauthorized: { signedOut.set() }).chat(prompt: "x")
        }
        #expect(signedOut.value)

        for (status, kind) in [(429, ApiError.Kind.busy), (413, .audio), (400, .audio), (503, .server)] {
            let transport = MockTransport { _ in json(status, ["detail": "nope"]) }
            await #expect(throws: ApiError(kind, "nope", httpStatus: status)) {
                try await cloud(transport).transcribe(audio: audio, mime: "audio/wav", language: nil, prompt: nil, durationSec: 1)
            }
        }
        let offline = MockTransport { _ in throw TransportFailure.network }
        await #expect(throws: ApiError(.network, "Could not reach the server. Check your connection.")) { try await cloud(offline).me() }
        let silent = MockTransport { _ in throw TransportFailure.timeout }
        await #expect(throws: ApiError(.timeout, "The server did not answer in time.")) { try await cloud(silent).me() }
        await #expect(throws: ApiError(.auth, "Sign in to Freesia first.")) { try await cloud(offline, token: nil).me() }
    }

    @Test func chatSendsOneUserMessageAndReadsTheReply() async throws {
        let transport = MockTransport { _ in json(200, ["choices": [["message": ["content": " Hello there. "]]]]) }
        #expect(try await cloud(transport).chat(prompt: "format this") == "Hello there.")
        let sentBody = try #require(transport.sent.first?.body)
        let body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(body["temperature"] as? Double == 0.3)
        #expect((body["messages"] as? [[String: String]]) == [["role": "user", "content": "format this"]])
    }

    @Test func retriesOnlyFailuresThatCanPass() async throws {
        var waits: [TimeInterval] = []
        var calls = 0
        let value = try await RetryPolicy().run(sleep: { waits.append($0) }) { () async throws -> String in
            calls += 1
            if calls < 3 { throw ApiError(.server, "down", httpStatus: 503) }
            return "ok"
        }
        #expect(value == "ok")
        #expect(waits == [2, 6])

        calls = 0
        await #expect(throws: ApiError.self) {
            try await RetryPolicy().run(sleep: { _ in }) { () async throws -> String in
                calls += 1
                throw ApiError(.audio, "too large", httpStatus: 413)
            }
        }
        #expect(calls == 1)

        calls = 0
        await #expect(throws: ApiError.self) {
            try await RetryPolicy().run(sleep: { _ in }) { () async throws -> String in
                calls += 1
                throw ApiError(.network, "offline")
            }
        }
        #expect(calls == 4)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var value: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

@Suite struct GeminiAPITests {
    private func models(_ ids: [String]) -> HTTPResult {
        json(200, ["models": ids.map { ["name": "models/\($0)", "displayName": $0, "supportedGenerationMethods": ["generateContent"]] }])
    }

    @Test func modelsAreFilteredAndStableFlashComesFirst() async throws {
        let transport = MockTransport { _ in
            self.models(["gemini-2.5-pro", "gemini-3.5-flash-lite", "gemini-3.5-flash", "gemini-embedding-001", "gemini-3.6-flash-preview", "gemini-2.5-flash-tts", "text-bison"])
        }
        let api = GeminiAPI(transport: transport, key: { "k" })
        let found = try await api.listModels()
        #expect(found.map(\.id) == ["gemini-3.5-flash", "gemini-3.5-flash-lite", "gemini-3.6-flash-preview", "gemini-2.5-pro"])
        let sent = try #require(transport.sent.first)
        #expect(sent.request.value(forHTTPHeaderField: "x-goog-api-key") == "k")
        #expect(sent.request.url?.query?.contains("k") == false)
    }

    @Test func transcriptionSendsInlineAudioAndSkipsThoughts() async throws {
        let audio = try tempFile("take.aac", Data([9, 8, 7]))
        let transport = MockTransport { sent in
            if sent.request.url?.path == "/v1beta/models" { return self.models(["gemini-3.5-flash"]) }
            return json(200, ["candidates": [["finishReason": "STOP", "content": ["parts": [["text": "thinking", "thought": true], ["text": " Hello "], ["text": "world."]]]]]])
        }
        let api = GeminiAPI(transport: transport, key: { "k" })
        let result = try await api.transcribe(audio: audio, mime: "audio/aac", language: "en", prompt: "PyTorch", durationSec: 3, translate: false)
        #expect(result.text == "Hello world.")
        #expect(result.model == "gemini-3.5-flash")
        let call = try #require(transport.sent.last)
        #expect(call.request.url?.path == "/v1beta/models/gemini-3.5-flash:generateContent")
        let sentBody = try #require(call.body)
        let body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        let parts = try #require(((body["contents"] as? [[String: Any]])?.first?["parts"]) as? [[String: Any]])
        let inline = try #require(parts.first?["inlineData"] as? [String: String])
        #expect(inline == ["mimeType": "audio/aac", "data": Data([9, 8, 7]).base64EncodedString()])
        let instruction = try #require(parts.last?["text"] as? String)
        #expect(instruction.contains("The expected spoken language is en"))
        #expect(instruction.contains("Spelling hints: PyTorch."))
    }

    @Test func aBusyModelFallsBackToTheNextOneAndKeyErrorsStop() async throws {
        let audio = try tempFile("take.aac", Data([1]))
        let transport = MockTransport { sent in
            let path = sent.request.url?.path ?? ""
            if path == "/v1beta/models" { return self.models(["gemini-3.6-flash", "gemini-3.5-flash"]) }
            if path.contains("gemini-3.6-flash") { return json(503, ["error": ["message": "overloaded"]]) }
            return json(200, ["candidates": [["content": ["parts": [["text": "ok"]]]]]])
        }
        let result = try await GeminiAPI(transport: transport, key: { "k" }).transcribe(audio: audio, mime: "audio/aac", language: nil, prompt: nil, durationSec: 1, translate: false)
        #expect(result.model == "gemini-3.5-flash")

        let rejected = MockTransport { _ in json(400, ["error": ["message": "API key not valid."]]) }
        await #expect(throws: ApiError(.auth, "Gemini rejected the API key. Check it in Settings.", httpStatus: 400)) {
            try await GeminiAPI(transport: rejected, key: { "bad" }).listModels()
        }
        await #expect(throws: ApiError(.config, "Add a Gemini API key in Settings first.")) {
            try await GeminiAPI(transport: rejected, key: { " " }).format(prompt: "x")
        }
    }

    @Test func largeRecordingsUseTheFilesApiAndAreDeletedAfterwards() async throws {
        let audio = try tempFile("take.aac", Data(repeating: 7, count: 64))
        let transport = MockTransport { sent in
            let path = sent.request.url?.path ?? ""
            let method = sent.request.httpMethod ?? "GET"
            if path == "/v1beta/models" { return self.models(["gemini-3.5-flash"]) }
            if path == "/upload/v1beta/files" { return json(200, [:], headers: ["x-goog-upload-url": "https://generativelanguage.googleapis.com/upload/session/1"]) }
            if path == "/upload/session/1" { return json(200, ["file": ["name": "files/abc123", "uri": "https://generativelanguage.googleapis.com/v1beta/files/abc123", "state": "ACTIVE"]]) }
            if method == "DELETE" { return json(200, [:]) }
            return json(200, ["candidates": [["content": ["parts": [["text": "long talk"]]]]]])
        }
        let api = GeminiAPI(transport: transport, key: { "k" }, inlineLimit: 16)
        let result = try await api.transcribe(audio: audio, mime: "audio/aac", language: nil, prompt: nil, durationSec: 900, translate: false)
        #expect(result.text == "long talk")
        let calls = transport.sent.map { "\($0.request.httpMethod ?? "GET") \($0.request.url?.path ?? "")" }
        #expect(calls == ["POST /upload/v1beta/files", "POST /upload/session/1", "GET /v1beta/models",
                          "POST /v1beta/models/gemini-3.5-flash:generateContent", "DELETE /v1beta/files/abc123"])
        #expect(transport.sent[1].body?.count == 64)
    }

    @Test func anUploadAddressOnAnotherHostIsRefused() async throws {
        let audio = try tempFile("take.aac", Data(repeating: 7, count: 64))
        let transport = MockTransport { _ in json(200, [:], headers: ["x-goog-upload-url": "https://evil.example.com/upload"]) }
        let api = GeminiAPI(transport: transport, key: { "k" }, inlineLimit: 16)
        await #expect(throws: ApiError(.server, "Gemini returned an unexpected upload address.")) {
            try await api.transcribe(audio: audio, mime: "audio/aac", language: nil, prompt: nil, durationSec: 900, translate: false)
        }
    }
}

/// A scripted engine for the pipeline tests.
struct FakeEngine: SpeechEngine {
    var heard: @Sendable () throws -> Transcription
    var formatter: @Sendable (String) throws -> String = { _ in "" }

    func transcribe(audio: URL, mime: String, language: String?, prompt: String?, durationSec: Double, translate: Bool) async throws -> Transcription { try heard() }
    func format(prompt: String) async throws -> String { try formatter(prompt) }
}

@Suite struct PipelineTests {
    private let audio = URL(fileURLWithPath: "/dev/null")

    private func run(_ engine: FakeEngine, _ options: PipelineOptions, stages: Stages? = nil) async throws -> PipelineResult {
        try await TranscriptPipeline(engine: engine, sleep: { _ in }).run(
            audio: audio, mime: "audio/aac", durationSec: 1, options: options, onStage: { stages?.add($0) })
    }

    @Test func formatsInTheChosenStyleAndCorrectsVocabularyTwice() async throws {
        let engine = FakeEngine(heard: { Transcription(text: " i use py torch ") }, formatter: { prompt in
            #expect(prompt.contains("Raw transcript: \"i use PyTorch\""))
            return "\"I use Py Torch.\""
        })
        let stages = Stages()
        let result = try await run(engine, PipelineOptions(styleId: "email", dictionary: ["PyTorch"]), stages: stages)
        #expect(result == PipelineResult(raw: "i use PyTorch", text: "I use PyTorch.", formatted: true))
        #expect(stages.all == [.transcribing, .formatting])
    }

    @Test func aFailedFormatterStillDeliversTheTranscript() async throws {
        let engine = FakeEngine(heard: { Transcription(text: "hello there") }, formatter: { _ in throw ApiError(.auth, "expired", httpStatus: 401) })
        #expect(try await run(engine, PipelineOptions(styleId: "normal")) == PipelineResult(raw: "hello there", text: "hello there", formatted: false))
    }

    @Test func verbatimAndSilenceSkipTheFormatter() async throws {
        let never: @Sendable (String) throws -> String = { _ in Issue.record("formatter must not run"); return "" }
        let spoken = FakeEngine(heard: { Transcription(text: "um so yeah") }, formatter: never)
        #expect(try await run(spoken, PipelineOptions(styleId: "verbatim")) == PipelineResult(raw: "um so yeah", text: "um so yeah", formatted: false))
        let silent = FakeEngine(heard: { Transcription(text: "  ") }, formatter: never)
        #expect(try await run(silent, PipelineOptions(styleId: "normal")) == PipelineResult(raw: "", text: "", formatted: false))
    }

    @Test func serverSideTranslationIsNotFormattedAgain() async throws {
        let engine = FakeEngine(heard: { Transcription(text: "Hello", translated: true, sourceText: "سلام") },
                                formatter: { _ in Issue.record("formatter must not run"); return "" })
        #expect(try await run(engine, PipelineOptions(styleId: "native")) == PipelineResult(raw: "سلام", text: "Hello", formatted: true))
    }

    @Test func recognitionIsRetriedAndReportsEachWait() async throws {
        let attempts = Counter()
        let engine = FakeEngine(heard: {
            if attempts.next() < 3 { throw ApiError(.busy, "busy", httpStatus: 429) }
            return Transcription(text: "done")
        })
        let stages = Stages()
        let result = try await run(engine, PipelineOptions(styleId: "verbatim"), stages: stages)
        #expect(result.text == "done")
        #expect(stages.all == [.transcribing, .retrying(attempt: 1, delay: 2), .retrying(attempt: 2, delay: 6)])
    }
}

final class Stages: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PipelineStage] = []
    var all: [PipelineStage] { lock.withLock { items } }
    func add(_ stage: PipelineStage) { lock.withLock { items.append(stage) } }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
