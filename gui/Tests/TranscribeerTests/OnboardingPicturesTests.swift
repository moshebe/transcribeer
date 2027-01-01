import AppKit
import Foundation
import SwiftUI
import Testing
import enum TranscribeerCore.ModelManifest
@testable import TranscribeerApp

/// Draws every setup step to PNG files for a visual check, with fakes: no
/// download, no prompt, no capture. Off unless `ONBOARDING_PICTURES_DIR` is set:
///
///     ONBOARDING_PICTURES_DIR=/tmp/pictures swift test --filter OnboardingPicturesTests
@MainActor
@Suite(.enabled(if: onboardingPicturesDirectory != nil))
struct OnboardingPicturesTests {
    /// One picture: a step and the state of the fakes.
    struct Scene {
        let name: String
        let step: OnboardingStep
        var languages: Set<String> = ["en", "he"]
        var permissions: [PermissionKind: PermissionStatus] = [:]
        var detection = SummaryDetection(readyTools: [.claude], ollamaModels: ["llama3"])
        var choice: SummaryChoice?
        var rightToLeft = false
    }

    static let scenes = [
        Scene(name: "1-welcome", step: .welcome),
        Scene(name: "2-languages", step: .languages),
        Scene(name: "3-models", step: .models),
        Scene(name: "4-permissions", step: .permissions, permissions: [.microphone: .granted]),
        Scene(
            name: "4-permissions-refused",
            step: .permissions,
            permissions: [.microphone: .granted, .systemAudio: .denied]
        ),
        Scene(name: "5-summaries", step: .summaries),
        Scene(name: "5-summaries-api-key", step: .summaries, detection: .nothing, choice: .apiKey),
        Scene(
            name: "6-test",
            step: .test,
            permissions: [.microphone: .granted, .systemAudio: .granted]
        ),
        Scene(
            name: "6-test-refused",
            step: .test,
            languages: ["he"],
            permissions: [.microphone: .granted, .systemAudio: .denied]
        ),
        Scene(name: "2-languages-rtl", step: .languages, rightToLeft: true),
    ]

    @Test("Draw the setup steps")
    func drawSteps() async throws {
        let output = try #require(onboardingPicturesDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for scene in Self.scenes {
                let file = output.appendingPathComponent("\(scene.name)-\(suffix).png")
                try await draw(scene, appearance: appearance, file: file)
            }
        }
    }

    private func draw(_ scene: Scene, appearance: NSAppearance.Name, file: URL) async throws {
        let suite = "onboarding-pictures-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let state = OnboardingState(defaults: defaults)
        state.step = scene.step
        state.selectedLanguages = scene.languages

        let models = FakeModelInstaller()
        models.progressByID[ModelManifest.hebrewTurbo.id] = 0.45
        let sound = FakeSoundLevels()
        let permissions = FakePermissions(scene.permissions)
        var config = AppConfig()
        config.language = OnboardingPlan.configLanguage(for: scene.languages)
        if scene.step == .test {
            config.llmBackend = "claude_subscription"
            if scene.permissions[.systemAudio] == .denied {
                sound.levelsOnStart = (0.5, 0)
                sound.meetingProblem = "Meeting audio is not allowed. Go back one step to turn it on."
            }
        }
        let services = makeFakeServices(
            models: models,
            permissions: permissions,
            detection: scene.detection,
            sound: sound
        )
        let summaries = OnboardingSummariesModel()
        if let choice = scene.choice {
            await summaries.detect(services: services, config: config) { _ in choice }
        }
        // Hebrew only starts its download at once; the fake keeps it at 45%.
        let root = OnboardingSheet(
            state: state,
            config: .constant(config),
            services: services,
            summaries: summaries,
            saveConfig: { _ in },
            startRecording: {}
        )
        .environment(\.layoutDirection, scene.rightToLeft ? .rightToLeft : .leftToRight)
        try await render(root, appearance: appearance, file: file)
        defaults.removePersistentDomain(forName: suite)
    }

    private func render(_ root: some View, appearance: NSAppearance.Name, file: URL) async throws {
        let size = CGSize(width: OnboardingSheet.width, height: OnboardingSheet.height)
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false,
        )
        window.title = "Setup"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: root)
        window.setContentSize(size)
        window.orderFrontRegardless()
        // Let `.task` and `onAppear` work finish before drawing.
        try await Task.sleep(for: .milliseconds(1200))

        let frameView = try #require(window.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        let bitmap = try #require(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: file)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

private let onboardingPicturesDirectory = ProcessInfo.processInfo.environment["ONBOARDING_PICTURES_DIR"]
    .map { URL(fileURLWithPath: $0) }
