import Foundation
import Security

// MARK: secrets

/// Where the Cloud token and the Gemini key live. They are separate entries, so
/// signing out of Cloud keeps the Gemini key and the other way round.
public protocol SecretStore: Sendable {
    func get(_ name: String) -> String?
    func set(_ name: String, _ value: String?)
}

public enum SecretName {
    public static let cloudToken = "cloud-token"
    public static let geminiKey = "gemini-key"
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func get(_ name: String) -> String? { lock.withLock { values[name] } }

    public func set(_ name: String, _ value: String?) { lock.withLock { values[name] = value } }
}

/// The iOS Keychain, readable after the first unlock and never synced or backed up
/// to another device. Builds re-signed without a keychain entitlement (some
/// sideloading tools) cannot use the Keychain, so a protected file in the app's
/// own container takes over for them.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    private let service: String
    private let fallbackDirectory: URL?
    private let lock = NSLock()

    public init(service: String = "com.freesia.app", fallbackDirectory: URL?) {
        self.service = service; self.fallbackDirectory = fallbackDirectory
    }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name]
    }

    private func fallbackFile(_ name: String) -> URL? {
        fallbackDirectory?.appendingPathComponent(".secret-\(name)")
    }

    public func get(_ name: String) -> String? {
        lock.withLock {
            var q = query(name)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
               let value = String(data: data, encoding: .utf8), !value.isEmpty {
                return value
            }
            guard let file = fallbackFile(name), let data = try? Data(contentsOf: file) else { return nil }
            let value = String(data: data, encoding: .utf8) ?? ""
            return value.isEmpty ? nil : value
        }
    }

    public func set(_ name: String, _ value: String?) {
        lock.withLock {
            SecItemDelete(query(name) as CFDictionary)
            if let file = fallbackFile(name) { try? FileManager.default.removeItem(at: file) }
            guard let value, !value.isEmpty else { return }
            var q = query(name)
            q[kSecValueData as String] = Data(value.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
            guard let file = fallbackFile(name) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try? Data(value.utf8).write(to: file, options: options)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = file
            try? target.setResourceValues(values)
        }
    }
}

// MARK: settings

public struct AppSettings: Codable, Equatable, Sendable {
    /// "cloud" or "gemini"
    public var engine = "cloud"
    public var cloudServer = ""
    public var cloudUsername = ""
    public var geminiModel = "auto"
    public var language = "auto"
    public var nativeLanguage = "fa"
    public var styleId = "normal"
    public var dictionary: [String] = []
    public var corrections: [Correction] = []
    /// Put every finished dictation on the clipboard
    public var autoCopy = true
    public var haptics = true
    /// Keep the audio of dictations that succeeded (failed ones are always kept)
    public var keepRecordings = false
    public var onboarded = false
    /// Engines the user allowed to receive recordings: "gemini", or "cloud:" and the server address
    public var consent: [String] = []

    public init() {}

    // Missing keys keep their defaults, so settings written by an older build still load
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? d.engine
        cloudServer = try c.decodeIfPresent(String.self, forKey: .cloudServer) ?? d.cloudServer
        cloudUsername = try c.decodeIfPresent(String.self, forKey: .cloudUsername) ?? d.cloudUsername
        geminiModel = try c.decodeIfPresent(String.self, forKey: .geminiModel) ?? d.geminiModel
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? d.language
        nativeLanguage = try c.decodeIfPresent(String.self, forKey: .nativeLanguage) ?? d.nativeLanguage
        styleId = try c.decodeIfPresent(String.self, forKey: .styleId) ?? d.styleId
        dictionary = try c.decodeIfPresent([String].self, forKey: .dictionary) ?? d.dictionary
        corrections = try c.decodeIfPresent([Correction].self, forKey: .corrections) ?? d.corrections
        autoCopy = try c.decodeIfPresent(Bool.self, forKey: .autoCopy) ?? d.autoCopy
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? d.haptics
        keepRecordings = try c.decodeIfPresent(Bool.self, forKey: .keepRecordings) ?? d.keepRecordings
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? d.onboarded
        consent = try c.decodeIfPresent([String].self, forKey: .consent) ?? d.consent
    }

    public var pipelineOptions: PipelineOptions {
        PipelineOptions(styleId: styleId, language: language, nativeLanguage: nativeLanguage, dictionary: dictionary, corrections: corrections)
    }
}

// MARK: history

public struct HistoryItem: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case done, failed }

    public var id: UUID
    public var date: Date
    public var status: Status
    /// The delivered text; empty while a failed take waits for a retry
    public var text: String
    /// What the speech model heard, before formatting
    public var raw: String
    public var styleId: String
    public var engine: String
    public var durationSec: Double
    /// File name inside the recordings folder, while the audio is kept
    public var audioFile: String?
    public var error: String?

    public init(id: UUID = UUID(), date: Date = Date(), status: Status, text: String = "", raw: String = "", styleId: String,
                engine: String, durationSec: Double, audioFile: String? = nil, error: String? = nil) {
        self.id = id; self.date = date; self.status = status; self.text = text; self.raw = raw; self.styleId = styleId
        self.engine = engine; self.durationSec = durationSec; self.audioFile = audioFile; self.error = error
    }

    public var words: Int { text.split { $0.isWhitespace }.count }
}

/// Settings, history and recordings in the app's own container. Nothing here
/// leaves the phone.
public final class LocalStore: @unchecked Sendable {
    public static let historyLimit = 500

    public let root: URL
    public let recordings: URL
    private let settingsFile: URL
    private let historyFile: URL

    public init(root: URL) {
        self.root = root
        recordings = root.appendingPathComponent("recordings", isDirectory: true)
        settingsFile = root.appendingPathComponent("settings.json")
        historyFile = root.appendingPathComponent("history.json")
        try? FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
    }

    public static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Freesia", isDirectory: true)
    }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, _ file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic])
    }

    public func loadSettings() -> AppSettings { read(AppSettings.self, settingsFile) ?? AppSettings() }

    public func save(_ settings: AppSettings) { write(settings, settingsFile) }

    public func loadHistory() -> [HistoryItem] { read([HistoryItem].self, historyFile) ?? [] }

    /// Newest first. Items past the limit lose their audio with their entry.
    public func save(_ history: [HistoryItem]) {
        for dropped in history.dropFirst(Self.historyLimit) { deleteRecording(dropped.audioFile) }
        write(Array(history.prefix(Self.historyLimit)), historyFile)
    }

    public func recordingURL(_ name: String) -> URL { recordings.appendingPathComponent(name) }

    public func newRecordingName(ext: String = "wav") -> String {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        return "take-\(stamp)-\(UUID().uuidString.prefix(8)).\(ext)"
    }

    public func deleteRecording(_ name: String?) {
        guard let name, !name.isEmpty else { return }
        try? FileManager.default.removeItem(at: recordingURL(name))
    }

    /// Recordings on disk that no history entry points at: takes cut short by a
    /// crash or by iOS ending the app. Compressed copies (`.aac`) are derived files.
    public func orphanRecordings(known: [HistoryItem]) -> [String] {
        let listed = Set(known.compactMap(\.audioFile))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: recordings.path)) ?? []
        return names.filter { $0.hasSuffix(".wav") && !listed.contains($0) }.sorted()
    }
}
