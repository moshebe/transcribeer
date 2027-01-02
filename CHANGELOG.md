# Changelog

All notable changes are documented here.

## 0.8.0 - 2027-01-02

New:
- **People have names:** the filter, the meeting page and the next summary show a person's name instead of the email address. The name comes from any meeting that has it, else from the address (`dana.levi@…` is "Dana Levi"). A rename counts for every meeting.
- **Same person?** Settings → People lists everyone and asks about entries that may be one person, for example "Gil" from Zoom and "Gil Cohen" from the calendar. Join them, or say they are different. You can separate them again.
- **Match Past Meetings:** Settings → Pipeline → Calendar finds the events of older recordings, with their people. You see the list first, doubtful matches are off, and there is an undo.

Fixed:
- "Joined (2)" and "Waiting room (1)", headings of the Zoom list, no longer show as people. Older meetings are corrected too.

## 0.7.0 - 2027-01-01

New:
- **Calendar:** "Find calendar event" on every meeting, old ones too. It suggests the event at the time of the recording and says why. The page shows the invited people, their answers, the location and the agenda, and the next summary can use them. Email addresses, join links and passcodes are never sent.
- **Tags and filter:** tags such as `1:1`, `Interview`, `Directors`, `Customer` and your own. Local rules add them from the title and the people. Filter the history by tags, people and status together.
- **Summary editor:** edit the summary on its page. It looks like the finished text, and each paragraph has its own direction, so Hebrew and English work together. "Summarize Again…" asks before it replaces your edit.
- **Outline:** topics with their times, decisions and action items for each meeting. A click opens the transcript at that time. It needs one more AI call for each summary; turn it off in Settings → Summarization. "Make Outlines…" makes them for older meetings and shows the estimated cost first.
- **Edit the outline:** click the circle before an action item to check it off. Double-click a topic, decision or action item, or use its pencil, to change the text, the owner or the due date. Add and delete items, and undo with ⌘Z. A new summary keeps your changes, and "Make a New Outline…" asks first. AI assistants see which items are done, and `list_action_items` lists the open ones by default.
- **Speakers:** "Fix Speakers…" separates the speakers of an older meeting on this Mac, free. Click "Speaker 0" to give it a name in the whole transcript, in copies, exports and the next summary.
- **Recording page:** the time, a title, live levels for the microphone and the meeting audio, notes for the summary, and a clear warning when a source is silent or cannot be saved.
- **Copy, Share and PDF:** Copy keeps headings, lists, tables and links for mail, documents and chat. The menu has Markdown and Slack forms. Share opens the macOS share menu, and Export as PDF makes a clean page. Hebrew has the correct direction everywhere.
- **Create a prompt profile with AI:** in Settings → Prompts → New Profile…, say in a few words what the summary should focus on, and the AI writes the profile and suggests a name. Read it, edit it, ask for a change such as "Shorter", then create it. It uses the summary service of Settings → Summarization and sends only your description, never a meeting.
- **Usage page** in Settings: hours, runs and estimated cost for this month and the last 12 months, a CSV export, and an optional monthly limit that asks before the next paid run.
- **First-run setup** in six steps with a sound test. It asks for less, and says for each choice if it runs on this Mac or sends data to a company.
- **AI assistants:** `transcribeer-mcp` reads only a part of a transcript (`transcript_from`, `transcript_to`), searches for several words, also in Hebrew with prefix letters, filters by people and tags, and lists action items. The sessions folder gets `index.jsonl` and `AGENTS.md`, so an agent finds a meeting without reading every transcript. Turn the files off in Settings → Integrations.
- Undo after Delete in the history.
- Each transcript saves the exact time of every part in `segments.json`.

Changed:
- Settings is a normal window with a page list. It resizes and keeps its size. The Prompts page has a large editor and clear buttons, and text is never lost on a quick switch or a quit. Links open the exact page.
- The history stays fast with thousands of meetings. With 1,000 meetings, a refresh blocked the window for about 1 second before, and about 2 milliseconds now.
- A transcript is saved as soon as the transcription ends, and a summary as soon as it is written. Speakers, outline and description come after that. A Stop, a quit or a crash no longer loses paid work.
- Speaker separation on the microphone runs on this Mac for every transcription service, one meeting at a time, and waits while you record.

