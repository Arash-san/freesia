#if canImport(UIKit)
import FreesiaKit
import SwiftUI

struct StylesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Styles.builtIn) { style in
                        Button { model.settings.styleId = style.id } label: {
                            HStack(spacing: 12) {
                                Text(style.icon).font(.system(size: 24)).frame(width: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(style.name).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.ink)
                                    Text(style.detail).font(.system(size: 13)).foregroundStyle(Theme.ink3)
                                }
                                Spacer()
                                if style.id == model.settings.styleId {
                                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.raise)
                        .accessibilityAddTraits(style.id == model.settings.styleId ? .isSelected : [])
                    }
                } footer: {
                    Text("A style decides how your words read. Verbatim skips formatting and gives you the raw transcript.")
                }

                Section {
                    Picker("I speak", selection: $model.settings.nativeLanguage) {
                        ForEach(Styles.nativeLanguages) { Text($0.name).tag($0.code) }
                    }
                    .listRowBackground(Theme.raise)
                } header: {
                    Text("Native Language")
                } footer: {
                    Text("With the Native Language style you speak this language and get English text.")
                }
            }
            .freesiaList()
            .navigationTitle("Styles")
        }
    }
}
#endif
