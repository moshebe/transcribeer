import Foundation
import os.log

private let logger = Logger(subsystem: "com.transcribeer", category: "profile-writer")

/// State of "Create with AI" in the New Profile sheet: the description, the
/// call, the draft text and its name. Nothing is written to disk before
/// `create`. Logs never hold the description or the text.
@MainActor
@Observable
final class PromptProfileDraft {
    /// One AI call: the first draft, or a change of the current text.
    enum Step: Equatable {
        case write
        case change(String)
    }

    enum Phase: Equatable {
        /// Step 1: the user types the description.
        case describing
        case running(Step)
        /// Step 2: the text is ready to read, edit and create.
        case ready
        case failed(Step, String)
    }

    let config: AppConfig
    let existing: [String]

    var description = ""
    var changeRequest = ""
    private(set) var phase = Phase.describing
    private(set) var readiness = PromptProfileWriter.Readiness.checking
    private(set) var name = ""
    private(set) var nameEdited = false
    /// The draft, with the user's own edits.
    private(set) var text = ""
    /// The reply so far, while a call runs.
    private(set) var liveText = ""
    /// The text before the last change, for Undo Change.
    private(set) var textBeforeChange: String?
    /// Goes up each time `text` is replaced by the AI, so the text view starts
    /// a new undo history.
    private(set) var textVersion = 0

    @ObservationIgnored private let call: PromptProfileWriter.Call
    @ObservationIgnored private let checkLimit: @MainActor (AppConfig) async throws -> Void
    @ObservationIgnored private let recordUsage: @MainActor (PipelineUsage, AppConfig) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runID = 0

    init(
        config: AppConfig,
        existing: [String],
        call: PromptProfileWriter.Call? = nil,
        checkLimit: (@MainActor (AppConfig) async throws -> Void)? = nil,
        recordUsage: (@MainActor (PipelineUsage, AppConfig) -> Void)? = nil,
    ) {
        self.config = config
        self.existing = existing
        self.call = call ?? PromptProfileWriter.liveCall(config: config)
        self.checkLimit = checkLimit ?? Self.liveLimitCheck
        self.recordUsage = recordUsage ?? Self.liveRecord
    }

    // MARK: - Derived state

    var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Step 2 shows: a draft exists, or a change of it runs or failed.
    var hasDraft: Bool { !text.isEmpty }

    var canWrite: Bool { !trimmedDescription.isEmpty && readiness == .ready && !isRunning }