Fixed:
- The page of a meeting never grows past the window. Its top part scrolls when it is tall, the Summary, Transcript and Notes tabs always stay in sight, and the tab actions become icons or a menu when the window is narrow.
- On macOS 26 the DEV badge and the status text in the main window toolbar ("Recording saved", "Transcribing…", an error) no longer fill a rounded glass frame to its edge. A long error is cut and no longer pushes the Record button into the overflow menu.
- Not every voice at the microphone is "You" any more. In a meeting in a room, lines are labelled "Speaker 0", "Speaker 1" with the separation on, and "Speaker" with it off. In a call with one person at the microphone, "You" and "Them" stay.
- Split cuts the microphone and system recordings too. Before, a re-transcribe of one half brought back the part that was cut off. The second half keeps the tags, people, calendar event and language, and a split waits until a running job ends.
- A summary after a recording uses your edited "default" prompt. Before, it used the built-in one.
- A quit or a crash after the transcript is saved no longer forgets the planned summary, also with voice separation off. A quit while the outline is made no longer pays for the summary again. The next start never replaces a summary that exists or that you edited.
- Text typed in the summary editor when a queued summary starts is saved first and becomes the previous version. If the summary changes while you edit, your text is not saved over it: copy it, use it as the summary, or discard it.
- A title or a note typed just before you open another meeting, close the window or quit is no longer lost.
- A cloud transcription that ends no longer unloads the model that a transcription on this Mac still uses.
- "Re-transcribe" during the summary of a recording says that the meeting is still being processed, not "Already queued".
- Opening a Settings page no longer writes the API key to the Keychain again.
- The message at the end of a job names its meeting when another meeting is open. Before, "Summary done." could look like it was about the open one. "Queued…" no longer stays on the page of another meeting.
- The Record button stays in the toolbar while a meeting is transcribed or summarized, so you can start the next recording.
- A Hebrew name first in the list of people no longer moves the count to the other side.
- Tables in a summary have lines between the rows. Before, a Hebrew table missed the line of its first column.
- "No meeting matches" no longer covers the Queue row, and a search result starts at a full word.
- The Window menu no longer opens an empty "Recording Action" window.
- A plan tool that starts slowly on a busy Mac is no longer reported as "not signed in".
- The app says "meeting" everywhere. Before, some texts said "session". AI services have their real names in Settings.
- The preview line in the sidebar shows plain text without Markdown marks.
- A damaged `timing.json` no longer stops a transcription.
- Hebrew titles, tags and notes have the correct direction.

## 0.6.0 - 2027-01-01

New:
- Opening the app from Spotlight, Finder or the Dock shows the main window, also when the app already runs. The "open app" hotkey does the same. A start at login stays in the menu bar.
- A new session page: a comfortable text width, larger text, and the player with its waveform at the bottom.
- Hebrew and English in one summary: each paragraph and list reads from its own side.
- An empty Summary or Transcript tab says why it is empty and has the button for the next step. A failure shows its reason there.
- The header says where the transcript and the summary were made. Click it for the model, tokens and cost.
- Several meetings are processed at the same time. Cloud transcriptions and summaries run in parallel up to a limit for each place where they run; work on this Mac still runs one at a time and waits while you record. Two jobs never run for the same meeting, and each result goes to its own meeting with its own language and usage. Stop cancels one job and leaves the others running. The nightly batch uses the same limits.
- Settings → Pipeline has a section "How many run at once": a limit for transcriptions and for summaries with an API key (1 to 6, default 2 and 3) and with a subscription (1 to 2 and 1 to 3, default 1 and 2). The limits are saved under `[pipeline]` in config.toml.
- A Queue row at the top of the History sidebar opens the queue: what runs now and where, with progress and Stop; what waits and why, with Run next and Remove; and meetings whose last run failed, with Try again.
- The menu bar, the toolbar and the Dock menu show one line while several meetings process, for example "Processing 3 meetings".
- A summary with an API key (OpenAI, Anthropic, Gemini) is tried again after a busy service (429), a server error (5xx) or a lost connection, up to 4 times, when no text has arrived yet.
- A subscription tool that prints nothing for 5 minutes (Codex: 15) is stopped, and the summary fails with an error that says so.

Changed:
- "Summarize Again…" opens the options for the next summary: focus, prompt profile, model and language.
- New app icon: a simpler beer mug with a voice waveform. It stays clear at small sizes and has the same margin as other Mac icons.

