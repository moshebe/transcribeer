# End-to-end verification

Run `make e2e` from the repository root before a feature ships. It needs no
API keys, no TCC permission and no audio hardware. CI runs the same command in
`.github/workflows/e2e.yml`.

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
  audio.m4a                       one source (label "Speaker"), or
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
