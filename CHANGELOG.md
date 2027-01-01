# Changelog

All notable changes are documented here.

## Unreleased

New:
- An outline for each meeting: after the summary, one more AI call with the same service writes `outline.json` with the topics and their times, the decisions, the action items (owner and due date only when they were said), keywords and suggested tags. The same call gives the sidebar description. On by default; turn it off in Settings → Summarization → "Make an outline for each meeting". It about doubles the input tokens of a summary. A failed outline never fails the summary.
- The summary is saved as soon as it is written. The outline and the sidebar description come after it, and the page and the queue say "Making the outline…". You can read, copy and edit the summary meanwhile. A Stop, a quit or a failure in that step keeps the summary, and an edit made meanwhile stays. An outline is never written next to a newer summary or transcript.
- The outline call gets the transcript with the speaker names, so action items name real people, also for older meetings. Renaming a speaker does not mark the outline as old.
- The tokens, cost, service and model of the outline call are saved in `meta.json` as `outline_meta` and show in the usage details of the session header.
- The session page shows the outline under the tags: a click on a topic, an action item or a decision opens the transcript at that time and moves the player there. Suggested tags show as chips; a click adds one. The AI never adds a tag by itself. Hebrew outlines read right to left.
- An outline moves to the previous version with its summary. When the transcript changes, the outline is marked as made from an older transcript.
- Outlines for older meetings: Settings → Summarization → "Make Outlines…" shows the number of meetings and the estimated tokens and cost first (for a subscription: that it uses the plan's limit, with no price). The jobs go through the queue, and Stop ends them. Nothing starts by itself.
- `transcribeer-mcp`: `get_meeting` returns the outline, `list_meetings` returns the outline status and topics and its `query` also finds topics and keywords, and the new `list_action_items` lists action items over meetings with `from`, `to`, `owner`, `people`, `tags` and `limit`. `index.jsonl` gets `topics`, `keywords`, `action_items` and `outline` (`fresh`, `stale` or `missing`).

- Copy on the Summary tab puts the summary on the clipboard formatted: headings, lists, check boxes, tables, links and bold paste correctly into mail, document and chat apps. Apps that read only plain text get clean text with • bullets, numbers and ☐ ☑, without `##` or `**`. Hebrew paragraphs, lists and tables keep their right-to-left direction.
- The arrow next to Copy has "Copy as Markdown" and "Copy for Slack" (`*bold*`, `_italic_`, • bullets, links as "text (address)").
- A Share button on the Summary and Transcript tabs opens the macOS share menu (Mail, Messages, Notes, AirDrop and more).
- "Export Summary as PDF…" and "Export Transcript as PDF…" in the More actions menu: a clean page with the title, date, people and the text. Page breaks never cut a line, and Hebrew reads from the right.
- Copy on the Transcript tab copies formatted lines with speakers and times; "Copy without Times" leaves the times out.
- "Copy Summary" in the History list copies the summary formatted, too.
- Settings → Usage shows this month and the last 12 months: meetings, hours transcribed, runs and tokens for each service, the estimated cost of paid runs, and the hours that ran free on this Mac. A subscription shows runs and hours, never a price. A chart shows the hours of each month. "Export CSV…" saves one row for each month, service and model.
- Costs are always estimates from the public price of the model at run time ("≈"). Audio hours and token counts are exact. A paid run of a model with no price shows "No price" and is not added as zero.
- A running record in `~/.transcribeer/usage.jsonl` keeps one line for each finished run (month, service, model, counts, tokens, estimated cost; no title, no session id). A re-run no longer replaces the cost of the run before it, and a deleted meeting still counts. The Usage page says from which date it is complete. Before that date it reads the last and the previous record of each meeting.
- An optional monthly limit (off by default, `[usage]` in config.toml). When the estimated cost of the month passes it, a notice says so, and Transcribeer asks before the next paid run: "Continue This Month" or "Skip This Step". A recording never stops, the question waits until a recording ends, and work on this Mac and with a subscription never waits.

Fixed:
- Split now cuts the microphone and system recordings too (`audio.mic.*`, `audio.sys.*`) and writes a `timing.json` for each half. Re-transcribe and Fix Speakers work on each half and never bring back the other part. The cut does not encode the audio again. All parts are cut before any file changes, and the disk space is checked first: if a cut fails, the meeting stays as it was and the message says why.
- A meeting split by an older version still has the recordings of the whole meeting. Re-transcribe and Fix Speakers now use `audio.m4a` for it and say so in `run.log`. The recordings are kept.
- No split while a job runs on the meeting: the scissors are off, and the split checks again after the question.
- The second half of a split keeps the tags, the calendar event, the participants, your people edits, the speaker names and the language.
- At the first start with a long history, the tag rules no longer freeze the window (1,000 old meetings blocked it for about 4 s, 3,000 for 16 s). They now write in steps of at most about 30 ms.

Fixed:
- With "separate the voices on the microphone" on, a transcript is saved as soon as the transcription ends, also while the next recording runs. The speakers are separated after that, on this Mac, and their labels replace the first ones in place: Restore Previous still shows the transcript from before. While it waits, the job holds no place for cloud transcription. A planned summary is written after the separation, with the new labels. Stop keeps the transcript, and so does a failed separation. After a quit or a crash, the next start finishes the separation and the planned summary (`pending-speakers.json` in the session folder).

## 0.6.0 - 2027-01-01

New:
- Tags on meetings: `1:1`, `Interview`, `Directors`, `Customer`, `Team sync`, and your own tags. Add and remove them on the session page, or for several selected sessions in the History list (also from the right-click menu). Local rules add tags with no AI: `1:1` when one other person was in the meeting, the others when a word from the tag's list is in the title or the calendar event title. Edit the word lists with "Edit Rules…". A tag you remove is never added again by a rule. Tags are saved in `meta.json` as `tags`, `tag_sources` and `removed_tags`.
- The History sidebar has a Filter: tags, people and status (Complete, Not complete, Failed). Pick several values; the Filter button shows how many are on, and Clear turns them off. It works together with the search, and the search also finds a meeting by its tag.
- Undo after Delete in the History list: the toast has an Undo button, and Edit → Undo works too. The session comes back from the Trash.
- Hebrew titles read right to left in the History list, in the session header and in tags.
- A "Find calendar event" button on every session page, old sessions too, also when the automatic match is off. It lists the events of the macOS Calendar (Google accounts included) near the recording time, best match first, with the time, how much of the recording each covers, the calendar and the guests, and says why the first one is suggested. Search ±4 hours or another day. Declined events go lower and all-day events last.
- An event you pick is saved as your choice: an automatic match never replaces or removes it. After a pick, the panel shows only the chosen event and its questions; "Choose Another Event" opens the list again. Change the event, remove the match, or undo. The event title names an unnamed session; a name you wrote stays unless you choose "Use Title". After a good pick, the app offers to turn on the automatic match.
- The session page shows the meeting context: time, organizer, location, agenda and the invited people with their answers. Add, remove and rename people; a later match keeps your edits. Invited people are kept apart from the people the app saw in the call.
- "Use in summary" (on for an event you pick) sends the event title, the names of the invited people and the agenda to the next summary. Join links, phone numbers, passcodes, conference text and email addresses are removed, and the agenda goes in a marked block as data. "What the summary gets" shows the exact text. After a change on a session with a summary, "Summarize Again…" is offered; it never starts alone.
- The first press asks for calendar access with a short reason. Without access, the panel links to System Settings; without a Google account in Calendar, it shows how to add one.
- The MCP server's `get_meeting` returns the event start and end, location, agenda and the invited names with your edits.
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
- AI assistants can look up meetings with less reading. `search_meetings` in `transcribeer-mcp` finds meetings with all or any of several words (`match: all` or `any`), also in Hebrew with prefix letters. `get_meeting` returns only the transcript lines in a time range (`transcript_from`, `transcript_to`), for example around a search snippet. Calls without the new arguments return what they returned before.
- A recording page in the main window while you record: the time, a title you can edit, a live level for your microphone and for the meeting audio, and notes for the summary. A source that is silent or cannot be saved shows a warning with what to check. Stop and Save, or Discard (after a question) to move the recording to the Trash. After Stop the page fades into the session.
- Notes written during a recording are saved as you type, when the recording stops and when the app quits.
- The level meter reads the audio only while the window is on screen. With Reduce Motion the meter moves in steps, without animation.
- Hebrew notes sit on the right side of the notes editor.
- A new first-run setup in six steps: welcome, languages, speech models, permissions, summaries and a sound test. Each choice says if it runs on this Mac for free or sends data to a company.
- The setup picks Hebrew when the Mac lists Hebrew, and starts the ivrit.ai model download at once. You can go on while it downloads.
- Each permission is explained in one sentence before macOS asks. If you say no, the setup goes on and says what will not work and where to turn it on later.
- The summaries step finds a signed-in Claude, ChatGPT or Cursor subscription and Ollama on this Mac. An API key goes to the Keychain.
- The last step shows live levels of the microphone and the meeting audio, then "Start your first recording".
- The setup keeps its step when you close it. Run it again from Settings; it starts at the top. Users who finished the old setup do not see it again.
- `list_meetings` and `search_meetings` in `transcribeer-mcp` filter by `people` and `tags` (every entry must match; a person by part of the name, without case and accents). Their results have `tags` and `people`, and each person says `seen` (in the call), `invited` (calendar only) or `added` (by you), with your edits. `get_meeting` no longer returns the email of a guest who has a name, and gives the organizer by name when it is known.
- A meeting index for AI agents in the sessions folder. `index.jsonl` has one JSON line for each meeting, newest first: id, start, duration, title, tags, people (`seen`, `invited` or `added`), language, description and what files it has. `AGENTS.md` (and a one-line `CLAUDE.md`) tells an agent to search the index with grep or jq and then read only the files it needs. Only the app writes these files, with mode 0600 and an atomic rename. The index is rebuilt at app start in the background, changes that come close together cause one write, and a deleted meeting leaves the index at once. The app never replaces an `AGENTS.md` or `CLAUDE.md` you edited. Settings → Integrations → "Keep a meeting index for AI agents" turns it off; then the app removes only the files it wrote (`agent_index` under `[integrations]` in config.toml).
- Each new transcript saves its segments in `segments.json` next to `transcript.txt`: the source (microphone or meeting audio), start, end and text of each segment, before the speakers are labelled and the lines joined. The file has a `version` field. It moves with the transcript into the previous version, is split with a session, and is deleted with the transcript by the clean-up of old sessions. Tools that do not know the file ignore it.
- "Fix Speakers…" in the transcript menu and in the right-click menu of the History list labels the speakers of a meeting again, free and on this Mac. With `segments.json` it uses the current rules; without it, it runs the speaker separation on the microphone audio and splits the saved lines where the voice changes. "Them" lines stay. It runs as a job in the queue and can be stopped. The old transcript becomes the previous version, so Restore Previous brings it back. SRT and VTT files are made again when they are on. After it, the summary page offers "Summarize Again…". It is off, with the reason, when the transcript was edited so that its lines cannot be mapped.
- Click a speaker label in the transcript ("Speaker 0") to give it a name for the whole transcript: type one or pick a person of the meeting. The names are saved as `speaker_names` in meta.json; transcript.txt keeps its labels. The names show on the page and in copy, search, exports, the MCP server, the Obsidian plugin and the text that the summary gets. Undo works, and two labels can have the same name.
- Edit the summary on its page: click Edit or double-click the text. A small format bar and shortcuts (⌘B, ⌘I, ⌘K, ⇧⌘7 bullets, ⇧⌘9 numbers, ⇧⌘L checklist) change the style, Return goes on with a list, and a click on a task box checks it. Markdown marks (`##`, `**`, link addresses) show only in the line with the caret; other lines show the formatted text, a bullet "•" for a list mark, and a check box that a click checks. Changes are saved as you type and when you quit the app, and Undo takes them back. Each paragraph keeps its own direction while you type in Hebrew or English. The file stays Markdown: text you do not touch stays the same, tables stay as they are, and no direction marks go into the file.
- "Summarize Again…" on an edited summary asks first. Your edit becomes the previous version, so Restore Previous brings it back. `meta.json` records the edit time as `summary_edited_at`.

Changed:
- A new Settings window: pages in a sidebar on the left, a wide page on the right. You can resize, minimise and zoom the window, and it keeps its size and the last page. The arrow keys move between pages.
- The Prompts page is made for writing: a large editor with normal text, room between lines and a comfortable line length. Each paragraph reads from its own side, so Hebrew and English mix well. Labelled buttons create, rename, duplicate and delete a profile; "Reset to Built-in…" restores "default". Deleted profiles go to the Trash.
- Prompt text saves while you type, and also at once when you change the profile or the page, close the window or quit. Undo stays inside the profile you edit.
- The other Settings pages are grouped by task, with short labels, one line of help and rare options under "Advanced". No option or config key changed.
- "Edit Profiles…" opens the Prompts page with that profile, the queue's "Change" opens the limits, and a model install failure has a "Transcription Settings…" button.
- "Summarize Again…" opens the options for the next summary: focus, prompt profile, model and language.
- New app icon: a simpler beer mug with a voice waveform. It stays clear at small sizes and has the same margin as other Mac icons.
- The History list stays fast with thousands of meetings. It reads a meeting folder again only when its files changed, reads in the background, and an edit updates only its own row. The audio length is read once. A change made by hand in a folder shows when you come back to the app.

Fixed:
- Undo of a speaker name does nothing after the transcript changed, so a name never moves to another person.
- "Fix Speakers" keeps the lines of the other side when their label was changed in Settings after the transcription.
- "Undo Match" keeps the people and the title that the user typed after the match.
- A title that is changed and taken back at once is not saved.
- Delete and the tag actions work only on selected meetings that the filter shows.
- In a Hebrew summary, a list item, quote or table cell that starts with an English word now reads from the right, with its full stops at the end. An English paragraph that starts with a Hebrew word reads from the left. The transcript does the same for a Hebrew line that starts with an English word.
- A Hebrew line with a link stays on the right, also when the link has a long address.
- The number of a Hebrew list item shows its full stop on the side of the text (".1").
- List items in a summary have more space between them than the lines of one item.
- A cloud transcription that ends while a transcription on this Mac runs no longer unloads the model that run uses: the idle timer waits until no local transcription runs.
- "Re-transcribe" while a new recording is still processed (for example while its summary is written) says that the meeting is still being processed, not "Already queued".
- A summary after a recording now uses your edited "default" prompt. Before, it used the built-in prompt.
- Microphone speech is no longer always labelled "You". Every backend, on this Mac or in the cloud, now uses the same rules:
  - In a call (speech on the meeting audio), the microphone is "You" and the meeting audio is "Them", as before.
  - In a meeting in a room (no speech on the meeting audio), microphone lines are labelled "Speaker".
  - With "Run diarization on mic when multiple speakers share it" on, the voices on the microphone are separated on this Mac as "Speaker 0", "Speaker 1", and so on. In a call with only you at the microphone, your lines stay "You". Before, only the WhisperKit backend used this setting. The separation runs on this Mac one meeting at a time and waits while you record, as other work on this Mac does. The progress row shows when it waits for the recording.
  - If the separation fails, the transcript is kept with the labels above. Before, the WhisperKit backend lost the transcript.
  - Existing transcripts keep their labels. To correct one, transcribe it again.
- A title or a note typed just before you open another meeting, close the window or quit is no longer lost.
- The preview line in the sidebar shows plain text, without marks such as "##" and "**", and skips a heading such as "Summary".
  - Existing transcripts keep their labels. To correct one, use Fix Speakers… or transcribe it again.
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
