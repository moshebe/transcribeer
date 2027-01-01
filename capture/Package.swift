// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "capture",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CaptureCore", targets: ["CaptureCore"]),
    ],
    targets: [
        // Objective-C, so an NSException from AVAudioEngine can be caught.
        // A static part of CaptureCore: no new file in the app bundle.
        .target(
            name: "CaptureObjC",
            path: "Sources/CaptureObjC"
        ),
        .target(
            name: "CaptureCore",
            dependencies: ["CaptureObjC"],
            path: "Sources/CaptureCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        .testTarget(
            name: "captureCoreTests",
            dependencies: ["CaptureCore"],
            path: "Tests/captureCoreTests"
        ),
    ]
)
