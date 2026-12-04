import Foundation

public struct LoginResult: Equatable, Sendable {
    public let username: String
    public let token: String
    public let expiresInDays: Int
}

public struct MeInfo: Equatable, Sendable {
    public let username: String
    public let asrModel: String?
    public let formattingModel: String?
}

/// `translated` is true when the server already turned the speech into English
/// (`sourceText` is what was said).
public struct Transcription: Equatable, Sendable {
    public let text: String
    public let duration: Double
    public let model: String?
    public let translated: Bool
    public let sourceText: String?

    public init(text: String, duration: Double = 0, model: String? = nil, translated: Bool = false, sourceText: String? = nil) {
        self.text = text; self.duration = duration; self.model = model; self.translated = translated; self.sourceText = sourceText
    }
}

/// Automatic retries for one upload: the waits between attempts. Only failures that
/// can pass on their own are retried (network, timeout, HTTP 429 and 5xx); a bad
/// request, an expired session or a file that is too large (400, 401, 413) is not.
public struct RetryPolicy: Sendable {
    public let delays: [TimeInterval]

    public init(delays: [TimeInterval] = [2, 6, 15]) { self.delays = delays }

    public static let none = RetryPolicy(delays: [])

    public static func isRetryable(_ e: ApiError) -> Bool {
        switch e.kind {
        case .network, .timeout, .busy: return true
        case .server: return e.httpStatus >= 500
        default: return false
        }
    }

    public func run<T>(
        sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        onRetry: (_ attempt: Int, _ delay: TimeInterval, _ error: ApiError) -> Void = { _, _, _ in },
        _ block: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await block()
            } catch let e as ApiError {
                if !Self.isRetryable(e) || attempt >= delays.count { throw e }
                let wait = delays[attempt]
                attempt += 1
                onRetry(attempt, wait, e)
                try await sleep(wait)
            }
        }
    }
}

/// Client for a Freesia Cloud server (the address the user signs in to; there is
/// no built-in default). Never logs tokens or transcripts.
public final class FreesiaAPI: @unchecked Sendable {
    /// Shown as a hint in the Server field; never used as a real address.
    public static let serverPlaceholder = "https://voice.example.com"

    private let transport: HTTPTransport
    private let server: @Sendable () -> String
    private let token: @Sendable () -> String?
    /// Called when an authenticated call gets HTTP 401: the token was revoked or expired.
    private let onUnauthorized: @Sendable () -> Void

    public init(transport: HTTPTransport, server: @escaping @Sendable () -> String, token: @escaping @Sendable () -> String?,
                onUnauthorized: @escaping @Sendable () -> Void = {}) {
        self.transport = transport; self.server = server; self.token = token; self.onUnauthorized = onUnauthorized
    }

