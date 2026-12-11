// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoiceAssistant",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .executable(
            name: "VoiceAssistant",
            targets: ["VoiceAssistant"]
        ),
        .library(
            name: "VoiceAssistantLibrary",
            targets: ["VoiceAssistantLibrary"]
        )
    ],
    dependencies: [
        // Add any dependencies here
    ],
    targets: [
        .target(
            name: "VoiceAssistant",
            dependencies: ["VoiceAssistantLibrary"],
            path: "Sources/App"
        ),
        .target(
            name: "VoiceAssistantLibrary",
            path: "Sources/Library"
        ),
        .testTarget(
            name: "VoiceAssistantTests",
            dependencies: ["VoiceAssistant"]
        )
    ]
)