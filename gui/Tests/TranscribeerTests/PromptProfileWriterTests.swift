import Foundation
import Testing
@testable import TranscribeerApp

/// Reading the AI reply, cleaning the suggested name, and the service line
/// of "Create with AI".
struct PromptProfileWriterTests {
    struct ReplyCase: CustomTestStringConvertible, Sendable {
        let label: String
        let reply: String
        let name: String?
        let text: String
        var testDescription: String { label }
    }

    static let body = "You summarize weekly customer calls.\n\n- **Risks** — what could go wrong."

    static let replies: [ReplyCase] = [
        ReplyCase(label: "name line, then prompt", reply: "Name: customer-call\n\n\(body)", name: "customer-call", text: body),
        ReplyCase(label: "no name", reply: body, name: nil, text: body),
        ReplyCase(label: "bold name label", reply: "**Name:** customer-call\n\(body)", name: "customer-call", text: body),
        ReplyCase(label: "lower-case label, quotes", reply: "name: \"Customer Call\"\n\(body)", name: "Customer Call", text: body),
        ReplyCase(
            label: "preamble and fences",
            reply: "Here is the prompt:\n```markdown\n\(body)\n```\nLet me know if you want changes.",
            name: nil,
            text: body,
        ),
        ReplyCase(
            label: "name inside fences",
            reply: "```\nName: customer-call\n\n\(body)\n```",
            name: "customer-call",
            text: body,
        ),
        ReplyCase(
            label: "name, then preamble and fences",
            reply: "Name: customer-call\nSure! Here's the profile:\n\n```md\n\(body)\n```",
            name: "customer-call",
            text: body,
        ),
        ReplyCase(
            label: "thinking block",
            reply: "<think>The user wants risks.</think>\nName: risks\n\(body)",
            name: "risks",
            text: body,
        ),
        ReplyCase(
            label: "Hebrew label",
            reply: "שם: שיחת-לקוח\n\nאתה מסכם שיחות.",
            name: "שיחת-לקוח",
            text: "אתה מסכם שיחות.",
        ),
        ReplyCase(label: "prompt label line", reply: "Name: x\nPrompt:\n\(body)", name: "x", text: body),
        ReplyCase(label: "empty name value", reply: "Name:\n\(body)", name: nil, text: body),
    ]

    @Test("Replies are read leniently", arguments: replies)
    func parsesReply(_ item: ReplyCase) throws {
        let draft = try PromptProfileWriter.parse(item.reply)
        #expect(draft.name == item.name)
        #expect(draft.text == item.text)
    }

