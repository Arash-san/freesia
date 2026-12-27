import Foundation
import Testing
@testable import FreesiaKit

/// The real network path against a real Freesia Voice server. Skipped unless
/// these are set, so the normal test run needs no account:
///
///     FREESIA_LIVE_SERVER=https://voice.example.com FREESIA_LIVE_USERNAME=… \
///     FREESIA_LIVE_PASSWORD=… FREESIA_LIVE_WAV=/path/to/speech.wav swift test --filter Live
///
/// The WAV is compressed and uploaded exactly as the app does it.
@Suite struct LiveTests {
    private static let env = ProcessInfo.processInfo.environment
    private static var configured: Bool { env["FREESIA_LIVE_SERVER"] != nil && env["FREESIA_LIVE_USERNAME"] != nil && env["FREESIA_LIVE_PASSWORD"] != nil }

    @Test(.enabled(if: LiveTests.configured))
    func signInTranscribeFormatAndSignOut() async throws {
        let env = Self.env
        let server = try FreesiaAPI.normalizeServer(env["FREESIA_LIVE_SERVER"])
        let secrets = MemorySecretStore()
        let api = FreesiaAPI(transport: URLSessionTransport(), server: { server }, token: { secrets.get(SecretName.cloudToken) })

        let login = try await api.login(server: server, username: env["FREESIA_LIVE_USERNAME"] ?? "", password: env["FREESIA_LIVE_PASSWORD"] ?? "", device: "Freesia iOS live test")
        #expect(!login.token.isEmpty)
        secrets.set(SecretName.cloudToken, login.token)
        let me = try await api.me()
        #expect(me.username == login.username)
        print("live: signed in as \(me.username), speech model \(me.asrModel ?? "?")")

        if let path = env["FREESIA_LIVE_WAV"] {
            let wav = URL(fileURLWithPath: path)
            let aac = FileManager.default.temporaryDirectory.appendingPathComponent("freesia-live-\(UUID().uuidString).aac")
            defer { try? FileManager.default.removeItem(at: aac) }
            try AacEncoder.encode(wav: wav, to: aac)
            #expect(AacEncoder.isADTS(aac))
            let duration = try Wav.info(wav).durationSec
            let result = try await TranscriptPipeline(engine: CloudSpeechEngine(api: api)).run(
                audio: aac, mime: "audio/aac", durationSec: duration,
                options: PipelineOptions(styleId: env["FREESIA_LIVE_STYLE"] ?? "email", dictionary: ["Freesia"]),
                onStage: { print("live: \($0)") })
            print("live: heard     \(result.raw)")
            print("live: delivered \(result.text) (formatted: \(result.formatted))")
            #expect(!result.text.isEmpty)
        }

        try await api.logout()
        secrets.set(SecretName.cloudToken, nil)
    }
}
