# Transcribeer — Agent Coding Guide

Repo-specific conventions. These layer on top of global defaults; when they conflict, these win.

## Layout

- `gui/` — SwiftUI menubar app (SPM, `TranscribeerApp` target). **Primary code surface.**
  Other `gui/` targets:
  - `TranscribeerCore` — transcription, diarization, audio processing (links WhisperKit)
  - `TranscribeerSessions` — reads session folders (`meta.json`, transcript, summary, participants, `outline.json`)
    and parses `transcript.txt`. `SessionOutline` holds the outline format and the checks on an AI reply.
    Foundation, AVFoundation, CryptoKit and TOMLDecoder only: no SwiftUI, AppKit or WhisperKit. The app
    (`SessionManager`) and the MCP server both use it, so read a session field here, not in a second parser.
  - `TranscribeerMCP` — executable `transcribeer-mcp`: read-only MCP server over stdio (tools `list_meetings`,
    `get_meeting`, `search_meetings`, `list_action_items`). Hand-written JSON-RPC, no MCP SDK. Word search (`match: all`/`any`) is
    `WordSearch.swift` in `TranscribeerSessions`; the phrase search stays as it was. Speaks the legacy `initialize`
    handshake (2024-11-05 … 2025-11-25) and the per-request `_meta` era (2026-07-28, `server/discover`).
    stdout is protocol only; log to stderr. Every id and file read is checked to stay inside the sessions folder.
  - `TranscribeerE2E` — speech fixture gate for `make e2e`
  - `ZstdExtractor` — small C target: unpacks `.tar.zst` model archives with libzstd and libarchive
  - `TinyASR` — binary target `gui/Vendor/TinyASR.xcframework`: the tinyasr Rust library (C API). Not in git;
    `scripts/build-tinyasr.sh` builds it from a pinned commit. Swift code for it is in
    `Sources/TranscribeerCore/TinyASR/`.
- `capture/` — Core Audio process tap + AVAudioEngine audio recorder (CaptureCore library)
- `tests/e2e/` — end-to-end gates run by `make e2e` (speech fixtures; see `tests/e2e/README.md`)
- `obsidian-plugin/` — TS plugin (esbuild, vanilla `main.ts`)
- `docs/`, `assets/`, `test-samples/` — supporting material

Config/state: `~/.transcribeer/` (config.toml, prompts/, models/, sessions/, bin/, log/, usage.jsonl). `usage.jsonl` is the running record of finished runs for Settings → Usage (`UsageLedger`): counts and estimated cost only, never a title or a session id.

## Stack

- macOS 15+, Apple Silicon only
- Swift 6 (tools-version 6.0), `swiftLanguageMode(.v5)` for `gui` target
- `tinyasr` (transcription backend `tinyasr`) is a Rust static library, so a build needs `cargo`
  (`brew install rust`). Run `make tinyasr` once before a bare `swift build` in a new clone; `make` build targets
  and CI run it themselves. The library commit (`scripts/build-tinyasr.sh`) and the model revision and SHA-256
  digests (`TinyASRModelCatalog.swift`) are one pair: a model file made for another library version does not
  load. Change both together and run `make e2e`. The library is built with `panic = "abort"`, so check every
  input in Swift before the call. Models download from Hugging Face into `~/.transcribeer/models/tinyasr/`.
- SPM dependencies: `TOMLDecoder`, `WhisperKit`, `SpeakerKit`, `LLM`, `HighlightedTextEditor`, `MarkdownUI`, `zstd`
- `WhisperKit` and `SpeakerKit` are products of the `argmax-oss-swift` package (1.x; the package was named
  `WhisperKit` before 1.0). Its manifest needs Swift tools 6.2, so Xcode 26 or later. 1.x reads model folders that
  0.18 downloaded (same `models/<owner>/<repo>/<variant>` layout). `ChunkedTranscriber.decodingOptions` pins every
  decoding threshold, so check WhisperKit default changes in the release notes and run `make e2e` on an upgrade.
- `LLM` has no usable release tag, so `gui/Package.swift` locks it to one exact commit (`revision:`), not to the
  `main` branch. Upstream `main` needs Swift tools 6.3 and does not build with the current toolchain. To update
  it, change the commit hash in `Package.swift` after the toolchain moves to Swift 6.3.
