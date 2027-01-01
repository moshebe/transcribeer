import Foundation
import LLM
import Testing
@testable import TranscribeerApp

/// The "Create with AI" flow without a window: the call is a fake.
@MainActor
struct PromptProfileDraftTests {
    /// Records each call and answers with the next reply in the list.
    final class FakeAI {
        var replies: [Result<String, Error>]
        var messages: [String] = []
        /// When set, the call sends this text and then waits until it is stopped.
        var hangAfter: String?

        init(_ replies: [Result<String, Error>] = []) {
            self.replies = replies
        }

        var call: PromptProfileWriter.Call {
            { [self] _, message, onText in
                messages.append(message)
                if let hangAfter {
                    onText(hangAfter)
                    try await Task.sleep(for: .seconds(60))
                }
                let reply = try replies.removeFirst().get()
                for part in reply.split(separator: " ", omittingEmptySubsequences: false) {
                    onText(String(part) + " ")
                }
                return TokenUsage(inputTokens: 100, outputTokens: 50)
            }
        }
    }

    struct Failure: LocalizedError {
        var errorDescription: String? { "The service did not answer." }
    }

    private static let reply = "Name: customer-call\n\nYou summarize customer calls.\n\n"
        + "- **Risks** — what can go wrong."

    private func makeDraft(_ fake: FakeAI, existing: [String] = ["default"]) async -> (PromptProfileDraft, Recorded) {
        let recorded = Recorded()
        var config = AppConfig()
        config.llmBackend = "openai"
        config.llmModel = "sample-model"
        let draft = PromptProfileDraft(
            config: config,
            existing: existing,
            call: fake.call,
            checkLimit: { _ in },
            recordUsage: { usage, _ in recorded.usages.append(usage) },
        )
        await draft.checkService(probe: PromptProfileWriterTests.probe())
        return (draft, recorded)
    }

    final class Recorded {
        var usages: [PipelineUsage] = []
    }

