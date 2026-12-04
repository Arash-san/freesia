#if canImport(UIKit)
import FreesiaKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "–") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Use", selection: $model.settings.engine) {
                        Text("Freesia Cloud").tag("cloud")
                        Text("Google Gemini").tag("gemini")
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    NavigationLink { CloudAccountView() } label: {
                        row("Freesia Cloud", model.cloudSignedIn ? "Signed in as \(model.settings.cloudUsername)" : "Not signed in", ok: model.cloudSignedIn)
                    }
                    NavigationLink { GeminiSetupView() } label: {
                        row("Google Gemini", model.geminiReady ? "API key saved" : "No API key", ok: model.geminiReady)
                    }
                } header: {
                    Text("Speech engine")
                } footer: {
                    Text(model.settings.engine == "gemini"
                        ? "Recordings go straight to Google with your own API key. Google's pricing and quota apply."
                        : "Recordings go to the Freesia Voice server you sign in to, which transcribes them and stores nothing.")
                }

                Section("Dictation") {
                    Picker("Spoken language", selection: $model.settings.language) {
                        ForEach(Styles.dictationLanguages) { Text($0.name).tag($0.code) }
                    }
                    Toggle("Copy every dictation", isOn: $model.settings.autoCopy)
                    Toggle("Haptics", isOn: $model.settings.haptics)
                    Toggle("Keep recordings after success", isOn: $model.settings.keepRecordings)
                }

                Section {
                    NavigationLink { VocabularyView() } label: {
                        row("Vocabulary", "\(count(model.settings.dictionary.count, "word")) · \(count(model.settings.corrections.count, "correction"))", ok: nil)
                    }
                } footer: {
                    Text("Names and jargon you add are sent to the speech model as spelling hints.")
                }

                Section {
                    NavigationLink("Start dictation without opening the app") { QuickStartView() }
                }

                Section {
                    Text("Settings, history and saved recordings stay on this iPhone. Audio leaves it only for the speech engine you chose, and only when you dictate. The Cloud token and the Gemini key are in the iOS Keychain. Freesia has no analytics and no ads.")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    Link("Source code on GitHub", destination: URL(string: "https://github.com/arash-san/freesia")!)
                    LabeledContent("Version", value: version)
                } header: {
                    Text("Privacy and about")
                }
            }
            .listRowBackground(Theme.raise)
            .tint(Theme.accent)
            .freesiaList()
            .navigationTitle("Settings")
        }
    }

    private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private func row(_ title: String, _ detail: String, ok: Bool?) -> some View {
        HStack(spacing: 10) {
            if let ok { Circle().fill(ok ? Theme.ok : Theme.ink4).frame(width: 8, height: 8) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.ink)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.ink3)
            }
        }
    }
}

// MARK: Freesia Cloud

struct CloudAccountView: View {
    @EnvironmentObject private var model: AppModel
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @State private var status: String?
    var onDone: (() -> Void)?

    var body: some View {
        Form {
            if model.cloudSignedIn {
                Section("Account") {
                    LabeledContent("Server", value: model.settings.cloudServer.replacingOccurrences(of: "https://", with: ""))
                    LabeledContent("Username", value: model.settings.cloudUsername)
                    if let status { Text(status).font(.system(size: 13)).foregroundStyle(Theme.ok) }
                }
                Section {
                    Button("Check the connection") { run { status = try await describe(model.checkCloud()) } }
                    Button("Sign out", role: .destructive) { run { await model.signOutCloud(); status = nil } }
                }
            } else {
                Section {
                    TextField(FreesiaAPI.serverPlaceholder, text: $server)
                        .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(.password)
                } header: {
                    Text("Sign in to your server")
                } footer: {
                    Text("Use the server address, username and password you were given. Your recordings are sent to this server for transcription and formatting. Only a device token is kept on this iPhone, never your password.")
                }
                Section {
                    Button(busy ? "Signing in…" : "Sign in") {
                        run {
                            try await model.signInCloud(server: server, username: username, password: password)
                            password = ""
                            onDone?()
                        }
                    }
                    .disabled(busy || server.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
            if let error { Section { Text(error).foregroundStyle(Theme.bad) } }
        }
        .tint(Theme.accent)
        .freesiaList()
        .navigationTitle("Freesia Cloud")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if server.isEmpty { server = model.settings.cloudServer }
            if username.isEmpty { username = model.settings.cloudUsername }
        }
    }

    private func describe(_ me: MeInfo) -> String {
        "Connected as \(me.username)." + (me.asrModel.map { " Speech model: \($0)." } ?? "")
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            do { try await work() } catch let e { error = (e as? ApiError)?.message ?? "Something went wrong. Try again." }
            busy = false
        }
    }
}

// MARK: Gemini

struct GeminiSetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var key = ""
    @State private var models: [GeminiModel] = []
    @State private var busy = false
    @State private var error: String?
    var onDone: (() -> Void)?

