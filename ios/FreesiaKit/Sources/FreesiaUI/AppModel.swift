#if canImport(UIKit)
import Combine
import FreesiaKit
import SwiftUI
import UIKit

public enum DictationPhase: Equatable {
    case idle
    case starting
    case recording
    case transcribing
    case retrying(attempt: Int)
    case formatting
    case done
    case failed(String)

    var isProcessing: Bool {
        switch self {
        case .transcribing, .retrying, .formatting: return true
        default: return false
        }
    }
}

/// The settings the engine closures read, from whatever thread a request runs on.
private final class EngineConfig: @unchecked Sendable {
    private let lock = NSLock()
    private var server = ""
    private var model = "auto"
    var onUnauthorized: (@Sendable () -> Void)?

    func update(_ settings: AppSettings) {
        lock.withLock { server = settings.cloudServer; model = settings.geminiModel }
    }

    var cloudServer: String { lock.withLock { server } }
    var geminiModel: String { lock.withLock { model } }
}

/// Everything the screens show and do: settings, history, the engines and the
/// record → transcribe → format → deliver state machine.
@MainActor
public final class AppModel: ObservableObject {
    public static let shared: AppModel = {
        let demo = ProcessInfo.processInfo.arguments.drop { $0 != "-FreesiaDemo" }.dropFirst().first
        return AppModel(demo: demo)
    }()