Fixed:
- In a Hebrew summary, a list item, quote or table cell that starts with an English word now reads from the right, with its full stops at the end. An English paragraph that starts with a Hebrew word reads from the left. The transcript does the same for a Hebrew line that starts with an English word.
- A Hebrew line with a link stays on the right, also when the link has a long address.
- The number of a Hebrew list item shows its full stop on the side of the text (".1").
- List items in a summary have more space between them than the lines of one item.
- Meeting titles, window titles, participant names and tool error text are no longer written to the system log in plain text.
- A damaged `meta.json` is kept as `meta.damaged-<time>.json` before the app writes over it, so its fields are not lost. A `meta.json` that cannot be read or copied is not written over.
- Exported notes and audio of two meetings with the same title on the same day no longer overwrite each other. The second export gets the meeting time in its name, and names stay the same on later exports.
- If an earlier version let two exports overwrite each other, export the older meeting again (for example, summarize it again). It gets its own files again, with its time in the name.
- A free-space reading of 0 on a healthy disk no longer stops a recording. The app checks it against the plain free-space value.
- A recording now stops with a notification when its audio cannot be saved for about 5 seconds, for example when the sessions drive is removed. Before, the audio was lost with no warning. If the drive was removed, connect it and open Transcribeer again: the app recovers the audio saved before the stop.
- When the microphone or the meeting audio cannot be saved after a device change, a notification says so. The recording continues with the other audio.
- The app no longer crashes when a Bluetooth headset changes its audio format while the microphone starts. The microphone tries again instead.
- A cloud transcription no longer saves the language that an earlier on-device run detected.
- A meeting that is still transcribing after its recording no longer accepts a second transcription from History, so one call is not transcribed and paid for twice.
- The release workflow checks the Homebrew tap token before it builds, so an expired token stops a release before anything is published.

## 0.5.0 - 2027-01-01

