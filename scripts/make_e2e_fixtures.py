#!/usr/bin/env python3
"""Regenerate the speech fixtures in tests/e2e/fixtures.

The fixtures are committed, so run this only to change or add one:

    uv run --no-project scripts/make_e2e_fixtures.py

Needs macOS: it uses `say` (voices Samantha, Daniel, Carmit) and `afconvert`.
The audio is synthetic speech, so it has no license restrictions. The
ivrit.ai fixture is converted from test-samples/ivrit-ai (see its README).
"""

from __future__ import annotations

import array
import json
import shutil
import subprocess
import sys
import tempfile
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "tests" / "e2e" / "fixtures"
RATE = 16_000
# Silence between two turns of a conversation, in seconds.
GAP = 0.8
# Session start of the system stream relative to the mic stream. Real
# captures start the two streams a little apart; timing.json records it.
SYS_START_DELAY = 0.25
MIC_EPOCH = 1_766_000_000.0


def say_wav(text: str, voice: str, out: Path) -> None:
    subprocess.run(
        ["say", "-v", voice, "-o", str(out), f"--data-format=LEI16@{RATE}", text],
        check=True,
    )


def read_frames(path: Path) -> bytes:
    with wave.open(str(path), "rb") as w:
        assert w.getframerate() == RATE and w.getnchannels() == 1 and w.getsampwidth() == 2
        return w.readframes(w.getnframes())


def silence(seconds: float) -> bytes:
    return b"\x00\x00" * int(seconds * RATE)


def write_wav(path: Path, frames: bytes) -> None:
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames)


def mix(mic: bytes, sys_track: bytes, sys_offset_samples: int) -> bytes:
    """Sum the two tracks on the mic timeline, clipped to 16 bits."""
    a = array.array("h", mic)
    b = array.array("h", sys_track)
    out = array.array("h", a)
    out.extend([0] * max(0, sys_offset_samples + len(b) - len(out)))
    for i, sample in enumerate(b):
        j = i + sys_offset_samples
        out[j] = max(-32768, min(32767, out[j] + sample))
    return out.tobytes()


def to_m4a(wav: Path, m4a: Path) -> None:
    """AAC-LC mono at 32 kbps keeps a 30 s clip near 120 KB."""
    subprocess.run(
        ["afconvert", "-f", "m4af", "-d", "aac", "-b", "32000", "-c", "1", str(wav), str(m4a)],
        check=True,
    )


