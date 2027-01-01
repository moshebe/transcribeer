import Foundation
import os.log

/// Generates the one-sentence sidebar description for a session.
///
/// Runs as a best-effort follow-up after the main summary stream finishes, so
/// the History sidebar can show what a meeting was about instead of the
/// `# Meeting Summary` heading. Failures are logged but never propagated —
/// the summary itself is the canonical artifact and we don't want a flaky
/// extra LLM call to mark the whole pipeline failed. The caller commits the
/// description together with the summary, so a description from an older
/// summary never stays next to a new one.
enum SessionDescriptionWriter {
    private static let logger = Logger(subsystem: "com.transcribeer", category: "description")

    /// The description of `summary`, or `nil` when it comes back empty or the
    /// call fails. Throws only `CancellationError`, so a cancelled run stops
    /// before it commits anything.
    static func generate(summary: String, config: AppConfig) async throws -> String? {
        do {
            let description = try await SummarizationService.generateDescription(
                summary: summary,
                backend: config.llmBackend,
                model: config.llmModel,
                ollamaHost: config.ollamaHost,
            )
            try Task.checkCancellation()
            return description.isEmpty ? nil : description
        } catch {
            // A cancelled URLSession request surfaces as `URLError.cancelled`.
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            logger.warning(
                "description generation failed: \(error.localizedDescription, privacy: .private)",
            )
            return nil
        }
    }
}