    @Published public var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            config.update(settings)
            Haptics.enabled = settings.haptics
            if !isDemo { storage.save(settings) }
        }
    }
    @Published public private(set) var history: [HistoryItem]
    @Published public private(set) var phase: DictationPhase = .idle
    @Published public private(set) var elapsedSeconds = 0
    /// The dictation shown on the Home screen
    @Published public private(set) var latest: HistoryItem?
    @Published public private(set) var copiedItem: UUID?
    @Published public var toast: String?
    @Published public private(set) var cloudSignedIn: Bool
    @Published public private(set) var geminiReady: Bool
    @Published public var showEngineSetup = false
    @Published public var showConsent = false
    @Published public var selectedTab = 0

    public let meter = LevelMeter()
    public let isDemo: Bool
    /// A take left running, for example in a pocket, stops by itself after 30 minutes
    static let longestTake = 30 * 60

    private let storage: LocalStore
    private let secrets: SecretStore
    private let config = EngineConfig()
    private let cloud: FreesiaAPI
    private let gemini: GeminiAPI
    private let recorder = Recorder()
    private var take: String?
    private var ticker: Task<Void, Never>?
    private var runId = 0
    private var pendingStart = false
    private var waitingForConsent: HistoryItem?

    public init(demo: String? = nil) {
        isDemo = demo != nil
        let root = demo == nil ? LocalStore.defaultRoot()
            : FileManager.default.temporaryDirectory.appendingPathComponent("freesia-demo-\(UUID().uuidString)")
        storage = LocalStore(root: root)
        let secrets: SecretStore = demo == nil ? KeychainSecretStore(fallbackDirectory: root) : MemorySecretStore()
        self.secrets = secrets
        let transport = URLSessionTransport()
        let config = self.config
        cloud = FreesiaAPI(transport: transport, server: { config.cloudServer }, token: { secrets.get(SecretName.cloudToken) },
                           onUnauthorized: { config.onUnauthorized?() })
        gemini = GeminiAPI(transport: transport, key: { secrets.get(SecretName.geminiKey) }, model: { config.geminiModel })

        let loaded = storage.loadSettings()
        settings = loaded
        history = storage.loadHistory()
        cloudSignedIn = !loaded.cloudServer.isEmpty && !(secrets.get(SecretName.cloudToken) ?? "").isEmpty
        geminiReady = !(secrets.get(SecretName.geminiKey) ?? "").isEmpty
        config.update(loaded)
        Haptics.enabled = loaded.haptics

        config.onUnauthorized = { [weak self] in Task { @MainActor in self?.cloudSessionEnded() } }
        recorder.onInterrupted = { [weak self] in
            guard let self, self.phase == .recording else { return }
            self.toast = "Recording interrupted. Transcribing what was captured."
            self.finish()
        }
        if let demo { applyDemo(demo) } else { recoverLostRecordings() }
    }

    // MARK: engines

    public var style: Style { Styles.byId(settings.styleId) }

    public var engineReady: Bool { settings.engine == "gemini" ? geminiReady : cloudSignedIn }

    public var engineSummary: String {
        if settings.engine == "gemini" { return geminiReady ? "Google Gemini" : "Gemini: add a key" }
        if cloudSignedIn { return settings.cloudUsername.isEmpty ? "Freesia Cloud" : "Freesia Cloud · \(settings.cloudUsername)" }
        return "Not signed in"
    }

    private var engine: SpeechEngine { settings.engine == "gemini" ? gemini : CloudSpeechEngine(api: cloud) }

    // MARK: permission to send recordings

    private var consentKey: String { settings.engine == "gemini" ? "gemini" : "cloud:\(settings.cloudServer)" }

    /// Who receives the recordings, as shown when asking for permission.
    public var recipient: String {
        if settings.engine == "gemini" { return "Google (Gemini API)" }
        return URL(string: settings.cloudServer)?.host ?? "your Freesia Cloud server"
    }

    /// Recordings leave the phone only after the user has agreed to this recipient.
    private func allowedToSend() -> Bool {
        if settings.consent.contains(consentKey) { return true }
        showConsent = true
        return false
    }

    public func grantConsent() {
        if !settings.consent.contains(consentKey) { settings.consent.append(consentKey) }
        showConsent = false
        if let item = waitingForConsent {
            waitingForConsent = nil
            retry(item)
        } else {
            startIfIdle()
        }
    }

    public func declineConsent() {
        waitingForConsent = nil
        showConsent = false
    }

    public func signInCloud(server: String, username: String, password: String) async throws {
        let base = try FreesiaAPI.normalizeServer(server)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty || password.isEmpty { throw ApiError(.config, "Enter your username and password.") }
        let result = try await cloud.login(server: base, username: user, password: password, device: "Freesia for \(UIDevice.current.model)")
        secrets.set(SecretName.cloudToken, result.token)
        settings.cloudServer = base
        settings.cloudUsername = result.username
        settings.engine = "cloud"
        cloudSignedIn = true
    }

    public func signOutCloud() async {
        try? await cloud.logout()
        secrets.set(SecretName.cloudToken, nil)
        cloudSignedIn = false
        if geminiReady { settings.engine = "gemini" }
    }

    public func checkCloud() async throws -> MeInfo { try await cloud.me() }

    private func cloudSessionEnded() {
        secrets.set(SecretName.cloudToken, nil)
        cloudSignedIn = false
    }

    /// Validates the key with Google before it replaces the one saved on the phone.
    @discardableResult
    public func saveGeminiKey(_ key: String) async throws -> [GeminiModel] {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = try await gemini.listModels(candidateKey: trimmed)
        secrets.set(SecretName.geminiKey, trimmed)
        geminiReady = true
        if !cloudSignedIn { settings.engine = "gemini" }
        return models
    }

    public func removeGeminiKey() {
        secrets.set(SecretName.geminiKey, nil)
        geminiReady = false
        settings.geminiModel = "auto"
        if cloudSignedIn { settings.engine = "cloud" }
    }

    public func geminiModels() async throws -> [GeminiModel] { try await gemini.listModels() }

    // MARK: dictation

    public var orbState: OrbState {
        switch phase {
        case .idle: return .idle
        case .starting, .recording: return .listening
        case .transcribing, .retrying, .formatting: return .processing
        case .done: return .done
        case .failed: return .error
        }
    }

    /// The orb, the Action Button and the `freesia://dictate` link all land here.
    public func toggle() {
        switch phase {
        case .recording: finish()
        case .idle, .done, .failed: Task { await start() }
        default: break
        }
    }

    /// From a shortcut or link: start as soon as the app is on screen.
    public func requestDictation() {
        selectedTab = 0
        if UIApplication.shared.applicationState == .active { startIfIdle(); return }
        pendingStart = true
        // The scene may already be active by the time a shortcut's intent runs
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if UIApplication.shared.applicationState == .active { becameActive() }
        }
    }

    public func becameActive() {
        if pendingStart { pendingStart = false; startIfIdle() }
    }

    private func startIfIdle() {
        switch phase {
        case .idle, .done, .failed: Task { await start() }
        default: break
        }
    }

    public func start() async {
        if isDemo { return }
        guard engineReady else { showEngineSetup = true; return }
        guard allowedToSend() else { return }
        phase = .starting
        guard await Recorder.requestPermission() else {
            fail("Microphone access is off. Allow Freesia in Settings → Privacy & Security → Microphone.")
            return
        }
        let name = storage.newRecordingName()
        do {
            try recorder.start(url: storage.recordingURL(name))
        } catch {
            storage.deleteRecording(name)
            fail((error as? AudioError)?.message ?? "The microphone could not start. Try again.")
            return
        }
        take = name
        elapsedSeconds = 0
        latest = nil
        copiedItem = nil
        phase = .recording
        Haptics.tap()
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .recording else { return }
                self.meter.level = self.recorder.level()
                let seconds = Int(self.recorder.currentTime)
                if seconds != self.elapsedSeconds { self.elapsedSeconds = seconds }
                if seconds >= Self.longestTake {
                    self.toast = "That is the longest take Freesia records. Transcribing it now."
                    self.finish()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    public func finish() {
        guard phase == .recording, let name = take else { return }
        ticker?.cancel()
        let timed = recorder.stop()
        meter.level = 0
        take = nil
        Haptics.tap()
        let length = (try? Wav.info(storage.recordingURL(name)).durationSec) ?? timed
        if length < 0.4 {
            storage.deleteRecording(name)
            phase = .idle
            toast = "That was too short. Tap, speak, then tap again."
            return
        }
        Task { await process(recording: name, durationSec: length, replacing: nil) }
    }

    /// Stops the take and throws it away.
    public func cancel() {
        guard phase == .recording, let name = take else { return }
        ticker?.cancel()
        recorder.stop()
        meter.level = 0
        take = nil
        storage.deleteRecording(name)
        phase = .idle
    }

    public func retry(_ item: HistoryItem) {
        guard !phase.isProcessing, phase != .recording, let name = item.audioFile else { return }
        guard engineReady else { showEngineSetup = true; return }
        guard allowedToSend() else { waitingForConsent = item; return }
        selectedTab = 0
        Task { await process(recording: name, durationSec: item.durationSec, replacing: item.id) }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        Haptics.failure()
    }

    private func process(recording name: String, durationSec: Double, replacing: UUID?) async {
        runId += 1
        let run = runId
        phase = .transcribing
        let background = UIApplication.shared.beginBackgroundTask(withName: "Freesia dictation")
        defer { UIApplication.shared.endBackgroundTask(background) }

        let wav = storage.recordingURL(name)
        let aac = wav.deletingPathExtension().appendingPathExtension("aac")
        // The WAV is uploaded as it is when the phone cannot compress it
        let compressed = await Task.detached(priority: .userInitiated) { () -> Bool in
            do { try AacEncoder.encode(wav: wav, to: aac); return AacEncoder.isADTS(aac) } catch { return false }
        }.value
        defer { try? FileManager.default.removeItem(at: aac) }

        let options = settings.pipelineOptions
        let engineName = settings.engine
        do {
            let result = try await TranscriptPipeline(engine: engine).run(
                audio: compressed ? aac : wav, mime: compressed ? "audio/aac" : "audio/wav",
                durationSec: durationSec, options: options,
                onStage: { [weak self] stage in Task { @MainActor in self?.show(stage, run: run) } })
            guard run == runId else { return }
            if result.text.isEmpty {
                storage.deleteRecording(name)
                if let replacing { remove(replacing) }
                phase = .idle
                toast = "No speech was heard in that recording."
                return
            }
            let keep = settings.keepRecordings
            if !keep { storage.deleteRecording(name) }
            let item = HistoryItem(id: replacing ?? UUID(), status: .done, text: result.text, raw: result.raw, styleId: options.styleId,
                                   engine: engineName, durationSec: durationSec, audioFile: keep ? name : nil)
            store(item)
            latest = item
            if settings.autoCopy { copy(item) }
            phase = .done
            Haptics.success()
        } catch {
            guard run == runId else { return }
            let message = (error as? ApiError)?.message ?? "Something went wrong. The recording is saved; try again."
            // The audio stays until its text is delivered
            let item = HistoryItem(id: replacing ?? UUID(), status: .failed, styleId: options.styleId, engine: engineName,
                                   durationSec: durationSec, audioFile: name, error: message)
            store(item)
            latest = item
            fail(message)
        }
    }

    private func show(_ stage: PipelineStage, run: Int) {
        guard run == runId, phase.isProcessing else { return }
        switch stage {
        case .transcribing: phase = .transcribing
        case .retrying(let attempt, _): phase = .retrying(attempt: attempt)
        case .formatting: phase = .formatting
        }
    }

    public func copy(_ item: HistoryItem) {
        Clipboard.copy(item.text)
        copiedItem = item.id
    }

    public func dismissResult() {
        latest = nil
        if case .recording = phase { return }
        if !phase.isProcessing { phase = .idle }
    }

    // MARK: history

    private func store(_ item: HistoryItem) {
        var items = history.filter { $0.id != item.id }
        items.insert(item, at: 0)
        history = items
        if !isDemo { storage.save(items) }
    }

    private func remove(_ id: UUID) {
        history.removeAll { $0.id == id }
        if latest?.id == id { latest = nil }
        if !isDemo { storage.save(history) }
    }

    public func delete(_ item: HistoryItem) {
        storage.deleteRecording(item.audioFile)
        remove(item.id)
    }

    public func clearHistory() {
        for item in history { storage.deleteRecording(item.audioFile) }
        history = []
        latest = nil
        if !isDemo { storage.save([]) }
    }

    public var wordsToday: Int {
        let calendar = Calendar.current
        return history.filter { $0.status == .done && calendar.isDateInToday($0.date) }.reduce(0) { $0 + $1.words }
    }

    /// Takes cut short by a crash or by iOS closing the app wait in History for a retry.
    private func recoverLostRecordings() {
        var items = history
        var changed = false
        // An entry whose audio is gone can no longer be retried
        for (i, item) in items.enumerated() where item.status == .failed {
            if let name = item.audioFile, !FileManager.default.fileExists(atPath: storage.recordingURL(name).path) {
                items[i].audioFile = nil
                changed = true
            }
        }
        for name in storage.orphanRecordings(known: items) {
            guard let info = try? Wav.repair(storage.recordingURL(name)), info.durationSec >= 0.4 else {
                storage.deleteRecording(name)
                continue
            }
            items.insert(HistoryItem(status: .failed, styleId: settings.styleId, engine: settings.engine, durationSec: info.durationSec,
                                     audioFile: name, error: "This recording was interrupted before it was transcribed."), at: 0)
            changed = true
        }
        if changed {
            history = items
            storage.save(items)
        }
    }

    // MARK: vocabulary

    public func addWord(_ word: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty || settings.dictionary.contains(where: { $0.lowercased() == w.lowercased() }) { return }
        settings.dictionary.append(w)
    }

    /// Returns false when the pair is not usable (either side blank, or the same word).
    @discardableResult
    public func teach(from: String, to: String) -> Bool {
        guard let taught = Vocab.teach(corrections: settings.corrections, dictionary: settings.dictionary, from: from, to: to) else { return false }
        settings.corrections = taught.corrections
        settings.dictionary = taught.dictionary
        return true
    }

    // MARK: screenshots

    /// `-FreesiaDemo <scene>`: sample data and a fixed state, with no network and
    /// no microphone, for the CI screenshots and App Store captures.
    private func applyDemo(_ scene: String) {
        var s = AppSettings()
        s.onboarded = scene != "welcome"
        s.cloudServer = "https://voice.example.com"
        s.cloudUsername = "ada"
        s.dictionary = ["PyTorch", "Qwen3-ASR", "Freesia"]
        s.corrections = [Correction(from: "free zha", to: "Freesia")]
        s.styleId = scene == "result" ? "email" : "normal"
        settings = s
        config.update(s)
        cloudSignedIn = scene != "welcome"
        let now = Date()
        let samples: [(String, String, Double, TimeInterval)] = [
            ("Hi Maya, thanks for sending the draft over. I read it on the train this morning and I think the second section is the strongest part. Could we move the pricing table up, right after the introduction? I can turn my notes into comments by Friday.", "email", 31, -90),
            ("ok running 10 min late, save me a seat", "casual", 4, -3_600),
            ("• Ship the iPhone build to TestFlight\n• Ask Arash about the server limit\n• Book the room for Thursday", "bullets", 12, -9_000),
            ("The encoder writes AAC-LC in an ADTS stream so the server can decode it from a pipe.", "technical", 9, -90_000),
        ]
        var items = samples.map { HistoryItem(date: now.addingTimeInterval($0.3), status: .done, text: $0.0, raw: $0.0, styleId: $0.1, engine: "cloud", durationSec: $0.2) }
        items.insert(HistoryItem(date: now.addingTimeInterval(-7_200), status: .failed, styleId: "normal", engine: "cloud", durationSec: 18,
                                 audioFile: "take-demo.wav", error: "Could not reach the server. Check your connection."), at: 2)
        history = items
        switch scene {
        case "recording":
            phase = .recording
            elapsedSeconds = 7
            ticker = Task { [weak self] in
                var t = 0.0
                while !Task.isCancelled {
                    self?.meter.level = 0.45 + 0.4 * sin(t * 5.1) * sin(t * 1.7)
                    t += 0.05
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            }
        case "processing": phase = .formatting
        case "result":
            latest = items[0]
            copiedItem = items[0].id
            phase = .done
        case "consent": showConsent = true
        case "history": selectedTab = 1
        case "styles": selectedTab = 2
        case "settings": selectedTab = 3
        default: break
        }
    }
}
#endif