- Audio capture: Core Audio process tap (`AudioHardwareCreateProcessTap`) + AVAudioEngine, **not** ScreenCaptureKit/SCStream
- Subscription summaries (`claude_subscription`, `codex_subscription`): `SubscriptionCLIRunner` runs the installed
  `claude` or `codex` tool in non-interactive mode. The tool owns the sign-in; the app never reads or stores its
  token. The child process gets no API-key or provider variable (`SubscriptionCLI.billingVariablePrefixes`), and a
  run does not start when the tool reports a paid sign-in, so a run cannot bill a key. A transcript is untrusted
  text, so both tools run with their tools off (`--tools ""` for Claude Code, `SubscriptionCLI.codexToolFeatures`
  for Codex). Keep it so: a tool with a shell could read a private file into a summary.
  The JSON line formats are parsed in `SubscriptionCLIOutputParser`; check them when either tool has a new major version.
- Cursor summaries (`cursor_subscription`): Cursor Agent does not read standard input, so the transcript is the last
  argument after `--` (up to `SubscriptionCLI.maxArgumentMessageBytes`; macOS allows 1 MB for all arguments). `--mode ask`
  is not read-only: it reads files and runs shell commands. The runner writes `SubscriptionCLI.cursorRules` to
  `.cursor/cli.json` in the empty working folder; it denies `Shell`, `Read`, `Write`, `Delete`, `Mcp` and `WebFetch`, which
  real runs confirmed. A run whose first line has an `apiKeySource` other than `login` is stopped at once.
- Subscription transcription (`gemini_subscription`): `GeminiSubscriptionTranscription` runs the Antigravity CLI (`agy`)
  in print mode once for each chunk, inside `CloudTranscriptionService` (same chunking, retry, progress and merge).
  `agy` is a coding agent and the audio is untrusted, and it has no flag that turns its tools off. So
  `AntigravityCLI.sessionSettings` passes `--settings` rules: default agent mode (not `auto`), deny `command`, `write_file`,
  `read_url`, `execute_url`, `download_url` and `mcp`, and allow `read_file` for the chunk path only. Print mode denies any
  other action that needs approval. `search_web` and the agent's own subagent and schedule tools are not covered by a
  rule. Each chunk runs alone in a new empty folder, the child gets no `GEMINI_`, `GOOGLE_` or `VERTEX` variable, a
  reply with `num_turns` other than 1 is rejected, and the saved agy conversation (it holds the transcript) is deleted.
  A real run of a 10-minute chunk costs a large part of the plan's weekly Gemini limit: do not run live tests in a loop.
- Outlines (`outline.json`): `SessionOutlineWriter` makes one more call to the summary's service after each summary,
  with the same no-tools path as the summary. The reply is untrusted: `SessionOutline.draft` keeps known fields only,
  checks limits and times, and keeps only tags that exist. An AI tag suggestion is never applied without a click.
  The file is a summarization stage file, so it moves to `previous/` with the summary. A restore of the summary
  keeps an `outline.json` that matches `transcript.txt` (with its `outline_meta`).
  `summary.md` is committed first; the outline and `description.txt` follow in a second step of the same job
  (`finishSummaryExtras`). `SessionManager.saveOutline` writes them only when `summarization_meta.completed_at`
  still matches and `transcript.txt` still has the outline's hash. The AI gets the named transcript; the hash is of
  the file bytes on disk. The call's usage is `outline_meta` (same fields as `summarization_meta`).
- "Create with AI" (New Profile sheet): `PromptProfileWriter` calls the summary service through
  `streamSummarize` and `SummaryRetry`, with the description only, never a meeting. The reply is a `Name:` line
  and the prompt; `parse` is lenient. `PromptProfileDraft` holds the state and writes nothing before Create.
  Its runs are the usage stage `profile`: a new `UsageRecord.Stage` needs a case in every switch on it.
- Outline edits: the user edits the outline on the page (done, text, add, delete, ⌘Z). The file stays `version` 1
  with optional `edited_at`, `done` and `untimed` (an added item writes `start_seconds: 0`, so old readers keep it).
  An edited outline is never replaced by itself: a new summary, a summary restore or edit keep it
  (`keptOutlineText`), the outline step after a summary skips its AI call, and "Make Outlines…" skips it. Only
  "Make a New Outline…" on the page replaces it, after a confirm; the edit goes to `previous/outline-replaced.json`
  for "Restore Previous Outline". Each save checks `created_at` against the outline on disk (`editOutline`).
- People: `PeopleBook` (`TranscribeerSessions`) says who is who over all meetings. It is built from every session's
  `PersonRef`s, never stored. The user's choices (names, joins, "different") are `people.json` in the sessions folder;
  the app writes it through `PeopleDirectory.change`, and the MCP server reads the same file. Only the same email, or a
  full name that belongs to exactly one email, joins without a question; anything less certain is a `Suggestion`.
  Use `SessionPeople.people(in:book:)` for names, not the raw `attendees`. `meta.json` is never rewritten for a name.
