// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "OpenScepter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "OpenScepterCore",
            targets: ["OpenScepterCore"]
        ),
        .executable(name: "openscepter-hook", targets: ["openscepter-hook"]),
        .executable(
            name: "OpenScepter",
            targets: ["OpenScepter"]
        )
    ],
    targets: [
        .target(
            name: "OpenScepterCore",
            path: "Sources/OpenScepterCore",
            resources: [.copy("ASR/QwenRuntime")],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedLibrary("compression"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Speech"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(name: "openscepter-hook"),
        .executableTarget(
            name: "OpenScepter",
            dependencies: ["OpenScepterCore"],
            path: "Sources/OpenScepter",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("WebKit")
            ]
        ),
        .testTarget(
            name: "OpenScepterTests",
            dependencies: ["OpenScepterCore", "OpenScepter"],
            path: "Tests/OpenScepterTests"
        )
    ]
)
