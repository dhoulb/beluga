// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VoiceAssistant",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "Beluga",
            targets: ["Beluga"]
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
        .executableTarget(
            name: "Beluga",
            dependencies: ["VoiceAssistantLibrary"],
            path: "Sources/App"
        ),
        .target(
            name: "VoiceAssistantLibrary",
            path: "Sources/Library"
        ),
        .testTarget(
            name: "VoiceAssistantTests",
            dependencies: ["VoiceAssistantLibrary"]
        )
    ]
)