- "Match Past Meetings" (`CalendarPastMatch`): `scan` only reads; `apply` writes what the user left on, with
  `matched_at: manual`, and `undo` puts it back. It skips meetings with an event or whose event the user removed.
- API keys: macOS Keychain via `KeychainHelper` — **never** config file, **never** env var in code paths intended for UI storage

## Swift conventions

Follow `.swiftlint.yml` as ground truth. Run `make lint` before committing.

### Hard rules (from swiftlint config)

- **No force unwrap** (`!`), **no force cast**, **no force try** — errors, not warnings
- **No implicitly unwrapped optionals** except `@IBOutlet`
- Line length ≤ 120 (error at 160); file ≤ 600 lines; function body ≤ 80
- Cyclomatic complexity ≤ 12
- Mandatory trailing commas in multi-line literals
- `implicit_return`, `redundant_type_annotation`, `redundant_nil_coalescing` enforced

### Style patterns actually used in this codebase

- **Switch expressions** for simple mapping (Swift 5.9+): `case .idle: ""` not `case .idle: return ""`
- **`@Observable`** for view models and services (`PipelineRunner`, `ModelCatalogService`, `MeetingDetector`)
- **`@State private var runner = PipelineRunner()`** in app/view root — not `@StateObject`
- **Caseless `enum` for namespaces** (`PromptProfileManager`, `ShellEnvironment`, `KeychainHelper`, `SessionManager`, `ConfigManager`)
- **Nested types** for scoped concepts (`ProfileError` nested in `PromptProfileManager`, `Probe` inside `OllamaHostStatus`)
- **`// MARK: -`** to section files
- `guard` with early return for preconditions
- `if let value` shorthand (no `= value`)
- Key paths over `{ $0.x }` where possible (`.map(\.id)`)
- `@MainActor` for anything touching `NSApp`/UI state; wrap background hops in `Task { @MainActor in ... }`

### Errors

- Domain-specific enums conforming to `LocalizedError` (see `PromptProfileManager.ProfileError`)
- `errorDescription` returns user-facing strings — these surface directly in alerts
- `try?` only when discarding is intentional; otherwise `do/catch` with `os.log`

### Logging

Every service gets its own `Logger`:

```swift
private let logger = Logger(subsystem: "com.transcribeer", category: "<service>")
```

Log errors with `.localizedDescription`, not the full `error` object.

### SwiftUI views

- One view per file; private helper views in same file with `// MARK: -`
- Extract sub-views (`ModelPickerRow`, `StatusIcon`, `OllamaHostStatus`) — don't inline complex `ZStack`s
- `@Binding` for two-way config state, `@State` for ephemeral view state
- `.task { }` for async view-lifecycle work; `.task(id:)` for debounced probes
- Auto-save via debounced `Task.sleep` + cancellation (see `PromptsSettingsView.scheduleSave`, `SessionDetailView` notes)
- Alerts use a derived `Binding<Bool>` off the optional `errorMessage` state

### Models / state

- `enum AppState: Equatable` — single source of truth for pipeline state, with computed `isRecording`/`isBusy`/`statusText`
- Session metadata on disk is the canonical store; `Session`/`SessionDetail` are views over it
- Mic speaker separation is a second step: `TranscriptionService.transcribe` always labels with it off, the pipeline
  saves the transcript with `pending-speakers.json`, then separates in place (`PipelineRunner+Separation.swift`)
- `pending-speakers.json` is the planned work of a job (separation, summary), also without separation. Each step
  removes its part in the same transaction as its result (`commitSummary` for the summary). Only a quit or a crash
  leaves it; the next start never summarizes a session that has a summary.
- `ConfigManager.load()`/`save()` — TOML round-trip, called explicitly after mutations

## Testing

- **Swift Testing** framework (`import Testing`, `@Test`, `#expect`) — not XCTest
- Table-driven tests via `arguments:` (see `AppStateTests`)
- `@testable import TranscribeerApp`
- Run: `cd gui && swift test` (or `swift test --filter <Name>`)
- MCP server: `swift test --filter TranscribeerMCPTests` — reader tests on the pinned sessions, protocol tests that
  drive `MCPServer.handle(line:)` in-process, and `MCPProcessTests`, which starts the built `transcribeer-mcp` over
  pipes (`swift test` builds it). By hand:
  `swift build --product transcribeer-mcp && .build/debug/transcribeer-mcp --sessions-dir ../tests/e2e/sessions`,
  then type one JSON-RPC message per line.
