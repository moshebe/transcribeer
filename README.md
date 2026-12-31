<div align="center">
  <img src="assets/logo-readme.png" width="120" alt="Transcribeer logo"/>
  <h1>Transcribeer 🍺</h1>
  <p><strong>Local-first meeting transcription and summarization for macOS</strong></p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15%2B-blue?logo=apple" alt="macOS 15+"/>
    <img src="https://img.shields.io/badge/Apple_Silicon-arm64-green" alt="Apple Silicon"/>
    <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"/>
  </p>
</div>

---

Transcribeer captures both sides of any call, transcribes with speaker labels, and optionally summarizes with an LLM — all running locally on your Mac. No cloud required. Zero Python dependencies.

## Features

- **Dual-source audio capture** — records microphone and system audio separately via Core Audio process tap + AVAudioEngine, then mixes to a single timeline
- **On-device transcription** — [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (CoreML, Apple Silicon optimized), Hebrew and multilingual
- **TinyASR** — a second on-device backend ([tinyasr](https://github.com/dkaraush/tinyasr)): 35 MB models for Hebrew and English, an hour of audio in less than a minute on the CPU (`[transcription] backend = "tinyasr"`). It labels your microphone and the other side of the call, with no further speaker separation
- **Other transcription backends** — Apple SpeechAnalyzer (macOS 26 or later), or cloud transcription with OpenAI or Gemini (`[transcription] backend`). Each needs its own credential; see [API Keys](#api-keys)
- **Speaker diarization** — who said what, via [SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) (Pyannote, on-device)
- **LLM summarization** — Ollama (local), OpenAI, Anthropic, or Gemini (via Google Cloud ADC)
- **Summaries on your subscription** — use a Claude, ChatGPT or Cursor subscription through the Claude Code, Codex or Cursor Agent command-line tool: no API key and no cost for each summary
- **Transcription on your Google plan** — `[transcription] backend = "gemini_subscription"` sends the audio to Gemini through the Antigravity CLI (`agy`), signed in with your Google account: no API key and no cost for each request. It counts against the plan's weekly Gemini limit, which a few hours of audio can use up; **Settings → Transcription** shows what remains
- **Streaming summaries** — live markdown preview as the LLM generates output
- **Custom summary profiles** — swap in a different prompt per session without touching config
- **Native SwiftUI menubar app** — start/stop recording from the menu bar, session browser, settings UI
- **Obsidian plugin** — auto-imports sessions into your vault as notes
- **AI assistants (MCP)** — a read-only MCP server lets Claude Desktop, Claude Code or Cursor answer questions about your meetings

## Tech Stack

| Layer | Technology |
|-------|-----------|
| Audio capture | Core Audio process tap + AVAudioEngine (Swift) |
| Transcription | [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (CoreML, on-device), [tinyasr](https://github.com/dkaraush/tinyasr) (Rust, on-device, Apache-2.0) |
| Diarization | [SpeakerKit](https://github.com/argmaxinc/argmax-oss-swift) (Pyannote, on-device) |
| Summarization | [Ollama](https://ollama.ai) (local), [OpenAI](https://openai.com), [Anthropic](https://anthropic.com), [Gemini](https://cloud.google.com/vertex-ai) |
| GUI | Native SwiftUI menubar app |
| Credentials | macOS Keychain (API keys stored securely per-service) |

## Requirements

- macOS 15 (Sequoia) or later
- Apple Silicon (arm64)

## Install

**Homebrew Cask (recommended):**

```bash
brew install --cask moshebe/pkg/transcribeer
```

This downloads the DMG (ad-hoc signed, not notarized), installs `Transcribeer.app` into `/Applications`, and handles future upgrades via `brew upgrade --cask transcribeer`.

To uninstall and remove all data:

```bash
brew uninstall --zap transcribeer
```

**DMG (direct download):**

Download `Transcribeer-<version>.dmg` from the [Releases](https://github.com/moshebe/transcribeer/releases) page, open it, and drag `Transcribeer.app` to `/Applications`. On first launch, right-click → Open to bypass Gatekeeper (ad-hoc signed, no Developer ID).

**From source:**

```bash
git clone https://github.com/moshebe/transcribeer.git
cd transcribeer
make dev        # builds GUI, registers as a launch agent
```

`make dev` (and `make start`/`make gui`) also copy the built app into `~/Applications/Transcribeer.app`, so you can find and launch it via Spotlight (⌘Space) instead of hunting for it in the menu bar or browsing into `gui/.build/`. A real copy is needed (not a symlink) because many dev setups exclude `~/dev`-style trees from Spotlight indexing — a symlink's target would still resolve into the excluded path.

## Auto-start on Login

Open **System Settings → General → Login Items** and add `Transcribeer.app` — from `~/Applications` if built from source, `/Applications` if installed via brew/DMG. The app has no login setting of its own.

## First Run

On first launch macOS will prompt for **Microphone** and **System Audio Recording** permissions. Both are required to capture both sides of a call. System Audio Recording can be enabled in **System Settings → Privacy & Security → System Audio Recording**.

Calendar access is optional. The app asks for it only if you turn on the calendar enricher in Settings.

On first transcription, WhisperKit and SpeakerKit models (~1.5 GB total) are downloaded automatically to `~/.transcribeer/models/`. This is a one-time download.

## GUI

```bash
make gui        # build the dev bundle (with DEV badge) + launch the menubar app
make logs       # stream live logs
```

Click the menubar icon to start/stop recording. The full pipeline (record → transcribe → summarize) runs automatically based on your `pipeline.mode` config.

Each session is stored as a folder under `~/.transcribeer/sessions/` containing:
- `audio.mic.m4a` — microphone recording (AAC)
- `audio.sys.m4a` — system audio recording (AAC)
- `timing.json` — per-stream start timestamps for timeline alignment
- `audio.m4a` — mixed output (AAC, 48 kHz, 128 kbps)
- `transcript.txt` — full transcript with speaker labels
- `summary.md` — LLM-generated summary

During recording and processing, the two source files are `audio.mic.caf` and `audio.sys.caf` (mono, original sample rate). When the pipeline finishes, it compresses each one to `.m4a` and deletes the `.caf`. A `.caf` stays if its compression fails.

### Meeting detection

The app detects a meeting when the microphone is in use for 5 seconds and a supported app is in a call:
Zoom, Slack (huddles in the desktop app), Microsoft Teams, FaceTime, Webex, Google Meet (installed as a Chrome app),
Tuple, Around, WhatsApp and Discord.
It then offers to record, or starts recording for the apps you select in **Settings → Auto-Record Apps**.

- Zoom counts only while its meeting window process runs.
- Slack counts only while a Slack process records the microphone and plays audio, which is a huddle.
  Slack open, or a voice or video clip, does not count. The huddle ends when Slack stops using audio.
- A Slack huddle in a browser is not detected as Slack.

## Configuration

Config is stored at `~/.transcribeer/config.toml`:

```toml
[pipeline]
mode = "record+transcribe+summarize"   # record-only | record+transcribe | record+transcribe+summarize
meeting_auto_record = false            # auto-start when a meeting is detected
meeting_auto_record_apps = ["us.zoom.xos"]  # bundle IDs allowed to auto-start

[transcription]
backend = "whisperkit"                  # whisperkit | tinyasr | speech_analyzer (macOS 26+) | openai | gemini | gemini_subscription
language = "auto"                      # auto, he, en, etc.
model = "openai_whisper-large-v3_turbo"
diarization = "pyannote"              # pyannote | none
num_speakers = 0                      # 0 = auto-detect

[summarization]
backend = "ollama"                    # ollama | openai | anthropic | gemini | claude_subscription | codex_subscription | cursor_subscription
model = "llama3"
ollama_host = "http://localhost:11434"
prompt_on_stop = false

[paths]
sessions_dir = "~/.transcribeer/sessions"

[audio]
input_device_uid = ""                  # empty = system default microphone
output_device_uid = ""                 # empty = system default output
aec = false                            # echo cancellation
self_label = "You"
other_label = "Them"
diarize_mic_multiuser = false          # run speaker diarization on mic track
```

### API Keys

Each feature needs one credential:

| Feature | Credential |
|---------|-----------|
| Summarization with Ollama | None |
| Summarization with OpenAI or Anthropic | API key |
| Summarization with Gemini | Google Cloud Application Default Credentials (ADC) |
| Summarization with a Claude subscription | [Claude Code](https://claude.com/claude-code) installed and signed in (`claude auth login`) |
| Summarization with a ChatGPT subscription | [Codex](https://github.com/openai/codex) installed and signed in (`codex login`) |
| Summarization with a Cursor subscription | [Cursor CLI](https://cursor.com/cli) (`cursor-agent`) installed and signed in (`cursor-agent login`) |
| Transcription with OpenAI | API key |
| Transcription with Gemini | Gemini API key (not ADC) |
| Transcription with a Google plan (`gemini_subscription`) | Antigravity CLI installed (`brew install --cask antigravity-cli`) and signed in with a Google account (`agy login`) |
| Transcription with WhisperKit, TinyASR or Apple SpeechAnalyzer | None |

API keys are stored in the **macOS Keychain**, never in the config file. Enter a key once in **Settings → Transcription** (cloud transcription) or **Settings → Summarization** (summaries). The OpenAI key is one Keychain entry that both features use. The Gemini transcription key is separate from the Gemini summarization credential.

If the Keychain has no key, the app reads an environment variable: `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, or `GEMINI_API_KEY` (`GOOGLE_API_KEY` also works for Gemini transcription).

Gemini summarization uses ADC. Run `gcloud auth application-default login` and select your project — the app reads credentials automatically.

## Summary Profiles

A profile is a Markdown file with a custom system prompt. Profiles let you get different summary styles without changing global config.

```bash
mkdir -p ~/.transcribeer/prompts
cat > ~/.transcribeer/prompts/standup.md <<'EOF'
Summarize this meeting as a concise standup update:
- What was discussed
- Decisions made
- Action items and owners
EOF
```

Select the profile with the **Profile** picker in the summary controls of a session in History.

## Obsidian Plugin

The plugin watches `~/.transcribeer/sessions/` and auto-imports new sessions into your vault as notes with YAML frontmatter and a collapsible transcript.

```bash
make obsidian-plugin OBSIDIAN_VAULT="/path/to/your/vault"
```

Then in Obsidian: **Settings → Community Plugins → enable Transcribeer**.

Each imported note includes:
- Date, tags, and source path in frontmatter
- The LLM summary as the note body
- The full transcript in a collapsible callout block

## AI Assistants (MCP)

`transcribeer-mcp` is a small MCP server that ships inside the app bundle. An AI assistant starts it and can then list, read and search your meetings. It reads the session folders only: it cannot record, change or delete anything. Nothing starts it until you add it to an assistant.

The assistant gets read access to **all** your meetings: titles, participants, notes, summaries and transcripts.

**Settings → Integrations → AI assistants (MCP)** shows the server path and copies the setup text for you. For a Homebrew or DMG install:

Claude Code:

```bash
claude mcp add transcribeer -- /Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp
```

Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`) or Cursor (`~/.cursor/mcp.json`):

```json
{
  "mcpServers": {
    "transcribeer": {
      "command": "/Applications/Transcribeer.app/Contents/MacOS/transcribeer-mcp",
      "args": []
    }
  }
}
```

Tools:

| Tool | What it does |
|------|--------------|
| `list_meetings` | Meetings newest first: id, title, start, duration, participants, whether a transcript and summary exist. Filters: date range, text in the title. Paged with `limit` and `cursor`. |
| `get_meeting` | One meeting: details, notes, summary. The transcript only when asked, in pages (`transcript_offset`, `transcript_max_chars`). |
| `search_meetings` | Case-insensitive search in titles, summaries and transcripts. Returns short snippets with timestamps. |

The server reads the app's sessions folder: `[paths] sessions_dir` in `~/.transcribeer/config.toml`, else `~/.transcribeer/sessions`. To use another folder, pass `--sessions-dir <folder>` or set `TRANSCRIBEER_SESSIONS_DIR`. Logs go to stderr. Run `transcribeer-mcp --help` for details.

## Building from Source

```bash
make gui-build      # build Swift GUI binary
make build-dev      # assemble .app bundle
make gui            # build + launch
make dev            # full dev install (GUI + launch agent)
make obsidian-plugin OBSIDIAN_VAULT=~/path/to/vault
```

## Recording Consent

> **You are solely responsible for complying with all applicable laws and regulations regarding the recording of conversations in your jurisdiction.** Many jurisdictions require the consent of all parties before a conversation may be recorded. Always obtain necessary consent before recording any meeting or call. The authors of this software accept no liability for misuse.

## License

MIT — see [LICENSE](LICENSE).
