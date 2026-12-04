#if canImport(UIKit)
import FreesiaKit
import SwiftUI

/// The whole app: four tabs, the first-run welcome and the engine sheet.
public struct FreesiaRootView: View {
    @ObservedObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        TabView(selection: $model.selectedTab) {
            HomeView().tabItem { Label("Dictate", systemImage: "mic.fill") }.tag(0)
            HistoryView().tabItem { Label("History", systemImage: "clock") }.tag(1)
            StylesView().tabItem { Label("Styles", systemImage: "textformat") }.tag(2)
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag(3)
        }
        .tint(Theme.accent)
        .environmentObject(model)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) { ToastView(message: $model.toast) }
        .fullScreenCover(isPresented: Binding(get: { !model.settings.onboarded }, set: { if !$0 { model.settings.onboarded = true } })) {
            WelcomeView().environmentObject(model).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $model.showEngineSetup) {
            EngineSheet().environmentObject(model).preferredColorScheme(.dark)
        }
        .sheet(isPresented: $model.showConsent, onDismiss: { model.declineConsent() }) {
            ConsentSheet().environmentObject(model).preferredColorScheme(.dark)
        }
        .onOpenURL { url in
            if url.scheme == "freesia", url.host == "dictate" { model.requestDictation() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.becameActive() }
        }
    }
}

/// A short message that slides in from the top and leaves on its own.
struct ToastView: View {
    @Binding var message: String?

    var body: some View {
        Group {
            if let message {
                Text(message)
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.sheet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line2))
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                    .padding(.horizontal, 20).padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        if !Task.isCancelled { self.message = nil }
                    }
                    .onTapGesture { self.message = nil }
            }
        }
        .animation(.spring(duration: 0.35), value: message)
    }
}

/// First launch: what Freesia is and which engine to use.
struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    private let meter = LevelMeter()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                OrbView(state: .idle, meter: meter).frame(width: 250, height: 250).padding(.top, 8)
                Text("Speak freely.\nWrite beautifully.").font(Theme.display(38)).foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center).lineSpacing(2)
                Text("Tap, talk, and your words come back punctuated, polished and in the style you choose, ready to paste into any app.")
                    .font(.system(size: 15)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                    .padding(.horizontal, 30).padding(.top, 14)
                Spacer(minLength: 20)
                VStack(spacing: 10) {
                    NavigationLink { CloudAccountView(onDone: finish) } label: { Text("Sign in to Freesia Cloud") }
                        .buttonStyle(PrimaryButtonStyle())
                    NavigationLink { GeminiSetupView(onDone: finish) } label: { Text("Use my Google Gemini key").frame(maxWidth: .infinity) }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Set up later", action: finish).font(.system(size: 14)).tint(Theme.ink3).padding(.top, 6)
                }
                .padding(.horizontal, 24).padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg.ignoresSafeArea())
        }
        .tint(Theme.accent)
    }

    private func finish() { model.settings.onboarded = true }
}

/// Asked once per recipient, before the first recording leaves the phone.
struct ConsentSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Send your recordings to \(model.recipient)?").font(Theme.display(26)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                point("waveform", "What is sent: each recording you make, the words in your vocabulary, and the transcript for formatting.")
                point("server.rack", "Who receives it: \(model.recipient). \(model.settings.engine == "gemini" ? "Google processes it under the terms of your own API key." : "It is the server you signed in to.")")
                point("lock", "Why: to turn your speech into text in the style you chose. Freesia sends it nowhere else, and only when you dictate.")
            }
            Spacer(minLength: 4)
            Button("Allow") { model.grantConsent() }.buttonStyle(PrimaryButtonStyle())
            Button("Not now") { model.declineConsent() }.font(.system(size: 15)).tint(Theme.ink3).frame(maxWidth: .infinity)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(Theme.accent).frame(width: 20)
            Text(text).font(.system(size: 14.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shown when a dictation is started with no engine ready.
struct EngineSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink("Sign in to Freesia Cloud") { CloudAccountView(onDone: close) }
                    NavigationLink("Use my Google Gemini key") { GeminiSetupView(onDone: close) }
                } header: {
                    Text("Choose a speech engine")
                } footer: {
                    Text("Freesia needs a speech engine to turn your voice into text: a Freesia Voice server you have an account on, or Google Gemini with your own API key.")
                }
            }
            .freesiaList()
            .navigationTitle("Speech engine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) } }
        }
        .tint(Theme.accent)
        .presentationDetents([.medium, .large])
    }

    private func close() { model.showEngineSetup = false }
}
#endif