- Pure-logic tests only in gui — no UI automation, no network (the one exception: `PipelineE2ETests` talks to its
  own mock server on 127.0.0.1)

E2E (`make e2e`; no API keys, no TCC, no audio hardware):
- **Run it locally.** CI does not run it by default. Run `make e2e` yourself before you report a change to
  transcription, the pipeline or the session format as done, and put the result in the PR description.
- CI is opt-in: add the `run-e2e` label to the pull request, or run `gh workflow run e2e.yml --ref <branch>`.
- Contract tests: `SessionFormatContractTests` read the pinned sessions in `tests/e2e/sessions/` (current and
  Python-era `meta.json`, `timing.json`, `transcript.txt`) and check the writers still produce that shape. On a
  format change, keep reading the old shape and add a new pinned folder; never edit a pinned file to match.
  They also check that `SessionStore` (the MCP server's reader) reads each pinned session as `SessionManager` does.
- MCP gate: `TranscribeerMCPTests` (reader, protocol, and the built binary over pipes). Runs in `swift test` too.
- Pipeline gate: `PipelineE2ETests` runs `PipelineRunner.processSession` on a session folder against
  `MockOpenAIServer` (cloud transcription + summary via the Ollama backend) and checks `transcript.txt`,
  `summary.md`, `description.txt`, `meta.json`, and the chunk retry path. Runs in `swift test` too.
- Speech fixture gate: `tests/e2e/fixtures` through `DualSourceTranscriber` with `openai_whisper-tiny`,
  fails above each fixture's `maxWER`. First run downloads the model (73 MB) into `~/.transcribeer/models`.
- TinyASR gate: the same fixtures through `TinyASRTranscriber` (`--engine tinyasr`), with each fixture's
  language and with `--language auto`. First run downloads the models (about 80 MB).
- One fixture: `cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --filter <name>`
- New or changed fixture: `uv run --no-project scripts/make_e2e_fixtures.py`, then `make e2e`

## Build & verify

```bash
make tinyasr           # once in a new clone: builds gui/Vendor/TinyASR.xcframework (needs cargo)
cd gui
swift build            # compile check — do this after any Swift change
swift test             # run Swift Testing suites
(cd ../capture && swift test)   # capture library tests (CI runs them too)
make lint              # swiftlint (from repo root)
make lint-strict       # CI-equivalent (warnings → errors)
```

Full app bundle:
```bash
make build-dev         # produces gui/.build/Transcribeer.app
make gui               # build + launch
```

The bundle holds two signed executables in `Contents/MacOS`: `TranscribeerApp` and `transcribeer-mcp`. The Makefile
signs inside-out (`SIGN_MCP`, then `SIGN_BUNDLE` without `--deep`), so the MCP server keeps its own identifier and
gets none of the app's entitlements. Check with `codesign --verify --deep --strict gui/.build/Transcribeer.app`.
After a change to the build-dev or signing steps, run `scripts/check-build-dev-stamp.sh`: it checks that a failed
signing step never leaves the bundle reported as up to date.

## Workflow


- After Swift changes touching `gui/`: `swift build` + `make lint` before reporting done
- Keep SwiftUI state changes minimal — don't convert `@State` ↔ `@StateObject` ↔ `@Observable` without reason
- When adding a new pipeline stage, extend `AppState` enum + update exhaustive switches (compiler will list them)
- Keychain/API-key flow is sensitive — mirror existing `KeychainHelper.setAPIKey` / `getAPIKey` calls; don't invent new storage

## What not to do

- Don't add `ObservableObject`/`@Published` — project is fully on `@Observable`
- Don't introduce new third-party SPM deps without checking `Package.swift` — keep the list under Stack honest
- Don't widen access (`internal` → `public`) in gui code — it's a single executable target
- Don't spawn unstructured `Task { }` when `async let` or `.task { }` fits
- Don't log raw API keys, transcripts, or session contents — use path references
- Don't log meeting or window titles, participant names or tool error text as `privacy: .public`: use `.private` or log only the length. Error text from a tool, a server or an export is private too; `PrivateLogTests` checks both and lists the files where a public error is safe
- Don't reach across layers: `Views/` calls `Services/`, `Services/` own I/O. Models are passive.
- Don't force-unwrap to silence optionals — swiftlint will fail the build
- Don't reintroduce `SCStream` / ScreenCaptureKit for audio capture — the capture layer uses Core Audio process taps exclusively

## Commit / PR

- Conventional commits (`feat:`, `fix:`, `refactor:`, `chore:`, `docs:`)
- One concern per PR
- Include `swift test` + `make lint` results in PR description when touching gui
