// swift-tools-version: 6.2
// Builds the headless parts without Xcode: `swift build` gives the `llamactl` command line tool,
// `swift test` runs the tests. The app itself is built from project.yml with xcodegen.
import PackageDescription

let settings: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "LlamaControl",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "llamactl", targets: ["LlamaControl"])],
    targets: [
        // The tool compiles the app's own model and service code, reached through two symlinks,
        // because the tests below need the same files in their module (they use internal names).
        .executableTarget(name: "LlamaControl", path: "Tools/llamactl", swiftSettings: settings),
        .testTarget(
            name: "LlamaControlTests", path: ".",
            exclude: ["Resources", "Sources/App/LlamaControlApp.swift", "Sources/Views", "Tools", "project.yml", "Llama Control.xcodeproj"],
            sources: ["Sources/Model", "Sources/Services", "Sources/App", "Tests"],
            swiftSettings: settings),
    ]
)
