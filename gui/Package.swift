// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TranscribeerApp",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder.git", from: "0.2.2"),
        // WhisperKit and SpeakerKit ship in the Argmax open-source SDK (renamed from
        // WhisperKit in 1.0). 1.x needs Swift tools 6.2 for its manifest.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.2.0"),
        // Pinned: upstream main now needs Swift tools 6.3. Move the pin when the
        // toolchain moves.
        .package(url: "https://github.com/bensyverson/LLM.git", revision: "ab24edcc514a6f9a55471eb28f2f1f7e77576354"),

        .package(url: "https://github.com/kyle-n/HighlightedTextEditor.git", from: "2.1.0"),
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui.git", from: "2.4.1"),
        .package(url: "https://github.com/facebook/zstd.git", from: "1.5.7"),
        .package(path: "../capture"),
    ],
    targets: [
        // Thin C wrapper for .tar.zst extraction without requiring an external
        // `zstd` binary: libzstd decompresses, system libarchive unpacks the tar.
        .target(
            name: "ZstdExtractor",
            dependencies: [.product(name: "libzstd", package: "zstd")],
            path: "Sources/ZstdExtractor",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("archive"),
            ]
        ),
        // Shared business logic — no GUI coupling
        .target(
            name: "TranscribeerCore",
            dependencies: [
                "TOMLDecoder",
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "SpeakerKit", package: "argmax-oss-swift"),
                .product(name: "LLM", package: "LLM"),
            ],
            path: "Sources/TranscribeerCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Native menubar GUI
        .executableTarget(
            name: "TranscribeerApp",
            dependencies: [
                "TranscribeerCore",
                "ZstdExtractor",
                .product(name: "CaptureCore", package: "capture"),
                .product(name: "HighlightedTextEditor", package: "HighlightedTextEditor"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
            ],
            path: "Sources/TranscribeerApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Speech fixture gate for `make e2e`: real fixtures through the
        // app's transcription code with a small WhisperKit model.
        .executableTarget(
            name: "TranscribeerE2E",
            dependencies: [
                "TranscribeerCore",
                .product(name: "CaptureCore", package: "capture"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ],
            path: "Sources/TranscribeerE2E",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        .testTarget(
            name: "TranscribeerCoreTests",
            dependencies: [
                "TranscribeerCore",
                .product(name: "CaptureCore", package: "capture"),
            ],
            path: "Tests/TranscribeerCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TranscribeerTests",
            dependencies: ["TranscribeerApp", "ZstdExtractor"],
            path: "Tests/TranscribeerTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Fast checks of the e2e gate itself (WER, fixture files). No model.
        .testTarget(
            name: "TranscribeerE2ETests",
            dependencies: ["TranscribeerE2E", "TranscribeerCore"],
            path: "Tests/TranscribeerE2ETests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
