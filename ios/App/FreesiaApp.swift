import FreesiaUI
import SwiftUI

@main
struct FreesiaApp: App {
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            FreesiaRootView(model: model)
        }
    }
}
