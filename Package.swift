// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CallScribe",
    platforms: [.macOS("14.4")],
    products: [
        .executable(name: "CallScribe", targets: ["CallScribe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "CallScribe",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "Sources/CallScribe"
        ),
    ]
)
