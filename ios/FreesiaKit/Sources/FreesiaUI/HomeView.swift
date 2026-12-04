#if canImport(UIKit)
import FreesiaKit
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var detail: HistoryItem?

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    header
                    Spacer(minLength: 8)
                    // A smaller bloom leaves room for the result and its buttons above the tab bar
                    orb(size: model.latest == nil ? min(geo.size.width * 0.86, 330, geo.size.height * 0.44)
                        : min(geo.size.width * 0.6, 220, geo.size.height * 0.27))
                    caption.padding(.top, 2)
                    Spacer(minLength: 16)
                    StyleChips()
                    resultArea.padding(.horizontal, 16).padding(.top, 14)
                }
                .padding(.bottom, 14)
                .frame(minHeight: geo.size.height)
                .animation(.spring(duration: 0.4), value: model.latest == nil)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Theme.bg.ignoresSafeArea())
        .sheet(item: $detail) { item in
            NavigationStack { HistoryDetailView(itemId: item.id) }.preferredColorScheme(.dark)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("Freesia").font(Theme.display(30)).foregroundStyle(Theme.ink)
            Spacer()
            Button { model.selectedTab = 3 } label: {
                HStack(spacing: 7) {
                    Circle().fill(model.engineReady ? Theme.ok : Theme.warn).frame(width: 7, height: 7)
                    Text(model.engineSummary).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2).lineLimit(1)
                }
                .padding(.horizontal, 11).frame(height: 30)
                .background(Theme.raise2, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.line))
            }
            .accessibilityLabel("Speech engine: \(model.engineSummary)")
        }
        .padding(.horizontal, 20).padding(.top, 10)
    }

    private func orb(size: CGFloat) -> some View {
        Button { model.toggle() } label: {
            ZStack {
                OrbView(state: model.orbState, meter: model.meter)
                orbIcon.font(.system(size: size * 0.11, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // Not .disabled: that would dim the orb while it shows progress
        .allowsHitTesting(!(model.phase.isProcessing || model.phase == .starting))
        .accessibilityLabel(model.phase == .recording ? "Stop and transcribe" : "Start dictation")
        .accessibilityIdentifier("orb")
    }

    @ViewBuilder private var orbIcon: some View {
        switch model.phase {
        case .recording: Image(systemName: "stop.fill")
        case .starting, .transcribing, .retrying, .formatting: ProgressView().tint(.white).controlSize(.large)
        case .done: Image(systemName: "checkmark")
        case .failed: Image(systemName: "exclamationmark")
        case .idle: Image(systemName: "mic.fill")
        }
    }

    private var caption: some View {
        VStack(spacing: 10) {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                .monospacedDigit().multilineTextAlignment(.center)
            Text(subtitle).font(.system(size: 13.5)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.phase == .recording {
                Button("Cancel") { model.cancel() }.buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.horizontal, 28)
        .animation(.easeOut(duration: 0.2), value: model.phase)
    }

    private var title: String {
        switch model.phase {
        case .idle: return "Tap the bloom and speak"
        case .starting: return "Starting…"
        case .recording: return formatClock(TimeInterval(model.elapsedSeconds))
        case .transcribing: return "Transcribing…"
        case .retrying(let attempt): return "Retrying (\(attempt) of 3)…"
        case .formatting: return "Formatting…"
        case .done: return model.settings.autoCopy ? "Copied to the clipboard" : "Done"
        case .failed: return "That did not work"
        }
    }

    private var subtitle: String {
        switch model.phase {
        case .idle: return model.engineReady ? "Tap again when you finish. Your words are formatted as \(model.style.name)." : "Choose a speech engine first."
        case .starting: return " "
        case .recording: return "Listening. Tap the bloom to finish."
        case .transcribing, .retrying: return "Your recording is safe on this iPhone until its text arrives."
        case .formatting: return "Writing it as \(model.style.name)."
        case .done: return model.settings.autoCopy ? "Switch to any app and paste." : "Copy or share it below."
        case .failed(let message): return message
        }
    }

    @ViewBuilder private var resultArea: some View {
        if let item = model.latest {
            ResultCard(item: item, open: { detail = item })
        } else if model.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("How it works").eyebrow()
                Text("Speak, and Freesia writes it the way you chose: a faithful quote, a polished email, bullet points. The text lands on your clipboard, ready to paste anywhere.")
                    .font(.system(size: 14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .card()
        } else {
            HStack {
                Text("\(model.wordsToday) words today").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
                Spacer()
                Button("History") { model.selectedTab = 1 }.font(.system(size: 13, weight: .medium)).tint(Theme.accent)
            }
            .padding(.horizontal, 6).frame(height: 30)
        }
    }
}

/// The style picker under the orb, as on the desktop's Home screen.
struct StyleChips: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Styles.builtIn) { style in
                        let selected = style.id == model.settings.styleId
                        Button { model.settings.styleId = style.id } label: {
                            HStack(spacing: 6) {
                                Text(style.icon).font(.system(size: 14))
                                Text(style.name).font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                            }
                            .foregroundStyle(selected ? Color(hex: 0x0b0b0d) : Theme.ink2)
                            .padding(.horizontal, 13).frame(height: 36)
                            .background {
                                if selected { Capsule().fill(Theme.bloomGradient) } else { Capsule().fill(Theme.raise2) }
                            }
                            .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.line))
                        }
                        .buttonStyle(.plain)
                        .id(style.id)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(model.settings.styleId, anchor: .center) }
        }
        .disabled(model.phase == .recording || model.phase.isProcessing)
    }
}

struct ResultCard: View {
    @EnvironmentObject private var model: AppModel
    let item: HistoryItem
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.status == .failed ? "Recording saved" : Styles.byId(item.styleId).name).eyebrow()
                Spacer()
                Button { model.dismissResult() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
                        .frame(width: 28, height: 28).background(Theme.raise2, in: Circle())
                }
                .accessibilityLabel("Dismiss")
            }
            if item.status == .failed {
                Text(item.error ?? "The recording could not be transcribed.")
                    .font(.system(size: 15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                Button("Try again") { model.retry(item) }.buttonStyle(PrimaryButtonStyle())
                    .disabled(item.audioFile == nil || model.phase.isProcessing)
            } else {
                Button(action: open) {
                    Text(item.text).font(.system(size: 16)).foregroundStyle(Theme.ink).lineSpacing(3)
                        .lineLimit(7).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                HStack(spacing: 10) {
                    Button { model.copy(item) } label: {
                        Label(model.copiedItem == item.id ? "Copied" : "Copy", systemImage: model.copiedItem == item.id ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    ShareLink(item: item.text) { Label("Share", systemImage: "square.and.arrow.up") }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .card()
    }
}
#endif
