// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CallScribe",
    platforms: [.macOS("14.4"), .iOS(.v17)],
    products: [
        .executable(name: "CallScribe", targets: ["CallScribe"]),
        // Shared by the Mac app, the iPhone app and the iPhone keyboard: model catalog and store,
        // history, keyboard link. No speech engine in it, so the keyboard (about 70 MB) can link it.
        .library(name: "CallScribeKit", targets: ["CallScribeKit"]),
        // The transcribe.cpp wrapper. Linked by apps only, never by the keyboard.
        .library(name: "CallScribeEngine", targets: ["CallScribeEngine"]),
    ],
    targets: [
        // transcribe.cpp (MIT, ggml-based speech to text), the engine Handy uses.
        // scripts/fetch-transcribe.sh downloads v0.6.0 and checks its sha256.
        .binaryTarget(name: "CTranscribe", path: "Vendor/TranscribeCpp.xcframework"),
        .executableTarget(
            name: "CallScribe",
            dependencies: ["CallScribeKit", "CTranscribe"],
            path: "Sources/CallScribe"
        ),
        .target(name: "CallScribeKit", path: "Sources/CallScribeKit"),
        .target(
            name: "CallScribeEngine",
            dependencies: ["CallScribeKit", "CTranscribe"],
            path: "Sources/CallScribeEngine"
        ),
        .testTarget(
            name: "CallScribeTests",
            dependencies: ["CallScribe"],
            path: "Tests/CallScribeTests"
        ),
        .testTarget(
            name: "CallScribeKitTests",
            dependencies: ["CallScribeKit", "CallScribeEngine"],
            path: "Tests/CallScribeKitTests",
            resources: [.copy("Resources")]
        ),
    ]
)
