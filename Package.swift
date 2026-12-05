// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoiceInputNext",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .library(name: "VoiceInputNextCore", targets: ["VoiceInputNextCore"]),
        .executable(name: "VoiceInputNext", targets: ["VoiceInputNext"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "VoiceInputNextCore",
            path: "Sources/VoiceInputNextCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Speech"),
            ]
        ),
        .executableTarget(
            name: "VoiceInputNext",
            dependencies: ["VoiceInputNextCore"],
            path: "Sources/VoiceInputNext",
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("Carbon"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
            ]
        ),
        .testTarget(
            name: "VoiceInputNextTests",
            dependencies: ["VoiceInputNextCore"],
            path: "Tests/VoiceInputNextTests"
        ),
    ]
)
