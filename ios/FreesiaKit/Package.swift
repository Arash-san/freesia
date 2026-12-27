// swift-tools-version: 6.0
import PackageDescription

// FreesiaKit: engines, prompts, vocabulary, audio and storage. No UI.
// FreesiaUI:  the SwiftUI app. Both also build for macOS so `swift build` and
//             `swift test` work on a Mac without Xcode.
let package = Package(
    name: "FreesiaKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FreesiaKit", targets: ["FreesiaKit"]),
        .library(name: "FreesiaUI", targets: ["FreesiaUI"]),
    ],
    targets: [
        .target(name: "FreesiaKit"),
        .target(name: "FreesiaUI", dependencies: ["FreesiaKit"]),
        .testTarget(name: "FreesiaKitTests", dependencies: ["FreesiaKit"]),
    ],
    swiftLanguageModes: [.v5]
)