    var body: some View {
        Form {
            Section {
                SecureField(model.geminiReady ? "Replace the saved key" : "Gemini API key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(busy ? "Checking…" : "Save and test") {
                    run {
                        models = try await model.saveGeminiKey(key)
                        key = ""
                        onDone?()
                    }
                }
                .disabled(busy || key.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("Your own key")
            } footer: {
                Text("Create a key at aistudio.google.com. Recordings and transcripts go directly from this iPhone to Google for transcription and formatting. The key is tested before it replaces a saved one, and it is kept in the iOS Keychain.")
            }
            if model.geminiReady {
                Section("Model") {
                    Picker("Model", selection: $model.settings.geminiModel) {
                        Text("Automatic").tag("auto")
                        ForEach(models) { Text($0.name).tag($0.id) }
                        if model.settings.geminiModel != "auto" && !models.contains(where: { $0.id == model.settings.geminiModel }) {
                            Text(model.settings.geminiModel).tag(model.settings.geminiModel)
                        }
                    }
                }
                Section { Button("Remove the key", role: .destructive) { model.removeGeminiKey(); models = [] } }
            }
            if let error { Section { Text(error).foregroundStyle(Theme.bad) } }
        }
        .tint(Theme.accent)
        .freesiaList()
        .navigationTitle("Google Gemini")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if model.geminiReady && models.isEmpty && !model.isDemo { models = (try? await model.geminiModels()) ?? [] }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            do { try await work() } catch let e { error = (e as? ApiError)?.message ?? "Something went wrong. Try again." }
            busy = false
        }
    }
}

// MARK: vocabulary

struct VocabularyView: View {
    @EnvironmentObject private var model: AppModel
    @State private var word = ""
    @State private var from = ""
    @State private var to = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add a name or term", text: $word).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(addWord)
                    Button("Add", action: addWord).disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(model.settings.dictionary, id: \.self) { Text($0) }
                    .onDelete { model.settings.dictionary.remove(atOffsets: $0) }
            } header: {
                Text("Words")
            } footer: {
                Text("Freesia spells these exactly as written, even when you say them with a pause or spell them out.")
            }
            Section {
                HStack(spacing: 8) {
                    TextField("It wrote", text: $from).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Image(systemName: "arrow.right").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    TextField("Should be", text: $to).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Add") { if model.teach(from: from, to: to) { from = ""; to = "" } }
                        .disabled(from.trimmingCharacters(in: .whitespaces).isEmpty || to.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(model.settings.corrections, id: \.self) { c in
                    HStack {
                        Text(c.from).foregroundStyle(Theme.ink3)
                        Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(Theme.ink4)
                        Text(c.to)
                    }
                }
                .onDelete { model.settings.corrections.remove(atOffsets: $0) }
            } header: {
                Text("Corrections")
            }
        }
        .tint(Theme.accent)
        .freesiaList()
        .navigationTitle("Vocabulary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private func addWord() {
        model.addWord(word)
        word = ""
    }
}

// MARK: quick start

struct QuickStartView: View {
    var body: some View {
        List {
            Section {
                step("1", "Open Settings → Action Button and swipe to Shortcut.")
                step("2", "Choose Freesia → Start dictation.")
                step("3", "Hold the Action Button anywhere, speak, tap the bloom, then paste.")
            } header: {
                Text("Action Button")
            } footer: {
                Text("On an iPhone without an Action Button, use Settings → Accessibility → Touch → Back Tap with a shortcut that runs “Start dictation”.")
            }
            Section {
                step("•", "Say “Start dictation in Freesia” to Siri.")
                step("•", "Add “Start dictation” from the Shortcuts app to your Home Screen, Lock Screen or Control Centre.")
                step("•", "Open the link freesia://dictate from any automation.")
            } header: {
                Text("Other ways")
            } footer: {
                Text("iOS does not let an app type into other apps, so Freesia copies your text and you paste it where you want it.")
            }
        }
        .freesiaList()
        .navigationTitle("Quick start")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(mark).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).frame(width: 16)
            Text(text).font(.system(size: 15)).foregroundStyle(Theme.ink)
        }
        .listRowBackground(Theme.raise)
    }
}
#endif
