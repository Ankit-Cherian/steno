#!/usr/bin/env python3
"""Checks that a recording longer than one 30-second window keeps its words.

Before the helper used timestamps on long recordings, Whisper stopped writing
partway through the first window and moved on a full 30 seconds, so the end of
the sentence it was writing was lost.

It also checks recordings that start in the middle of a sentence. With a prompt
in front of the audio, Whisper could start writing several sentences late.

A long pause must stay empty. Whisper likes to write "Thanks for watching!" there.
"""
from __future__ import annotations

import argparse
import array
import importlib.util
import json
import math
import random
import re
import subprocess
import sys
import uuid
import wave
from pathlib import Path

PROTOCOL = Path(__file__).with_name("test-whisper-runtime-helper-v2.py")
SPEC = importlib.util.spec_from_file_location("steno_helper_protocol", PROTOCOL)
protocol = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = protocol
SPEC.loader.exec_module(protocol)

SENTENCES = (
    "I wanted to write down what we agreed this morning before I forget the details.",
    "The first thing is that the kitchen will be closed for two weeks while the floor is replaced.",
    "Everyone who usually eats there can use the room next to the library instead.",
    "Second, the front door is going to be painted, so please use the side entrance until the paint is dry.",
    "I know that is a longer walk for some of you, and I am sorry about that.",
    "Third, the garden team needs three more people on Saturday, mostly to move soil and plant the new trees.",
)
# The sentence spoken as the first window ends.
BOUNDARY_WORDS = "the side entrance until the paint is dry"
LAST_WORDS = "three more people on saturday"

NOTES = (
    "Joanna on October ninth at three PM to choose the songs.",
    "Everybody liked the new hall better, so that part is settled.",
    "Can you, like, send me the code for the storage room?",
    "It should be written on the back of the green folder.",
    "I started learning the cello in September, and right now I practice about twenty minutes a day.",
    "Can you write me a six week schedule that gets me through the first book without, you know, hurting my wrist?",
    "I can only practice on weekdays, and Fridays have to be a short session.",
    "Hello everyone, a quick update on the garden project, since a few of you asked on Sunday.",
    "We planted the last of the trees this morning.",
)
# Words from each sentence after the first, which the recording starts inside.
NOTES_WORDS = (
    "that part is settled", "the storage room", "the green folder", "learning the cello", "hurting my wrist",
    "a short session", "asked on sunday", "the trees this morning",
)
# Seconds cut from the start. Each leaves a little more than one window.
LATE_STARTS = (1.2, 1.8)


def room(seconds: float, loudness: int, breathes: bool) -> bytes:
    """A quiet room, or someone breathing in it. The same every time."""
    noise = random.Random(7)
    samples = array.array("h")
    for index in range(int(seconds * protocol.SAMPLE_RATE_HZ)):
        breath = max(0.0, math.sin(math.tau * index / protocol.SAMPLE_RATE_HZ / 4)) ** 2 if breathes else 1
        samples.append(int(max(-32_768, min(32_767, noise.gauss(0, loudness) * breath))))
    return samples.tobytes()


def words(text: str) -> str:
    return " ".join(re.findall(r"[a-z0-9']+", text.lower()))


def read_pcm(path: Path) -> bytes:
    return protocol.read_public_audio_fixture(path).pcm


def write_wave(path: Path, pcm: bytes) -> Path:
    with wave.open(str(path), "wb") as output:
        output.setparams((1, 2, protocol.SAMPLE_RATE_HZ, 0, "NONE", "not compressed"))
        output.writeframes(pcm)
    return path


def transcribe(helper: Path, model: Path, audio: Path, **options: object) -> dict:
    process = protocol.Helper(helper, model, protocol.VERSION_2, use_vad="vad_model" in options)
    try:
        request = uuid.uuid4().bytes
        process.send(protocol.Frame(
            protocol.TRANSCRIBE, request, 1,
            # The app decodes with a beam of five.
            protocol.one_shot_configuration(audio, beam_size=5, best_of=5, **options)))
        result = process.expect(protocol.RESULT, request, 1, timeout=protocol.inference_timeout())
        decoded = protocol.require_rich_result(result.payload)
        process.shutdown()
        return decoded
    finally:
        process.terminate()


def text_of(result: dict) -> str:
    return "".join(segment["text"] for segment in result["transcription"])


def require_no_markers(result: dict) -> None:
    protocol.require("<|" not in text_of(result) and "[_" not in text_of(result), "a marker reached the text")
    for segment in result["transcription"]:
        for token in segment["tokens"]:
            protocol.require(
                not token["text"].startswith("[_"), f"timestamp {token['text']} reached the tokens")