    var canChange: Bool {
        hasDraft && !isRunning && readiness == .ready
            && !changeRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var nameIssue: String? { PromptProfileManager.validationError(for: trimmedName, existing: existing) }

    var canCreate: Bool {
        hasDraft && !isRunning && !trimmedName.isEmpty && nameIssue == nil
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A draft made by the AI that is not saved: Cancel asks first.
    var hasUnsavedWork: Bool { hasDraft || isRunning }

    var errorMessage: String? {
        if case let .failed(_, message) = phase { return message }
        return nil
    }

    // MARK: - Service

    func checkService(probe: PromptProfileWriter.ServiceProbe = .live) async {
        readiness = .checking
        readiness = await PromptProfileWriter.readiness(config: config, probe: probe)
    }

    // MARK: - Editing

    /// A name the user typed is never replaced by a suggestion.
    func editName(_ newName: String) {
        guard newName != name else { return }
        name = newName
        nameEdited = true
    }

    func editText(_ newText: String) {
        text = newText
    }

    // MARK: - Calls

    func write() {
        guard canWrite else { return }
        run(.write)
    }

    func requestChange() {
        guard canChange else { return }
        run(.change(changeRequest.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func tryAgain() {
        guard case let .failed(step, _) = phase, readiness == .ready else { return }
        if step == .write, trimmedDescription.isEmpty { return }
        run(step)
    }

    /// End the call. The description stays; a stopped change keeps the text.
    func stop() {
        guard case let .running(step) = phase else { return }
        task?.cancel()
        task = nil
        runID += 1
        liveText = ""
        phase = step == .write && !hasDraft ? .describing : .ready
        logger.info("profile writer: stopped")
    }

    func undoChange() {
        guard let previous = textBeforeChange, !isRunning else { return }
        text = previous
        textBeforeChange = nil
        textVersion += 1
    }

    /// Back to step 1 after a failed first draft, to change the description.
    func clearError() {
        guard case let .failed(step, _) = phase else { return }
        phase = step == .write && !hasDraft ? .describing : .ready
    }

    /// Save the profile through `onCreate`. Throws what `onCreate` throws.
    func create(using onCreate: (_ name: String, _ content: String) throws -> Void) throws {
        guard canCreate else { return }
        try onCreate(trimmedName, text)
    }

    /// Stop a running call when the sheet goes away.
    func cancel() {
        task?.cancel()
        task = nil
        runID += 1
    }

    // MARK: - Private

    private func run(_ step: Step) {
        task?.cancel()
        runID += 1
        let id = runID
        let message = switch step {
        case .write:
            PromptProfileWriter.userMessage(description: description)
        case let .change(request):
            PromptProfileWriter.changeMessage(description: description, currentText: text, request: request)
        }
        liveText = ""
        phase = .running(step)
        logger.info("profile writer: start backend=\(self.config.llmBackend, privacy: .public)")
        task = Task { [weak self] in
            await self?.perform(step, message: message, id: id)
        }
    }

    private func perform(_ step: Step, message: String, id: Int) async {
        var reply = ""
        let startedAt = Date()
        do {
            try await checkLimit(config)
            try Task.checkCancellation()
            let usage = try await call(PromptProfileWriter.systemPrompt, message) { [weak self] fragment in
                guard let self, runID == id else { return }
                reply += fragment
                liveText = PromptProfileWriter.preview(reply)
            }
            guard runID == id, !Task.isCancelled else { return }
            // Counted also when the reply can't be used: the call is paid.
            recordUsage(
                SessionUsageRecorder.summarizationUsage(
                    config: config,
                    usage: usage,
                    duration: Date().timeIntervalSince(startedAt),
                ),
                config,
            )
            apply(try PromptProfileWriter.parse(reply), step: step)
        } catch {
            guard runID == id, !Task.isCancelled, !(error is CancellationError) else { return }
            logger.warning("profile writer failed: \(error.localizedDescription, privacy: .private)")
            liveText = ""
            phase = .failed(step, Self.message(for: error))
        }
    }

    private func apply(_ draft: PromptProfileWriter.Draft, step: Step) {
        if case .change = step { textBeforeChange = text }
        // A change keeps the name; a first draft fills it unless the user typed one.
        if step == .write, !nameEdited {
            name = PromptProfileWriter.profileName(from: draft.name, existing: existing)
        }
        text = draft.text
        textVersion += 1
        liveText = ""
        if case .change = step { changeRequest = "" }
        phase = .ready
        logger.info("profile writer: done")
    }

    private static func message(for error: Error) -> String {
        if error as? UsageLimitError == .skipped {
            return "Not sent, because this month's estimated cost is over your limit."
        }
        // The client's own text for a bad status is a type name, not a reason.
        let reason = SummaryRetry.reason(for: error)
        if reason.hasPrefix("HTTP ") {
            return "The summary service answered with an error (\(reason)). "
                + "Check the service and the model in Settings → Summarization."
        }
        if let urlError = error as? URLError {
            return "The summary service can't be reached. \(urlError.localizedDescription)"
        }
        return error.localizedDescription
    }

    // MARK: - Live usage

    private static func liveLimitCheck(_ config: AppConfig) async throws {
        try await UsageLimitGate.shared.check(
            stage: .profile,
            backend: config.llmBackend,
            config: config,
            sessionName: "your profile description",
            isRecording: { false },
        )
    }

    private static func liveRecord(_ usage: PipelineUsage, _ config: AppConfig) {
        UsageStore.record(usage, stage: .profile, isNewMeeting: false)
        guard UsageBilling.of(stage: .profile, backend: usage.backend) == .apiKey,
              config.usage.monthlyLimitEnabled
        else { return }
        Task { await UsageLimitGate.shared.runFinished(stage: .profile, backend: usage.backend, config: config) }
    }
}
