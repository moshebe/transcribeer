# End-to-end verification

Run `make e2e` from the repository root before a feature ships. It needs no
API keys, no TCC permission and no audio hardware. CI does not run it by
default. To run it in CI, add the `run-e2e` label to the pull request or run
`gh workflow run e2e.yml --ref <branch>`.

`make e2e` runs these gates in order:

1. Session format contracts (fast, also part of `swift test`)
2. Pipeline gate (fast, also part of `swift test`)
3. MCP server gate (`TranscribeerMCPTests`, also part of `swift test`)
4. Speech fixture gate (downloads a small model once)

Steps 1 to 3 run as one `swift test --filter` call. It also runs the word error
rate unit tests (`TranscribeerE2ETests`). Step 4 is `swift run TranscribeerE2E`.

## Session format contracts

`sessions/` holds session folders pinned as app versions wrote them:

- `v0.3-two-source/`: every `meta.json` key the app writes today (name and its
  source, notes, recording times, language, participants, calendar event,
  transcription and summary usage), `timing.json`, `transcript.txt` with a
  line past 99 minutes, `summary.md` and `description.txt`.
- `v0.4-calendar-choice/`: only `meta.json`: a calendar event the user picked
  (`matched_at: user`) with `organizer_name`, `location` and the cleaned
  `agenda`, the `calendar_in_summary` switch, and `people_edits` (people the
  user added, removed and renamed). Older builds ignore the new keys.
- `v0.4-tags/`: tags with their sources and a removed tag (`tags`,
  `tag_sources`, `removed_tags`), one other participant and one invitee,
  so the `1:1` rule gives the pinned rule tag.
- `v0.4-speakers/`: a meeting in a room (microphone only): `segments.json`
  (version 1: source, start, end and text of each segment before the lines
  were labelled and joined), `Speaker 0` / `Speaker 1` labels in
  `transcript.txt`, and `speaker_names` in `meta.json`.
- `v0.1-python/`: a session from the Python version: `meta.json` with only
  `name`, `tags` and `notes`; `Speaker 1` / `???` labels; Whisper special
  tokens and a wrapped line in the transcript; no `timing.json`.

`gui/Tests/TranscribeerTests/SessionFormatContractTests.swift` checks two
directions:

- Read: History (`SessionManager`), the transcript parser and the timing
  reader still load every pinned field. Edits keep keys the app does not know.
- Write: the current writers produce the pinned `meta.json`, `timing.json`,
  `transcript.txt` and `segments.json`. A renamed key fails here, so a new session still
  loads in an older build, the Obsidian plugin and scripts.

If you change the format on purpose, keep reading the old shape and add a new
pinned folder. Do not edit a pinned file to make a test pass.

Additions that the pinned folders do not hold, and that older readers ignore:

- `meta.json` key `last_failure` (`stage`, `message`, `failed_at`): the last
  failed transcription or summary, until the user dismisses it or a later run
  of that stage succeeds.
- `previous/`: the result from before the last successful re-transcribe or
  regenerate (`transcript.txt` or `summary.md` + `description.txt`, and
  `transcription.json` / `summarization.json` with the `meta.json` fields of
  that result). History's "Restore Previous" swaps it with the current one.

## MCP server gate

`gui/Tests/TranscribeerMCPTests` tests `transcribeer-mcp`, the read-only MCP
server. It reads the pinned folders in `sessions/` and has three layers:

- Reader tests on the pinned sessions. `SessionStore` must read each one as
  `SessionManager` does.
- Protocol tests that call `MCPServer.handle(line:)` in the same process.
- `MCPProcessTests` starts the built `transcribeer-mcp` over pipes. `swift test`
  builds it first.

Run it alone: `cd gui && swift test --filter TranscribeerMCPTests`.

## Pipeline gate

`gui/Tests/TranscribeerTests/PipelineE2ETests.swift` starts a session folder
with real audio and calls `PipelineRunner.processSession`, the code that runs
after a recording stops. Cloud transcription (OpenAI backend) and the summary
LLM (Ollama backend, which is OpenAI-compatible) both talk to
`MockOpenAIServer`, a small HTTP server on 127.0.0.1 built on the Network
framework. Chunking, upload, retry, merge, formatting, summary streaming and
metadata writes are all app code.

