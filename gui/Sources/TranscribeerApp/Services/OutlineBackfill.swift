import Foundation
import TranscribeerSessions

/// Which older sessions need an outline, and what making them costs. The
/// Settings button shows this before anything is queued.
enum OutlineBackfill {
    /// One session that needs an outline.
    struct Candidate: Equatable, Sendable {
        let folder: URL
        /// Estimated input tokens of its transcript.
        let transcriptTokens: Int
    }

    /// What making outlines for `count` sessions costs, before it starts.
    struct Estimate: Equatable, Sendable {
        let count: Int
        let inputTokens: Int
        let outputTokens: Int
    }

    /// Output tokens for one outline (the plan measured 500 to 1,000).
    static let outputTokensPerOutline = 800
    /// Input tokens of the prompt and the context around the transcript.
    static let promptTokens = 600

    /// Sessions with a transcript and no outline, or an outline for an
    /// older transcript, newest first. An outline the user edited is never a
    /// candidate: it is the user's, also when the transcript changed (the
    /// session page offers "Make a New Outline…" for it). Reads every
    /// transcript, so call it off the main thread.
    static func candidates(sessionsDir: String) -> [Candidate] {
        let root = URL(fileURLWithPath: (sessionsDir as NSString).expandingTildeInPath)
        let store = SessionStore(root: root)
        return store.list().compactMap { record in
            let outline = store.outline(of: record)
            guard record.hasTranscript, outline?.status != .fresh, outline?.outline.isEdited != true,
                  let transcript = store.transcript(of: record),
                  !TranscriptParser.parse(transcript).isEmpty
            else { return nil }
            return Candidate(folder: record.folder, transcriptTokens: estimatedTokens(transcript))
        }
    }

    static func estimate(_ candidates: [Candidate]) -> Estimate {
        Estimate(
            count: candidates.count,
            inputTokens: candidates.reduce(0) { $0 + $1.transcriptTokens + promptTokens },
            outputTokens: candidates.count * outputTokensPerOutline,
        )
    }

    /// A rough token count: about 4 characters for one token of English,
    /// and about 2 for Hebrew and other scripts, which need more tokens
    /// for the same talk.
    static func estimatedTokens(_ text: String) -> Int {
        var ascii = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if scalar.isASCII { ascii += 1 } else { other += 1 }
        }
        return (ascii + 3) / 4 + (other + 1) / 2
    }

    // MARK: - Text

    /// The cost line of the confirmation. A subscription uses the plan's
    /// limit and shows no price; Ollama costs nothing.
    @MainActor
    static func costText(_ estimate: Estimate, backend: LLMBackend, model: String) -> String {
        let tokens = "About \(estimate.inputTokens.formatted()) input tokens and "
            + "\(estimate.outputTokens.formatted()) output tokens."
        if backend.subscriptionCLI != nil {
            return tokens + " This uses the limit of your \(QueueText.summaryPlace(backend)) plan. No price is shown."
        }
        if backend == .ollama {
            return tokens + " Ollama runs them with no cost."
        }
        guard let cost = PricingCatalog.summarizationCost(
            backend: backend.rawValue,
            model: model,
            inputTokens: estimate.inputTokens,
            outputTokens: estimate.outputTokens,
        ) else {
            return tokens + " The price of \(model) is not known."
        }
        return tokens + " Estimated cost with \(model): \(priceText(cost))."
    }

    static func priceText(_ cost: Double) -> String {
        cost < 0.01 ? "less than $0.01" : cost.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }
}
