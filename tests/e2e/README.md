# End-to-end verification

Run `make e2e` from the repository root before a feature ships. It needs no
API keys, no TCC permission and no audio hardware. CI runs the same command in
`.github/workflows/e2e.yml`.

`make e2e` runs these gates in order:

1. Pipeline gate (fast, also part of `swift test`)
2. Speech fixture gate (downloads a small model once)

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
