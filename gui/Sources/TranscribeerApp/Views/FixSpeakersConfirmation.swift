import SwiftUI
import TranscribeerCore
import TranscribeerSessions

/// Words of "Fix Speakers". Pure, so the wording is tested without a window.
enum SpeakerFixText {
    static let noTranscript = SpeakerFix.Unavailable.noTranscript.reason
    /// Second line of the menu item when it can run.
    static let menuSubtitle = "Free, runs on this Mac"

    static func title(name: String) -> String {
        "Fix the speakers of “\(name)”?"
    }

    /// One sentence for what it does, then cost, place, risk and time.
    static func message(plan: SpeakerFix.Plan, audioSeconds: Double?) -> String {
        let what = switch plan {
        case .segments:
            "Transcribeer listens to the microphone recording again and labels the saved segments "
                + "with the current speaker rules."
        case .lines:
            "Transcribeer listens to the microphone recording again and splits the transcript lines "
                + "where the voice changes."
        }
        var parts = [what, "It is free and runs on this Mac: nothing is sent anywhere."]
        if case .lines = plan {
            parts.append("This meeting was transcribed before the segments were saved, so a few words "
                + "near a change of speaker can go to the wrong person.")
        }
        parts.append("It takes \(duration(audioSeconds: audioSeconds)).")
        parts.append("Restore Previous brings the current transcript back.")
        return parts.joined(separator: " ")
    }

    /// About how long the speaker separation takes on this Mac. Measured on
    /// an Apple Silicon Mac: about 10 seconds to start, then about 0.6
    /// seconds for each minute of audio (31 seconds for 58 minutes).
    static func duration(audioSeconds: Double?) -> String {
        guard let audioSeconds, audioSeconds > 0 else { return "about a minute for each hour of recording" }
        let seconds = 10 + audioSeconds / 60 * 0.6
        if seconds < 60 { return "less than a minute" }
        let minutes = Int((seconds / 60).rounded(.up))
        return "about \(minutes) minutes"
    }

    /// Why "Fix Speakers…" is off for the open session, or `nil`.
    @MainActor
    static func unavailable(runner: PipelineRunner, session: URL, detail: SessionDetail) -> String? {
        if runner.isProcessing(session) || runner.queuePosition(of: session) != nil {
            return "Wait until the current job of this meeting ends."
        }
        return detail.speakerFixUnavailable?.reason
    }

    /// Status line after the job.
    static func done(_ result: PipelineRunner.CLIResult) -> String {
        if result.ok { return "Speakers fixed." }
        if result.error == PipelineRunner.cancelledError { return "Fix Speakers stopped. The transcript is unchanged." }
        return "Fix Speakers failed: \(result.error)"
    }
}

/// A "Fix Speakers" request waiting for the user's answer.
struct PendingSpeakerFix: Identifiable {
    let session: URL
    let name: String
    let plan: Result<SpeakerFix.Plan, SpeakerFix.Unavailable>
    let audioSeconds: Double?

    var id: String { session.path }

    @MainActor
    static func make(session: URL, name: String, otherLabel: String) -> Self {
        Self(
            session: session,
            name: name,
            plan: SessionManager.speakerFixPlan(session, otherLabel: otherLabel),
            audioSeconds: SourceAudioFiles.preferredURL(in: session, source: .mic)
                .flatMap(SessionFiles.audioDurationSeconds(of:)),
        )
    }

    @MainActor
    static func make(_ session: Session, config: AppConfig) -> Self {
        make(session: session.path, name: session.name, otherLabel: config.audio.otherLabel)
    }

    var title: String {
        switch plan {
        case .success: SpeakerFixText.title(name: name)
        case .failure: "Fix Speakers is not available"
        }
    }

    var message: String {
        switch plan {
        case let .success(plan): SpeakerFixText.message(plan: plan, audioSeconds: audioSeconds)
        case let .failure(reason): reason.reason
        }
    }
}

/// The question before "Fix Speakers" runs, for the transcript menu and
/// the session list. An unavailable fix says why instead.
struct FixSpeakersConfirmation: ViewModifier {
    @Binding var pending: PendingSpeakerFix?
    let runner: PipelineRunner
    let config: AppConfig
    /// Called when the job ends, with its session and a status line.
    let onDone: (URL, String) -> Void

    func body(content: Content) -> some View {
        content.alert(
            pending?.title ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending,
        ) { request in
            if case .success = request.plan {
                Button("Fix Speakers") { run(request.session) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { request in
            Text(request.message)
        }
    }

    private func run(_ session: URL) {
        Task {
            let result = await runner.fixSpeakers(session, config: config)
            onDone(session, SpeakerFixText.done(result))
        }
    }
}
