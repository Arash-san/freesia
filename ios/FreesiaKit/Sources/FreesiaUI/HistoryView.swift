#if canImport(UIKit)
import FreesiaKit
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var confirmClear = false

    private var filtered: [HistoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return model.history }
        return model.history.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.raw.localizedCaseInsensitiveContains(q) }
    }

    /// Newest day first; the items inside a day keep their order.
    private var days: [(day: Date, items: [HistoryItem])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { (day: $0, items: groups[$0] ?? []) }
    }

    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.history.isEmpty {
                    ContentUnavailableView("No dictations yet", systemImage: "waveform",
                                           description: Text("What you dictate is kept here, on this iPhone only."))
                } else {
                    List {
                        ForEach(days, id: \.day) { group in
                            Section(dayLabel(group.day)) {
                                ForEach(group.items) { item in
                                    NavigationLink { HistoryDetailView(itemId: item.id) } label: { HistoryRow(item: item) }
                                        .listRowBackground(Theme.raise)
                                        .swipeActions(edge: .trailing) {
                                            Button(role: .destructive) { model.delete(item) } label: { Label("Delete", systemImage: "trash") }
                                        }
                                        .swipeActions(edge: .leading) {
                                            if item.status == .done {
                                                Button { model.copy(item) } label: { Label("Copy", systemImage: "doc.on.doc") }.tint(Theme.accent)
                                            }
                                        }
                                }
                            }
                        }
                    }
                    .searchable(text: $query, prompt: "Search your dictations")
                }
            }
            .freesiaList()
            .navigationTitle("History")
            .toolbar {
                if !model.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear") { confirmClear = true }.tint(Theme.ink2)
                    }
                }
            }
            .confirmationDialog("Delete every dictation and saved recording on this iPhone?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { model.clearHistory() }
            }
        }
    }
}

struct HistoryRow: View {
    let item: HistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if item.status == .failed {
                Label(item.audioFile == nil ? "Not transcribed" : "Not transcribed · recording saved", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.warn)
            } else {
                Text(item.text).font(.system(size: 15)).foregroundStyle(Theme.ink).lineLimit(3)
            }
            HStack(spacing: 6) {
                Text(Styles.byId(item.styleId).icon)
                Text(item.date.formatted(date: .omitted, time: .shortened))
                Text("·")
                Text(formatClock(item.durationSec))
                if item.status == .done {
                    Text("·")
                    Text("\(item.words) words")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.ink3)
        }
        .padding(.vertical, 3)
    }
}

/// Looks the item up by id, so a retry that finishes while this screen is open
/// shows its text straight away.
struct HistoryDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let itemId: UUID
    @State private var showRaw = false
    @State private var teachFrom = ""
    @State private var teachTo = ""

    private var item: HistoryItem? { model.history.first { $0.id == itemId } }

    var body: some View {
        ScrollView {
            if let item {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 6) {
                        Text(Styles.byId(item.styleId).icon)
                        Text(Styles.byId(item.styleId).name)
                        Text("·")
                        Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        Text("·")
                        Text(formatClock(item.durationSec))
                    }
                    .font(.system(size: 12.5)).foregroundStyle(Theme.ink3)

                    if item.status == .failed {
                        failed(item)
                    } else {
                        Text(item.text).font(.system(size: 17)).foregroundStyle(Theme.ink).lineSpacing(4)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).card()
                        HStack(spacing: 10) {
                            Button { model.copy(item) } label: {
                                Label(model.copiedItem == item.id ? "Copied" : "Copy", systemImage: model.copiedItem == item.id ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(PrimaryButtonStyle())
                            ShareLink(item: item.text) { Label("Share", systemImage: "square.and.arrow.up") }.buttonStyle(SecondaryButtonStyle())
                        }
                        if !item.raw.isEmpty && item.raw != item.text {
                            DisclosureGroup("What was heard", isExpanded: $showRaw) {
                                Text(item.raw).font(.system(size: 15)).foregroundStyle(Theme.ink2).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                            }
                            .font(.system(size: 14, weight: .medium)).tint(Theme.ink2).card()
                        }
                        teach
                        if item.audioFile != nil {
                            Button("Transcribe the recording again") { model.retry(item); dismiss() }.buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Dictation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    if let item { model.delete(item) }
                    dismiss()
                } label: { Image(systemName: "trash") }
                .tint(Theme.ink2)
                .accessibilityLabel("Delete")
            }
        }
        .onChange(of: item == nil) { _, gone in if gone { dismiss() } }
    }

    private func failed(_ item: HistoryItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Not transcribed", systemImage: "exclamationmark.triangle.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.warn)
            Text(item.error ?? "The recording could not be transcribed.").font(.system(size: 15)).foregroundStyle(Theme.ink2)
            if item.audioFile != nil {
                Text("The recording is saved on this iPhone until its text arrives.").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                Button("Try again") { model.retry(item); dismiss() }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .card()
    }

    /// The desktop's "teach a correction": fixes this spelling in every later dictation.
    private var teach: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Teach a correction").eyebrow()
            Text("If Freesia keeps writing a name or term wrong, tell it once.").font(.system(size: 13)).foregroundStyle(Theme.ink3)
            HStack(spacing: 8) {
                TextField("It wrote", text: $teachFrom).textInputAutocapitalization(.never).autocorrectionDisabled()
                Image(systemName: "arrow.right").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                TextField("Should be", text: $teachTo).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .textFieldStyle(.roundedBorder)
            Button("Save correction") {
                if model.teach(from: teachFrom, to: teachTo) {
                    model.toast = "Saved. Freesia will write “\(teachTo.trimmingCharacters(in: .whitespaces))” from now on."
                    teachFrom = ""; teachTo = ""
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(teachFrom.trimmingCharacters(in: .whitespaces).isEmpty || teachTo.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .card()
    }
}
#endif