    /// Validates the server address the user typed and reduces it to scheme://host[:port].
    /// https only; plain http is allowed just for localhost and 127.0.0.1. A bare
    /// host name ("voice.example.com") gets https:// in front.
    public static func normalizeServer(_ input: String?) throws -> String {
        let raw = (input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { throw ApiError(.config, "Enter your server address, for example \(serverPlaceholder)") }
        let withScheme = raw.contains("://") ? raw : "https://\(raw)"
        guard let comps = URLComponents(string: withScheme), let scheme = comps.scheme?.lowercased(),
              var host = comps.host?.lowercased(), !host.isEmpty, !host.contains(" ") else {
            throw ApiError(.config, "That server address is not a valid URL.")
        }
        let local = host == "localhost" || host == "127.0.0.1"
        if scheme != "https" && !(local && scheme == "http") {
            throw ApiError(.config, "The server address must start with https://")
        }
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = comps.port.flatMap { $0 == defaultPort ? nil : ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }

    /// How long one upload may take: 15 s to connect plus, for sending and for the
    /// answer, 60 s and 1 s per second of audio each.
    public static func uploadTimeout(durationSec: Double) -> TimeInterval {
        15 + 2 * (60 + max(0, durationSec).rounded(.up))
    }

    public func login(server serverUrl: String, username: String, password: String, device: String) async throws -> LoginResult {
        let base = try Self.normalizeServer(serverUrl)
        var req = URLRequest(url: try url(base + "/api/auth/login"))
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: ["username": username, "password": password, "device": device])
        let json = try await execute(req, body: body, timeout: 20, authenticated: false)
        let tok = json.string("token")
        if tok.isEmpty { throw ApiError(.server, "The server did not return a device token.") }
        let name = json.string("username")
        return LoginResult(username: name.isEmpty ? username : name, token: tok, expiresInDays: json.int("expiresInDays"))
    }

    public func me() async throws -> MeInfo {
        let json = try await execute(try authed("/api/me", method: "GET"), body: nil, timeout: 10)
        let asr = json.string("asrModel"), fmt = json.string("formattingModel")
        return MeInfo(username: json.string("username"), asrModel: asr.isEmpty ? nil : asr, formattingModel: fmt.isEmpty ? nil : fmt)
    }

    /// - Parameter translate: Native Language: ask /v1/audio/translations for English. Servers
    ///   without that endpoint (404/405) get a plain transcription, which the formatter translates.
    public func transcribe(audio: URL, mime: String, language: String?, prompt: String?, durationSec: Double,
                           translate: Bool = false) async throws -> Transcription {
        let ext: String
        if mime.contains("wav") { ext = "wav" }
        else if mime.contains("aac") { ext = "aac" }
        else if mime.contains("ogg") || mime.contains("opus") { ext = "ogg" }
        else if mime.contains("webm") { ext = "webm" }
        else { ext = "m4a" }
        let bytes: Data
        do { bytes = try Data(contentsOf: audio, options: .mappedIfSafe) } catch {
            throw ApiError(.audio, "The recording could not be read.")
        }
        var form = MultipartForm()
        form.file("file", filename: "dictation.\(ext)", mime: mime, data: bytes)
        if let language, !language.isEmpty, language != "auto" { form.field("language", language) }
        if let prompt, !prompt.isEmpty { form.field("prompt", String(prompt.prefix(PromptBuilder.maxVocabPrompt))) }
        let body = form.finished()

        func post(_ path: String, timeout: TimeInterval) async throws -> [String: Any] {
            var req = try authed(path, method: "POST")
            req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            return try await execute(req, body: body, timeout: timeout)
        }
        func optional(_ s: String) -> String? { s.isEmpty ? nil : s }

        if translate {
            do {
                // Speech model + translation model on the server: allow for both
                let json = try await post("/v1/audio/translations", timeout: Self.uploadTimeout(durationSec: durationSec * 2))
                // translated=false: the speaker used English, so the text is a plain transcript to format
                return Transcription(
                    text: json.string("text").trimmingCharacters(in: .whitespacesAndNewlines), duration: json.double("duration"),
                    model: optional(json.string("model")), translated: json.bool("translated", default: true),
                    sourceText: optional(json.string("source_text").trimmingCharacters(in: .whitespacesAndNewlines)))
            } catch let e as ApiError {
                if e.httpStatus != 404 && e.httpStatus != 405 { throw e }
            }
        }
        let json = try await post("/v1/audio/transcriptions", timeout: Self.uploadTimeout(durationSec: durationSec))
        return Transcription(text: json.string("text").trimmingCharacters(in: .whitespacesAndNewlines), duration: json.double("duration"),
                             model: optional(json.string("model")))
    }

    public func chat(prompt: String, temperature: Double = 0.3, timeout: TimeInterval = 30) async throws -> String {
        var req = try authed("/v1/chat/completions", method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let body = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": prompt]],
            "temperature": temperature,
        ] as [String: Any])
        let json = try await execute(req, body: body, timeout: timeout)
        let first = json.array("choices").first as? [String: Any]
        return (first?.object("message")?.string("content") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func logout() async throws {
        _ = try await execute(try authed("/api/auth/logout", method: "POST"), body: Data(), timeout: 6)
    }

    // MARK: plumbing

    private func url(_ string: String) throws -> URL {
        guard let url = URL(string: string) else { throw ApiError(.config, "That server address is not a valid URL.") }
        return url
    }

    private func authed(_ path: String, method: String) throws -> URLRequest {
        guard let tok = token(), !tok.isEmpty else { throw ApiError(.auth, "Sign in to Freesia first.") }
        var req = URLRequest(url: try url(try Self.normalizeServer(server()) + path))
        req.httpMethod = method
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        return req
    }

    private func execute(_ req: URLRequest, body: Data?, timeout: TimeInterval, authenticated: Bool = true) async throws -> [String: Any] {
        let res: HTTPResult
        do {
            res = try await transport.send(req, body: body, timeout: timeout)
        } catch TransportFailure.timeout {
            throw ApiError(.timeout, "The server did not answer in time.")
        } catch TransportFailure.network {
            throw ApiError(.network, "Could not reach the server. Check your connection.")
        }
        let json = res.json
        if res.ok { return json }
        let msg = Self.errorMessage(json) ?? "Server error (\(res.status))"
        switch res.status {
        case 401:
            if authenticated {
                onUnauthorized()
                throw ApiError(.auth, "Your Freesia session ended. Sign in again.", httpStatus: 401)
            }
            throw ApiError(.auth, msg, httpStatus: 401)
        case 429: throw ApiError(.busy, msg, httpStatus: 429)
        case 400, 413, 415: throw ApiError(.audio, msg, httpStatus: res.status)
        default: throw ApiError(.server, msg, httpStatus: res.status)
        }
    }

    static func errorMessage(_ json: [String: Any]) -> String? {
        func usable(_ s: String?) -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return s
        }
        if let m = usable(json.object("error")?.string("message")) { return m }
        if let m = usable(json["error"] as? String) { return m }
        if let m = usable(json["detail"] as? String) { return m }
        return nil
    }
}