def speak(text: str, path: Path, *options: str) -> bytes:
    subprocess.run(
        ["say", *options, "-o", str(path), "--file-format=WAVE", "--data-format=LEI16@16000", text], check=True)
    return read_pcm(path)


def main() -> int:
    parser = argparse.ArgumentParser()
    for name in ("helper", "model", "vad_model", "jfk", "directory"):
        parser.add_argument(f"--{name.replace('_', '-')}", required=True, type=Path)
    parser.add_argument("--voice", default="Samantha")
    arguments = parser.parse_args()
    protocol.VAD_MODEL = arguments.vad_model.resolve()

    pause = b"\0\0" * (protocol.SAMPLE_RATE_HZ // 2)
    speech = speak(" ".join(SENTENCES), arguments.directory / "speech.wav", "-v", arguments.voice, "-r", "150")
    pcm = read_pcm(arguments.jfk) + pause + speech
    long_recording = write_wave(arguments.directory / "long.wav", pcm)
    seconds = len(pcm) / 2 / protocol.SAMPLE_RATE_HZ
    protocol.require(35 < seconds < 60, f"the recording should span two windows, but lasts {seconds:.1f} s")

    failures = []
    for name, options in (
        ("no terms", {}),
        ("with terms", {"prompt": "Garden.",
                        "vocabulary_prompt": "Kubernetes."}),
    ):
        try:
            result = transcribe(arguments.helper, arguments.model, long_recording, **options)
            heard = words(text_of(result))
            for expected in (BOUNDARY_WORDS, LAST_WORDS):
                protocol.require(expected in heard, f"lost {expected!r}; heard {heard!r}")
            require_no_markers(result)
            if options:
                # "garden" is a prompt label that is really spoken, after the
                # first window. The echo check must find the window it is in and
                # hear the word in that audio.
                windows = result.get("verification", {}).get("windows", [])
                protocol.require(
                    any(window["seek"] > 0 and window["decision"].startswith("accepted") for window in windows),
                    f"the later window skipped the echo check: {json.dumps(windows)}")
                protocol.require("kubernetes" not in heard, "wrote a term nobody said")
                print("echo check: " + ", ".join(
                    f"window at {window['seek'] / 100:.2f} s {window['decision']}" for window in windows))
            print(f"PASS long recording, {name}")
        except Exception as error:  # report every case
            failures.append(name)
            print(f"FAIL long recording, {name}: {error}", file=sys.stderr)

    notes = speak(" ".join(NOTES), arguments.directory / "notes.wav", "-v", arguments.voice)
    for start in LATE_STARTS:
        name = f"recording that starts {start} s into a sentence"
        try:
            late = write_wave(
                arguments.directory / "late.wav", notes[int(start * protocol.SAMPLE_RATE_HZ) * 2:])
            heard = words(text_of(transcribe(
                arguments.helper, arguments.model, late, prompt="Garden.", vocabulary_prompt="Kubernetes.")))
            lost = [expected for expected in NOTES_WORDS if expected not in heard]
            protocol.require(not lost, f"lost {lost}; heard {heard!r}")
            repeated = [expected for expected in NOTES_WORDS if heard.count(expected) > 1]
            protocol.require(not repeated, f"wrote {repeated} twice; heard {heard!r}")
            print(f"PASS {name}")
        except Exception as error:  # report every case
            failures.append(name)
            print(f"FAIL {name}: {error}", file=sys.stderr)

    # As people have it, with voice detection on.
    before, after = (
        speak(text, arguments.directory / "part.wav", "-v", arguments.voice, "-r", "150")
        for text in (" ".join(SENTENCES[:2]), SENTENCES[4]))
    spoken = set(words(" ".join(SENTENCES)).split())
    for name, quiet in (
        ("silence", bytes(2 * protocol.SAMPLE_RATE_HZ * 40)),
        ("a noisy room", room(40, 60, breathes=False)),
        ("breathing", room(40, 120, breathes=True)),
    ):
        try:
            for place, pcm in (("in the middle", before + quiet + after), ("at the end", before + quiet)):
                paused = write_wave(arguments.directory / "paused.wav", pcm)
                heard = words(text_of(transcribe(
                    arguments.helper, arguments.model, paused, vad_model=protocol.VAD_MODEL))).split()
                protocol.require(len(heard) > 20, f"lost the speech around it; heard {heard}")
                invented = [word for word in heard if word not in spoken]
                protocol.require(not invented, f"{place}: wrote {invented}, which nobody said")
            print(f"PASS 40 seconds of {name}")
        except Exception as error:  # report every case
            failures.append(name)
            print(f"FAIL 40 seconds of {name}: {error}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