def write_fixture(name: str, meta: dict, expected: list[tuple[str, str]]) -> Path:
    folder = FIXTURES / name
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    (folder / "fixture.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False) + "\n")
    lines = [f"{label}: {text}" for label, text in expected]
    (folder / "expected.txt").write_text("\n".join(lines) + "\n")
    return folder


def single_source(name: str, voice: str, language: str, sentences: list[str], max_wer: float, tmp: Path) -> None:
    text = " ".join(sentences)
    folder = write_fixture(
        name,
        {"language": language, "maxWER": max_wer, "source": f"macOS say, voice {voice}"},
        [("Speaker", text)],
    )
    wav = tmp / f"{name}.wav"
    say_wav(text, voice, wav)
    to_m4a(wav, folder / "audio.m4a")


def two_source(name: str, turns: list[tuple[str, str]], max_wer: float, tmp: Path) -> None:
    """Build mic and system tracks that take turns, like a two-person call.

    `turns` holds (label, text); label "You" goes to the mic track with the
    Daniel voice, "Them" goes to the system track with the Samantha voice.
    """
    voices = {"You": "Daniel", "Them": "Samantha"}
    tracks = {"You": bytearray(), "Them": bytearray()}
    # Byte position on the shared timeline, which starts with the mic track.
    # The system track starts SYS_START_DELAY later, so its own position is
    # the timeline position minus that delay.
    start_bytes = {"You": 0, "Them": int(SYS_START_DELAY * RATE) * 2}
    cursor = start_bytes["Them"]
    for index, (label, text) in enumerate(turns):
        clip = tmp / f"{name}-{index}.wav"
        say_wav(text, voices[label], clip)
        frames = read_frames(clip)
        track = tracks[label]
        track.extend(b"\x00" * (cursor - start_bytes[label] - len(track)))
        track.extend(frames)
        cursor += len(frames) + len(silence(GAP))
    # Pad both tracks so they end together.
    for label, track in tracks.items():
        track.extend(b"\x00" * (cursor - start_bytes[label] - len(track)))
    mic, sys_track = tracks["You"], tracks["Them"]

    folder = write_fixture(
        name,
        {
            "language": "en",
            "maxWER": max_wer,
            "source": "macOS say, voices Daniel (mic) and Samantha (system)",
        },
        turns,
    )
    for source, frames in (("mic", mic), ("sys", sys_track)):
        wav = tmp / f"{name}-{source}.wav"
        write_wav(wav, bytes(frames))
        to_m4a(wav, folder / f"audio.{source}.m4a")
    # A real session also has the mixed recording; History reads its length.
    mixed_wav = tmp / f"{name}-mixed.wav"
    write_wav(mixed_wav, mix(mic, sys_track, start_bytes["Them"] // 2))
    to_m4a(mixed_wav, folder / "audio.m4a")
    timing = {
        "micStartEpoch": MIC_EPOCH,
        "sysStartEpoch": MIC_EPOCH + SYS_START_DELAY,
        "sysDeclaredSampleRate": 48000,
        "sysEffectiveSampleRate": 48000,
    }
    (folder / "timing.json").write_text(json.dumps(timing, indent=2, sort_keys=True) + "\n")


def speech_gap_speech(name: str, voice: str, language: str, parts: tuple[str, str], gap: float,
                      max_wer: float, tmp: Path) -> None:
    """One source: a sentence, `gap` seconds of digital silence, a sentence.

    A gap of 30 s or more fills a whole Whisper window with silence, where the
    model tends to loop or invent stock phrases. Nothing may appear there.
    """
    folder = write_fixture(
        name,
        {"language": language, "maxWER": max_wer, "source": f"macOS say, voice {voice}, {gap:g} s of digital silence"},
        [("Speaker", parts[0]), ("Speaker", parts[1])],
    )
    frames = bytearray()
    for index, text in enumerate(parts):
        clip = tmp / f"{name}-{index}.wav"
        say_wav(text, voice, clip)
        frames.extend(read_frames(clip))
        if index == 0:
            frames.extend(silence(gap))
    wav = tmp / f"{name}.wav"
    write_wav(wav, bytes(frames))
    to_m4a(wav, folder / "audio.m4a")


def ivrit_sample(tmp: Path) -> None:
    source = ROOT / "test-samples" / "ivrit-ai" / "sample_30s_he.wav"
    reference = (ROOT / "test-samples" / "ivrit-ai" / "sample_30s_he.txt").read_text().split()
    folder = write_fixture(
        "he_ivrit_podcast",
        {
            "language": "he",
            "maxWER": 0.80,
            "source": "ivrit.ai audio-v2-40s sample 00029c29 (ivrit.ai License), see test-samples/ivrit-ai",
        },
        [("Speaker", " ".join(reference))],
    )
    to_m4a(source, folder / "audio.m4a")


def he_speech_gap_speech(tmp: Path) -> None:
    speech_gap_speech(
        "he_speech_gap_speech",
        "Carmit",
        "he",
        ("בוקר טוב, נתחיל בסקירת התקציב.", "טוב, נחזור למספרים של הרבעון."),
        gap=30.0,
        max_wer=0.75,
        tmp=tmp,
    )


def main() -> int:
    if sys.platform != "darwin":
        print("make_e2e_fixtures.py needs macOS (say, afconvert)", file=sys.stderr)
        return 1
    with tempfile.TemporaryDirectory() as raw:
        tmp = Path(raw)
        single_source(
            "en_single_standup",
            "Samantha",
            "en",
            [
                "Good morning everyone, this is the weekly status meeting.",
                "Yesterday we finished the billing report and fixed two bugs in the export screen.",
                "Today I will review the design document and update the release notes.",
                "There are no blockers right now.",
            ],
            max_wer=0.10,
            tmp=tmp,
        )
        two_source(
            "en_two_source_call",
            [
                ("You", "Hi Sarah, thanks for joining the call today."),
                ("Them", "Hello, happy to be here. Shall we start with the budget?"),
                ("You", "Yes, the budget for the next quarter is ready for review."),
                ("Them", "Great, please send it to me before Friday."),
            ],
            max_wer=0.15,
            tmp=tmp,
        )
        single_source(
            "he_single_carmit",
            "Carmit",
            "he",
            [
                "בוקר טוב לכולם, זאת פגישת הצוות השבועית.",
                "אתמול סיימנו את הדוח החודשי ותיקנו שתי תקלות.",
                "היום אני אבדוק את המסמך ואעדכן את הלקוח.",
            ],
            max_wer=0.75,
            tmp=tmp,
        )
        ivrit_sample(tmp)
        he_speech_gap_speech(tmp)
    for path in sorted(FIXTURES.rglob("*")):
        if path.is_file():
            print(f"{path.stat().st_size:>8}  {path.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