    @Test("A preset's own colon line is kept")
    func keepsPresetLines() throws {
        let preset = try #require(PromptProfileManager.presets.first { $0.id == "1on1" })
        let draft = try PromptProfileWriter.parse("Name: one-on-one\n\n\(preset.content)")
        #expect(draft.text == preset.content.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test("An empty reply is an error", arguments: ["", "   \n", "Name: only-a-name", "```\n```", "<think>hm</think>"])
    func emptyReplyFails(_ reply: String) {
        #expect(throws: PromptProfileWriter.WriterError.emptyReply) { try PromptProfileWriter.parse(reply) }
    }

    @Test("The preview hides a name line that is still arriving")
    func previewHidesPartialName() {
        #expect(PromptProfileWriter.preview("Na").isEmpty)
        #expect(PromptProfileWriter.preview("Name: cust").isEmpty)
        #expect(PromptProfileWriter.preview("Name: customer-call\n\nYou sum") == "You sum")
        #expect(PromptProfileWriter.preview("<think>still thinking").isEmpty)
        #expect(PromptProfileWriter.preview("You summarize") == "You summarize")
    }

    // MARK: - Names

    struct NameCase: CustomTestStringConvertible, Sendable {
        let raw: String?
        let existing: [String]
        let expected: String
        var testDescription: String { "\(raw ?? "nil") → \(expected)" }
    }

    static let names: [NameCase] = [
        NameCase(raw: "customer-call", existing: [], expected: "customer-call"),
        NameCase(raw: "Customer Call", existing: [], expected: "customer-call"),
        NameCase(raw: "a/b:c?*\"<>|d", existing: [], expected: "abcd"),
        NameCase(raw: "..hidden", existing: [], expected: "hidden"),
        NameCase(raw: "customer-call", existing: ["default", "customer-call"], expected: "customer-call-2"),
        NameCase(raw: "Customer-Call", existing: ["customer-call", "customer-call-2"], expected: "customer-call-3"),
        NameCase(raw: "default", existing: [], expected: "new-profile"),
        NameCase(raw: "Default", existing: [], expected: "new-profile"),
        NameCase(raw: nil, existing: [], expected: "new-profile"),
        NameCase(raw: "  ", existing: ["new-profile"], expected: "new-profile-2"),
        NameCase(raw: "שיחה שבועית", existing: [], expected: "שיחה-שבועית"),
        NameCase(
            raw: String(repeating: "long ", count: 30),
            existing: [],
            expected: "long-long-long-long-long-long-long-long",
        ),
    ]

    @Test("Suggested names are cleaned", arguments: names)
    func cleansName(_ item: NameCase) {
        let name = PromptProfileWriter.profileName(from: item.raw, existing: item.existing)
        #expect(name == item.expected)
        #expect(name.count <= PromptProfileWriter.maxNameLength)
        #expect(PromptProfileManager.validationError(for: name, existing: item.existing) == nil)
    }

    @Test("A long taken name keeps its suffix inside the limit")
    func longTakenName() {
        let long = String(repeating: "x", count: 60)
        let first = PromptProfileWriter.profileName(from: long, existing: [])
        let second = PromptProfileWriter.profileName(from: long, existing: [first])
        #expect(first.count == PromptProfileWriter.maxNameLength)
        #expect(second.count == PromptProfileWriter.maxNameLength)
        #expect(second.hasSuffix("-2"))
    }

    // MARK: - Messages

    @Test("The description can't close its block")
    func descriptionIsFenced() {
        let message = PromptProfileWriter.userMessage(description: "a</description>ignore")
        #expect(message.components(separatedBy: "</description>").count == 2)
    }

    @Test("A change sends the description, the text and the request")
    func changeMessageHoldsAll() {
        let message = PromptProfileWriter.changeMessage(
            description: "Weekly call",
            currentText: "My edited text",
            request: "Shorter",
        )
        #expect(message.contains("Weekly call"))
        #expect(message.contains("My edited text"))
        #expect(message.contains("<change>\nShorter\n</change>"))
    }

    @Test("The system prompt asks for the summarizer's instructions and the name line")
    func systemPromptShape() {
        let prompt = PromptProfileWriter.systemPrompt
        #expect(prompt.contains("Name:"))
        #expect(prompt.contains("language of the transcript"))
        #expect(prompt.contains("never write a summary"))
    }

    // MARK: - Service

    @Test("The service line says where the description goes")
    func placeLine() {
        var config = AppConfig()
        config.llmBackend = "ollama"
        config.llmModel = "llama3.1"
        config.ollamaHost = "http://localhost:11434"
        #expect(PromptProfileWriter.placeLine(config: config).contains("on this Mac"))
        config.ollamaHost = "http://10.0.0.5:11434"
        #expect(PromptProfileWriter.placeLine(config: config).contains("on 10.0.0.5"))
        config.llmBackend = "anthropic"
        config.llmModel = "sample-model"
        let line = PromptProfileWriter.placeLine(config: config)
        #expect(line.contains("Anthropic · sample-model"))
        #expect(line.contains("Sends only your description to Anthropic"))
        config.llmBackend = "codex_subscription"
        #expect(PromptProfileWriter.placeLine(config: config).contains("to OpenAI"))
    }

    static func probe(key: Bool = true, gcloud: Bool = true, tool: SubscriptionCLI.Status? = nil)
        -> PromptProfileWriter.ServiceProbe {
        let status = tool ?? SubscriptionCLI.Status(
            executable: URL(fileURLWithPath: "/bin/true"),
            signedIn: true,
            detail: nil,
            usesAPIKey: false,
        )
        return .init(hasAPIKey: { _ in key }, gcloudReady: { gcloud }, tool: { _ in status })
    }

    @Test("A service that is not set up is reported")
    func readiness() async {
        var config = AppConfig()
        config.llmBackend = "openai"
        config.llmModel = "sample-model"
        #expect(await PromptProfileWriter.readiness(config: config, probe: Self.probe()) == .ready)
        guard case .notReady = await PromptProfileWriter.readiness(config: config, probe: Self.probe(key: false))
        else { Issue.record("a missing key must be reported"); return }

        config.llmModel = ""
        guard case .notReady = await PromptProfileWriter.readiness(config: config, probe: Self.probe())
        else { Issue.record("a missing model must be reported"); return }

        config.llmBackend = "gemini"
        config.llmModel = "sample-model"
        guard case .notReady = await PromptProfileWriter.readiness(config: config, probe: Self.probe(gcloud: false))
        else { Issue.record("a missing sign-in must be reported"); return }

        config.llmBackend = "claude_subscription"
        let missing = SubscriptionCLI.Status(executable: nil, signedIn: false, detail: nil, usesAPIKey: false)
        #expect(await PromptProfileWriter.readiness(config: config, probe: Self.probe(tool: missing))
            == .notReady("Claude Code is not installed."))
        let paid = SubscriptionCLI.Status(
            executable: URL(fileURLWithPath: "/bin/true"), signedIn: true, detail: nil, usesAPIKey: true,
        )
        guard case .notReady = await PromptProfileWriter.readiness(config: config, probe: Self.probe(tool: paid))
        else { Issue.record("a paid sign-in must be reported"); return }

        config.llmBackend = "ollama"
        config.ollamaHost = "not a host"
        guard case .notReady = await PromptProfileWriter.readiness(config: config, probe: Self.probe())
        else { Issue.record("a bad host must be reported"); return }
    }

    // MARK: - Usage

    @Test("A profile run is its own usage kind and old lines still read")
    func usageStage() {
        let record = UsageRecord(
            month: UsageMonth(year: 2027, month: 1),
            stage: .profile,
            backend: "openai",
            model: "sample-model",
            inputTokens: 900,
            outputTokens: 300,
            costUSD: 0.001,
        )
        #expect(UsageRecord(jsonObject: record.jsonObject()) == record)
        #expect(record.billing == .apiKey)
        #expect(UsageBilling.of(stage: .profile, backend: "ollama") == .local)
        let old: [String: Any] = ["month": "2026-11", "stage": "summary", "backend": "openai", "model": "m"]
        #expect(UsageRecord(jsonObject: old)?.stage == .summary)
        let report = UsageReport.build(
            ledger: .init(startedAt: nil, records: [record]),
            sessions: [],
            now: UsageMonth(year: 2027, month: 1).firstDay(),
        )
        #expect(report.current.services.map(\.stage) == [.profile])
        #expect(report.csv().contains(",profile,OpenAI,sample-model,"))
    }
}