    private func settle(_ draft: PromptProfileDraft) async {
        for _ in 0..<200 where draft.isRunning {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("A first draft fills the name and the text and counts the run")
    func firstDraft() async throws {
        let fake = FakeAI([.success(Self.reply)])
        let (draft, recorded) = await makeDraft(fake)
        #expect(!draft.canWrite)
        draft.description = "Weekly customer call. Risks and next steps."
        #expect(draft.canWrite)
        draft.write()
        await settle(draft)
        #expect(draft.phase == .ready)
        #expect(draft.name == "customer-call")
        #expect(draft.text.hasPrefix("You summarize customer calls."))
        #expect(!draft.text.contains("Name:"))
        #expect(draft.canCreate)
        #expect(recorded.usages.count == 1)
        #expect(recorded.usages.first?.inputTokens == 100)
        #expect(fake.messages.first?.contains("Weekly customer call.") == true)
    }

    @Test("A name the user typed is kept")
    func typedNameKept() async {
        let fake = FakeAI([.success(Self.reply)])
        let (draft, _) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.editName("my-calls")
        draft.write()
        await settle(draft)
        #expect(draft.name == "my-calls")
    }

    @Test("A taken suggested name gets a free one")
    func takenName() async {
        let fake = FakeAI([.success(Self.reply)])
        let (draft, _) = await makeDraft(fake, existing: ["default", "customer-call"])
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        #expect(draft.name == "customer-call-2")
        #expect(draft.nameIssue == nil)
    }

    @Test("A change sends the edited text and Undo Change brings it back")
    func changeAndUndo() async throws {
        let fake = FakeAI([.success(Self.reply), .success("Name: other\n\nShort text.")])
        let (draft, recorded) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        draft.editText("My own edited text.")
        draft.changeRequest = "Shorter"
        draft.requestChange()
        await settle(draft)
        let message = try #require(fake.messages.last)
        #expect(message.contains("My own edited text."))
        #expect(message.contains("Shorter"))
        #expect(draft.text == "Short text.")
        #expect(draft.name == "customer-call", "a change keeps the name")
        #expect(draft.changeRequest.isEmpty)
        #expect(recorded.usages.count == 2)

        draft.undoChange()
        #expect(draft.text == "My own edited text.")
        #expect(draft.textBeforeChange == nil)
    }

    @Test("Stop ends the first call and keeps the description")
    func stopFirstDraft() async {
        let fake = FakeAI()
        fake.hangAfter = "Name: x\n\nPartial"
        let (draft, recorded) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        for _ in 0..<200 where draft.liveText.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(draft.liveText == "Partial")
        draft.stop()
        #expect(draft.phase == .describing)
        #expect(draft.description == "Weekly customer call")
        #expect(draft.liveText.isEmpty)
        #expect(!draft.hasDraft)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(draft.phase == .describing)
        #expect(recorded.usages.isEmpty)
    }

    @Test("Stop during a change keeps the text")
    func stopChange() async {
        let fake = FakeAI([.success(Self.reply)])
        let (draft, _) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        let before = draft.text
        fake.hangAfter = "Name: x\n\nNew"
        draft.changeRequest = "Add budget"
        draft.requestChange()
        #expect(draft.isRunning)
        draft.stop()
        #expect(draft.phase == .ready)
        #expect(draft.text == before)
        #expect(draft.textBeforeChange == nil)
    }

    @Test("A failure shows the reason, keeps the description, and Try Again runs again")
    func failureAndTryAgain() async {
        let fake = FakeAI([.failure(Failure()), .success(Self.reply)])
        let (draft, recorded) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        #expect(draft.phase == .failed(.write, "The service did not answer."))
        #expect(draft.description == "Weekly customer call")
        #expect(recorded.usages.isEmpty)
        draft.tryAgain()
        await settle(draft)
        #expect(draft.phase == .ready)
        #expect(draft.name == "customer-call")
    }

    @Test("An empty reply is an error, and the paid call still counts")
    func emptyReply() async {
        let fake = FakeAI([.success("  ")])
        let (draft, recorded) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        #expect(draft.errorMessage == PromptProfileWriter.WriterError.emptyReply.errorDescription)
        #expect(recorded.usages.count == 1)
    }

    @Test("A run over the monthly limit that the user skips sends nothing")
    func limitSkipped() async {
        let fake = FakeAI([.success(Self.reply)])
        let draft = PromptProfileDraft(
            config: AppConfig(),
            existing: [],
            call: fake.call,
            checkLimit: { _ in throw UsageLimitError.skipped },
            recordUsage: { _, _ in },
        )
        await draft.checkService(probe: PromptProfileWriterTests.probe())
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        #expect(fake.messages.isEmpty)
        #expect(draft.errorMessage?.contains("over your limit") == true)
    }

    @Test("Nothing is on disk before Create")
    func nothingOnDiskBeforeCreate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ai-profile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = PromptProfileEditor(directory: directory, saveDelay: .seconds(60), usesTrash: false)
        editor.reload()
        let fake = FakeAI([.success(Self.reply)])
        let (draft, _) = await makeDraft(fake, existing: editor.profiles)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        draft.editText("Edited before create.")
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        try draft.create(using: editor.create)
        #expect(PromptProfileManager.readContent(name: "customer-call", in: directory) == "Edited before create.")
        #expect(editor.selection == "customer-call")
    }

    @Test("A service that is not ready can't write")
    func serviceNotReady() async {
        let fake = FakeAI([.success(Self.reply)])
        var config = AppConfig()
        config.llmBackend = "openai"
        config.llmModel = "sample-model"
        let draft = PromptProfileDraft(config: config, existing: [], call: fake.call, checkLimit: { _ in })
        await draft.checkService(probe: PromptProfileWriterTests.probe(key: false))
        draft.description = "Weekly customer call"
        #expect(draft.readiness != .ready)
        #expect(!draft.canWrite)
        draft.write()
        #expect(fake.messages.isEmpty)
        #expect(draft.phase == .describing)
    }

    @Test("A bad status from the service gives a readable reason")
    func httpErrorText() async {
        let fake = FakeAI([.failure(LLM.OpenAICompatibleAPI.OpenAIError.badResponseCode(400))])
        let (draft, _) = await makeDraft(fake)
        draft.description = "Weekly customer call"
        draft.write()
        await settle(draft)
        #expect(draft.errorMessage?.hasPrefix("The summary service answered with an error (HTTP 400).") == true)
    }
}