It checks:

- `transcript.txt`: one line per source, labels `You` and `Them`
- `summary.md` and `description.txt`: the streamed LLM text
- `meta.json` (through `SessionManager.sessionDetail`): language, transcription
  and summary backend, model, audio length and token counts
- the requests: one upload per source with the API key and the model, the
  transcript in the summary prompt
- retry: a chunk that gets HTTP 503 twice, then succeeds, still gives a
  transcript; a chunk that fails every attempt gives the error state and no
  transcript
- result safety (`PipelineE2ETests+ResultSafety.swift`): on a session that
  already has a transcript and a summary, a failed, cancelled or empty
  re-transcribe or regenerate keeps the old files and `meta.json` fields; a
  successful one keeps the old result in `previous/`, and restore swaps it
  back; a failure is recorded in `meta.json`

Run it alone: `cd gui && swift test --filter PipelineE2ETests` (under 1 s).

Seams in production code, both for headless runs:

- `CloudTranscriptionService.environment`: the OpenAI endpoint, the retry
  policy and an optional API key. The app uses `.live`; the test points it at
  the mock, a 10 ms backoff and a fake key, so no Keychain read happens.
- `NotificationManager` posts only from an `.app` bundle.
  `UNUserNotificationCenter` raises an exception in a process without one.

## Speech fixture gate

`make e2e` runs every folder in `fixtures/` through the transcription code the
app uses for a local session: `DualSourceTranscriber` → `ChunkedTranscriber` →
WhisperKit, then `TranscriptFormatter`. The runner is the `TranscribeerE2E`
target in `gui/`. It computes the word error rate (WER) with a word-level
Levenshtein distance and fails a fixture when its WER is above `maxWER`.

- Model: `openai_whisper-tiny` (73 MB). The first run downloads it into
  `~/.transcribeer/models`, the cache the app uses. Set another model with
  `make e2e E2E_MODEL=<name>`; the limits are set for tiny.
- WER: both texts are lowercased, punctuation becomes a word break, and
  combining marks (Hebrew niqqud) are dropped. Then the word edit distance is
  divided by the number of reference words.
- Speakers: the gate also computes the WER of the words each speaker label got.
  A line with the wrong label counts as an error for both labels. A label that
  the fixture does not expect fails the fixture.

Run one fixture:

```bash
cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --filter two_source
```

`make e2e` then runs the same fixtures through the TinyASR backend
(`TinyASRTranscriber`), once with each fixture's language and once with
automatic language detection:

```bash
cd gui && swift run TranscribeerE2E --fixtures ../tests/e2e/fixtures --engine tinyasr --language auto
```

The first run downloads the TinyASR models (about 80 MB) into
`~/.transcribeer/models/tinyasr`.

### Fixture layout

```
fixtures/<name>/
  fixture.json   {"language": "en", "maxWER": 0.15, "source": "..."}
  expected.txt   one "Label: text" line per turn, in time order
  audio.m4a                       one source (label "Speaker"), or the mix
  audio.mic.m4a + audio.sys.m4a   two sources (labels "You" and "Them")
  timing.json                     stream start times for two sources
```

The audio files have the names a real session uses. The runner copies them
into a temporary session folder, so the app code sees a normal session.

### Change or add a fixture

1. Edit `scripts/make_e2e_fixtures.py`.
2. Run `uv run --no-project scripts/make_e2e_fixtures.py` (macOS only: it uses
   `say` and `afconvert`).
3. Run `make e2e` and set `maxWER` a little above the measured WER.

Keep fixtures short (under 40 s) and small (under 200 KB each).

## Other tools in this folder

- `TranscribeCLI/` and `compare.py`: a manual Hebrew quality check. It calls
  WhisperKit directly (not the app code) and asks an LLM to judge the result,
  so it needs `ANTHROPIC_API_KEY`. It is not part of `make e2e`.
