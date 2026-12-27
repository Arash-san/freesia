import AppIntents
import FreesiaUI

/// "Start dictation" for the Action Button, Back Tap, Siri, Spotlight and the
/// Shortcuts app. iOS has no way for an app to type into other apps, so this is
/// the quickest route in: one press opens Freesia already listening.
struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start dictation"
    static let description = IntentDescription("Opens Freesia and starts recording. Tap the bloom when you finish and the text is copied to the clipboard.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.requestDictation()
        return .result()
    }
}

struct FreesiaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: [
                "Start dictation in \(.applicationName)",
                "Dictate with \(.applicationName)",
                "Start \(.applicationName) dictation",
            ],
            shortTitle: "Start dictation",
            systemImageName: "mic.fill"
        )
    }
}
