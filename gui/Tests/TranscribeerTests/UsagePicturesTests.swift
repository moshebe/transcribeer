import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TranscribeerApp

/// Draws Settings → Usage with sample data to PNG files for a visual check.
/// Off unless `USAGE_PICTURES_DIR` is set:
///
///     USAGE_PICTURES_DIR=/tmp/pictures swift test --filter UsagePicturesTests
@MainActor
@Suite(.enabled(if: usagePicturesDirectory != nil))
struct UsagePicturesTests {
    @Test("Draw the Usage page")
    func drawPages() async throws {
        let output = try #require(usagePicturesDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let sample = Self.sampleReport()
        let empty = UsageReport.build(ledger: .empty, sessions: [])
        var limitOn = AppConfig()
        limitOn.usage = .init(monthlyLimitEnabled: true, monthlyLimitUSD: 5)

        let tall = CGSize(width: 900, height: 1500)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let window = SettingsWindow.defaultSize
            try await draw(sample, limitOn, window, appearance, output.appendingPathComponent("usage-\(suffix).png"))
            try await draw(sample, limitOn, tall, appearance, output.appendingPathComponent("usage-full-\(suffix).png"))
            let emptyFile = output.appendingPathComponent("usage-empty-\(suffix).png")
            try await draw(empty, AppConfig(), window, appearance, emptyFile)
        }
        // The limit box, under and over the limit.
        var over = limitOn
        over.usage.monthlyLimitUSD = 1.5
        for (name, config) in [("under", limitOn), ("over", over)] {
            let view = Form {
                UsageLimitSection(config: .constant(config), save: {}, spent: sample.current.estimatedCost)
            }
            .formStyle(.grouped)
            .frame(width: 700, height: 300)
            let file = output.appendingPathComponent("usage-limit-\(name)-light.png")
            try await drawPlain(AnyView(view), file: file)
        }
        let hebrewFile = output.appendingPathComponent("usage-full-hebrew-light.png")
        try await draw(sample, limitOn, tall, .aqua, hebrewFile, hebrew: true)
    }

    /// Neutral sample usage: cloud and local transcription, API and
    /// subscription summaries, for the last 12 months.
    static func sampleReport() -> UsageReport {
        let now = Date()
        let current = UsageMonth(now)
        var records: [UsageRecord] = []
        for back in 0..<12 {
            let month = current.minus(back)
            let meetings = [14, 18, 11, 20, 16, 9, 22, 17, 13, 19, 8, 12][back]
            for index in 0..<meetings {
                let seconds = Double(1500 + (index * 397) % 2400)
                let cloud = index.isMultiple(of: 3) && back < 8
                records.append(UsageRecord(
                    month: month,
                    stage: .transcription,
                    backend: cloud ? "openai" : (index % 5 == 1 ? "gemini_subscription" : "whisperkit"),
                    model: cloud ? "gpt-4o-transcribe" : "openai_whisper-large-v3_turbo",
                    audioSeconds: seconds,
                    costUSD: cloud ? seconds / 60 * 0.006 : 0,
                    isNewMeeting: true,
                ))
                let paidSummary = index.isMultiple(of: 2)
                records.append(UsageRecord(
                    month: month,
                    stage: .summary,
                    backend: paidSummary ? "anthropic" : (index % 3 == 1 ? "ollama" : "claude_subscription"),
                    model: paidSummary ? "claude-sonnet-4-5" : "default",
                    inputTokens: 9000 + index * 120,
                    outputTokens: 700,
                    costUSD: paidSummary ? 0.0375 : 0,
                ))
            }
        }
        records.append(UsageRecord(
            month: current,
            stage: .summary,
            backend: "openai",
            model: "preview-model",
            inputTokens: 8000,
            outputTokens: 600,
        ))
        let started = Calendar.current.date(byAdding: .month, value: -3, to: now)
        return UsageReport.build(ledger: .init(startedAt: started, records: records), sessions: [], now: now)
    }

    private func drawPlain(_ view: AnyView, file: URL) async throws {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: CGSize(width: 700, height: 300)),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = hosting
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(800))
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func draw(
        _ report: UsageReport,
        _ config: AppConfig,
        _ size: CGSize,
        _ appearance: NSAppearance.Name,
        _ file: URL,
        hebrew: Bool = false,
    ) async throws {
        let root = HStack(spacing: 0) {
            SettingsSidebar(selection: .constant(.usage))
                .frame(width: SettingsView.sidebarWidth)
            Divider()
            SettingsPageView(page: .usage) {
                UsageSettingsView(config: .constant(config), save: {}, fixedReport: report)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(SettingsRouter.shared)
        .environment(\.locale, Locale(identifier: hebrew ? "he_IL" : "en_US"))
        .environment(\.layoutDirection, hebrew ? .rightToLeft : .leftToRight)
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = NSHostingView(rootView: root)
        window.setContentSize(size)
        window.orderFrontRegardless()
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

private let usagePicturesDirectory = ProcessInfo.processInfo.environment["USAGE_PICTURES_DIR"]
    .map { URL(fileURLWithPath: $0) }
