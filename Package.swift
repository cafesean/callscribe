// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CallScribe",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "CallScribe", targets: ["CallScribe"]),
    ],
    targets: [
        // transcribe.cpp (MIT, ggml-based speech to text), the engine Handy uses.
        // scripts/fetch-transcribe.sh downloads v0.6.0 and checks its sha256.
        .binaryTarget(name: "CTranscribe", path: "Vendor/TranscribeCpp.xcframework"),
        .executableTarget(
            name: "CallScribe",
            dependencies: ["CTranscribe"],
            path: "Sources/CallScribe"
        ),
        .testTarget(
            name: "CallScribeTests",
            dependencies: ["CallScribe"],
            path: "Tests/CallScribeTests"
        ),
    ]
)