New:
- Summaries on a subscription, with no API key and no extra fee: Claude (Claude Code), ChatGPT (Codex) and Cursor (Cursor Agent). The app runs the tool you already signed in to, with the tool's own tools off. A run does not start when the tool would bill an API key (#69).
- Transcription with Gemini on a Google plan through the Antigravity CLI (`agy`). The plan's weekly Gemini limit is small; the app says when it is used up (#69).
- TinyASR: a new local transcription backend. It is small and fast, and it detects the language (#69).
- The app asks before it quits during a recording or while it processes one, and it saves the recording first (#69).
- A recording that a crash or a forced quit cut short is recovered at the next start (#69).
- A warning appears when the disk is almost full, and the recording stops safely before the disk is full (#69).
- The summary tab has one options strip: a focus field and chips for the profile, the model and the language (#69).

Changed:
- WhisperKit moves to 1.2.0 (now the `argmax-oss-swift` package). Parts of long recordings no longer go missing when the Neural Engine is busy, the model invents less text over silence, and short recordings no longer come back empty. Transcription with the default model is about 6% slower (#61).
- The default summary is longer and more complete: highlights with context, key takeaways, decisions, action items, open questions, and one section for each topic (#69).
- Discard Recording moves the recording to the Trash (#69).
- The status after a run says what is ready: recording saved, transcript ready, summary ready or summary failed (#69).
- Clearer labels and error texts in the menu, History, Settings and onboarding. Each error says what to do next (#69).

Fixed:
- The SRT and VTT toggles in Settings → Integrations now write `transcript.srt` and `transcript.vtt` into the session folder after each transcription and re-transcription. A split, a Restore Previous and a turned-off format keep the files in line with the transcript (#67).
- The app no longer crashes when it loads a model on a machine with a fresh toolchain, and a first transcription with an empty tokenizer cache no longer fails (#68).
- The "Diarize mic" setting had no effect (#69).
- A `config.toml` that cannot be read is no longer replaced with defaults; the app keeps a `config.toml.bak` copy (#69).
- The app start no longer blocks when the login shell is slow (#69).
- A session that is being recorded or processed can no longer be deleted (#69).
- The progress bar no longer shows the transcription of another session (#69).
- A mix of two audio sources with a start offset under one second is now aligned (#69).
- The release workflow builds once and reports an expired Homebrew tap token clearly (#69).

## 0.4.0 - 2026-12-20

New:
- AI assistants can read your meetings. The app now ships `transcribeer-mcp`, a read-only MCP server with the tools `list_meetings`, `get_meeting` and `search_meetings`. Nothing starts it until you add it to a client; Settings → Integrations has the setup commands (#60).
- History search matches the title, participants, notes, summary and transcript, and shows the matching text under the row. A result opens with the find bar on the match (#57).
- Slack huddles are detected as meetings (#50).
- A warning appears during a recording when the microphone or the system audio is silent (#52).
- Copy buttons for the summary and the transcript, and Copy Summary in the session menu (#58).
- The screen stays awake while a recording runs (#46).

Fixed:
- Regenerate and Re-transcribe keep the old result until the new run succeeds. A failed, cancelled or empty run changes nothing. One previous version is kept, with a Restore Previous button (#59).
- A failed transcription or summary stays visible on the session until you dismiss it or a later run succeeds (#59).
- A notes export no longer deletes the exported audio copy when the local audio is gone (#59).
- Repeated text and stock phrases that the model invents over silence are removed from transcripts (#51).
- A model folder with missing weight files no longer counts as downloaded; the missing files are downloaded again (#62).
- "Open Session" and the "Transcription complete" notification open the session in History. Show in Finder is the second action (#58).
- The onboarding card asks for System Audio Recording, not Screen Recording (#58).
- An English transcript line with one Hebrew word is no longer shown right-to-left (#58).
- A click on a status notification no longer starts a recording. Only the meeting prompt and its Record button do (#49).
- The recording state now clears when capture ends (#45).
- The Ollama base URL no longer gets a second `/v1` (#44).

Internal:
- CI runs the Swift tests and builds the Obsidian plugin on every pull request, and runs the tests before a release build (#47, #56).
- `make e2e` verifies speech fixtures, the pipeline against a mock server, the session format and the MCP server (#48, #60).
- Housekeeping: newer GitHub Actions, updated Swift and npm packages, a pinned LLM package revision, Dependabot, and a removed stale binary (#53, #56).

## 0.3.0 - 2026-11-18

Taken from the GitHub release notes.

New:
- Match recordings to calendar events (#41).
- Use the meeting title, participants and notes in summaries (#37).
- Opt-in retention and audio backup to a cloud folder (#38).
- Export meeting notes to a folder as Markdown (#29).
- Per-session cost and token usage tracking (#20).
- One-sentence session descriptions in the History sidebar (#22).
- Compact per-source audio sidecars (#21).
- A find bar (⌘F) in session tabs (#24).
- Language and model controls in recording History (#32).
- Refreshed model menus, and recording follow-up fixes (#33).
- Copy Path in the History sidebar context menu (#42).
- The dev app is copied into `~/Applications` so Spotlight finds it (#25).

Fixed:
- Recording continues through audio route changes (#34).
- Back-to-back meetings record while earlier ones process (#35).
- Transient cloud transcription chunk failures are retried (#36).
- Auto language mode detects the spoken language and routes the Hebrew and English models (#27).
- Model downloads are reliable and show progress (#26).
- Transcript timestamps with minutes past 99 parse (#28).
- Meeting detection runs off the main thread (#30).
- A click on an oversized transcript line no longer crashes the app (#39).
- A custom Whisper repo with CTranslate2 files, or a mismatched model folder, is rejected (#17).

Internal:
- Dead-code purge, formatter consolidation and small shrinks (#23).
- Weak test probes replaced with behavior checks (#31).

## 0.2.0 - 2026-07-04

Pull requests in the GitHub release notes, by title:
- Repair the menubar profile picker and the stop button (#1).
- Improve the README and fix the release user name in the Makefile (#2).
- Move the Homebrew formula to `moshebe/homebrew-pkg` (#4, #5).
- Remove `install.sh` and add a `uv` install path to the README (#6).
- Credit `@alongat` as a contributor (#7).
- Window recording controls, microphone capture, audio import and a Settings button (#11).
- Unbreak the build, prevent silent-audio hallucinations, fix session-detail sync and add a dev variant (#10).
- Merge the `kostyay` fork: dual-source capture, and cloud and scheduled transcription (#12).
- Save API keys to the Keychain on change, not only on Enter (#13).
- Remove `flushRename` to stop a session name leaking to another session on switch (#14).

The sections below are the changelog text from the `kostyay/transcribeer` fork. They came in with #12.
Their `(#N)` numbers are pull request numbers in that fork, not in this repository.

### Cloud and scheduled transcription, and a faster dev build

Removed 10 closed tracking tickets from the `.tickets/` directory and optimized the Makefile build stamp mechanism (#6). This PR introduces a non-functional `.build-dev.stamp` file to avoid redundant bundle re-signing and code copying when source hasn't changed, significantly reducing iteration time during development. Concurrently, a substantial refactor of the Swift GUI codebase adds cloud transcription support via new `CloudTranscriptionService` and `CloudTranscriptionCoordinator` classes, scheduled transcription capabilities through `ScheduledTranscriptionService`, and significantly refactored UI components for history, settings, and transcription workflows. Additionally, the audio processing pipeline in `AudioChunker` was enhanced with improved chunking logic and comprehensive test coverage for CAF and AAC formats, and new backend availability detection via `TranscriptionBackendAvailability`. The Obsidian plugin gained substantial feature additions with expanded model management and transcription settings in TypeScript.

### Split-source audio capture

Replaced the single-stream ScreenCaptureKit audio capture with a split-source architecture that records microphone and system audio as separate tracks. This eliminates the need for Screen Recording permission — macOS now prompts only for Microphone and the new System Audio Recording entitlement. Each session stores `audio.mic.caf`, `audio.sys.caf`, and `timing.json` alongside the mixed `audio.m4a`, enabling per-source transcription with accurate timeline alignment.

The mixed output is now 48 kHz AAC at 128 kbps (up from 16 kHz), significantly improving transcription quality for high-pitched voices and fast speech. Speaker labels are configurable in Settings under the new **Audio** tab: set custom "Self" and "Other" labels, choose specific input/output devices, toggle echo cancellation, and optionally enable diarization on the microphone track when multiple people share it. By default diarization is off and the transcript uses your chosen labels directly, removing the previous always-on SpeakerKit overhead for simple two-party calls.

New `make reset-mac-permissions` resets Microphone and System Audio Recording TCC entries (ScreenCapture has been removed). The README and first-run flow have been updated to guide users through the new permission model.

### Recording times in History

Added recording window timestamps to sessions, allowing users to see exact start/end times (e.g., "Jun 15 · 10:30 – 11:15") in the sidebar for calendar correlation (#4). Introduced `SessionDateFormatter` and `SessionGrouper` services that intelligently format session timestamps and organize sessions into date-based groups (Today, Yesterday, weekday names, months), with fallback support for legacy sessions lacking timestamp data. Enhanced `PipelineRunner` to persist ISO-8601 formatted start/end times to session metadata and added an `isCancelling` state indicator for improved UI responsiveness during long-running cancellation operations. Comprehensive test coverage added via new `SessionDateFormatterTests`, `SessionGrouperTests`, and `SessionManagerRecordingTimesTests` to ensure correct date formatting across timezones and edge cases.

### Code signing and the Zoom auto-record delay

Added comprehensive code signing support with configurable identities and automatic self-signed certificate management, enabling persistent macOS TCC (Transparency, Consent, and Control) permissions across rebuilds (#3). Introduced `zoomAutoRecordDelay` configuration to allow users to customize the countdown before automatic Zoom meeting recording begins, with a new countdown notification UI and cancel action in the NotificationManager. Enhanced the build system with multiple new make targets (`setup-dev-cert`, `check-identity`, `sign`, `reset-mac-permissions`) to simplify developer workflows, entitlements management, and TCC permission troubleshooting on macOS. The capture binary and app bundle now use hardened runtime signing with proper entitlements for audio input and screen recording access, resolving permission persistence issues that previously required manual Keychain intervention.

### SwiftLint, streaming summaries and Gemini

Added comprehensive SwiftUI code quality enforcement, expanded LLM backend support, and significantly enhanced the GUI application with streaming summaries and live progress tracking (#2). Introduced a new SwiftUI design principles agent skill to guide polished UI development, integrated Gemini and Vertex AI as summarization backends alongside existing providers, and rebuilt core services (PipelineRunner, TranscriptionService, SummarizationService) to support real-time streaming output and improved state management. The GUI now features live session summaries with markdown rendering, enhanced settings UI for prompt management, detailed transcription progress visualization, and improved diarization service integration, while a new linting workflow enforces SwiftUI conventions across the codebase via SwiftLint configuration.

### Agent skills for Swift

Added comprehensive agent skills for Swift development expertise with two new specialized skill frameworks (#1). The **SwiftUI Expert Skill** provides extensive guidance across 17 reference documents covering layouts, animations, state management, accessibility, performance optimization, and platform-specific patterns for macOS and iOS. The **Swift Testing Pro** skill delivers detailed best practices for writing modern Swift Testing code, including async test patterns, migration guidance from XCTest, and core testing conventions aligned with Swift 6.2+. Both skills include OpenAI agent configuration and visual assets, enabling AI assistants to provide expert-level code reviews and testing recommendations within the agent ecosystem.

## 0.1.1 - 2026-04-02

Fixed:
- The app shows as "Transcribeer", not "python3.11", in System Settings → Privacy & Security.
- A missing `resemblyzer` package shows install instructions, not a bare `ModuleNotFoundError`.
- History has an "Open in Finder" button for the session folder.

## 0.1.0 - 2026-04-02

First public release, the Python version.
- Native macOS menubar app (rumps and WKWebView).
- Audio capture with ScreenCaptureKit (Swift).
- Transcription with faster-whisper and the ivrit-ai model (Hebrew and English).
- Speaker diarization with resemblyzer or pyannote.
- Summaries with Ollama, OpenAI or Anthropic.
- Session browser and settings UI.
