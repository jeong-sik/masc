#!/usr/bin/env python3
"""Write a new original instrumental demo catalog for the station. Needs numpy."""

import argparse
from functools import lru_cache
from pathlib import Path
import wave

import numpy as np

RATE = 44100
# ID, title, style, tempo, tonic, harmonic rhythm, lead pattern (half beats).
TUNES = [
    ("orbit", "유리 위의 달", "ambient", 76, 48, [0, 5, -3, 2], [0, 3, 7]),
    ("rain", "소나기 뒤의 골목", "funk", 104, 50, [0, 2, 0, 7], [0, 1, 4, 6, 7]),
    ("window", "손바닥 정원", "folk", 93, 45, [0, 3, 8, 5], [0, 2, 3, 5, 6]),
    ("platform", "막차는 파랗다", "soul", 84, 46, [0, -2, 5, 3], [0, 3, 4, 7]),
    ("postcard", "주소 없는 엽서", "jazz", 108, 48, [2, 7, 0, -3], [1, 3, 5, 6]),
]


@lru_cache(None)
def note(midi, patch):
    seconds = {"bass": 0.78, "keys": 2.1, "pad": 5.4, "lead": 1.7, "kick": 0.38,
               "snare": 0.22, "hat": 0.12}[patch]
    t = np.arange(round(RATE * seconds)) / RATE
    phase = 2 * np.pi * t * 440 * 2 ** ((midi - 69) / 12)
    decay, attack = 3.5, 0.012
    match patch:
        case "pad":
            decay, attack = 0.51, 0.5
            signal = 0.5 * (np.sin(phase * 1.001) + np.sin(phase * 0.999)) + 0.12 * np.sin(2 * phase)
        case "lead":
            signal = np.sin(phase + 0.35 * np.sin(phase * 2) * np.exp(-6 * t)) + 0.21 * np.sin(phase * 2.004)
        case "keys":
            signal = np.sin(phase) + 0.31 * np.sin(phase * 2.001) + 0.14 * np.sin(phase * 3.001)
        case "bass":
            signal = np.sin(phase) + 0.27 * np.sin(phase * 2)
        case "kick":
            signal = np.sin(2 * np.pi * (50 * t + 2.2 * (1 - np.exp(-44 * t))))
            attack, decay = 0.001, 11
        case "snare" | "hat":
            noise = np.random.default_rng(170).uniform(-1, 1, len(t))
            signal = np.diff(noise, prepend=0) if patch == "hat" else 0.7 * noise + 0.25 * np.sin(phase)
            attack, decay = 0.001, 42 if patch == "hat" else 19
    return (signal * np.exp(-decay * t) * np.minimum(1, t / attack)
            * np.minimum(1, (seconds - t) / 0.08)).astype(np.float32)


def compose(path, genre, bpm, key, roots, pattern):
    beat = RATE * 60 / bpm
    bars = 64
    data = np.zeros((round(beat * 4 * bars), 2), dtype=np.float32)
    motif = (0, 2, 1, 3, 2, 4, 1, 0)

    def add(position, pitch, patch, volume, pan=0):
        start = round((bar * 4 + position) * beat)
        sample = note(pitch, patch)[:len(data) - start] * volume
        track = data[start:start + len(sample)]
        track[:, 0] += sample * (1 - pan)
        track[:, 1] += sample * (1 + pan)

    for bar in range(bars):
        verse = bar // 8
        root = key + roots[bar % 4]
        bridge = verse in (3, 6)
        if bridge:
            root += 5
        third = 3 if bar % 4 in (0, 3) else 4
        chord = (0, third, 7, 10 if third == 3 else 11, 14)
        for i, offset in enumerate(chord):
            if genre == "ambient" or verse in (0, 3, 6, 7):
                add(0, root + offset, "pad", 0.063, (-1)**i * 0.36)
            pluck = i / 2 if genre == "folk" else i / 60
            add(pluck, root + offset, "keys", 0.083, 0.08 * (i - 2))
            if genre in ("jazz", "funk", "soul") and verse not in (0, 7):
                add(2.5, root + offset, "keys", 0.054, -0.18)
        if 4 <= bar < bars - 4:
            add(0, root - 12, "bass", 0.27)
            add(2.5 if genre == "funk" else 2, root - (5 if bar % 2 else 12), "bass", 0.22)
            for i, pulse in enumerate(pattern):
                offset = motif[(i + (bar // 2) % 4 + verse) % len(motif)]
                pitch = root + 12 + chord[offset]
                add(pulse / 2, pitch, "lead", 0.087, -0.2)
                add(pulse / 2 + 0.375, pitch, "lead", 0.025, 0.45)
        if genre != "ambient" and verse not in (0, 3, 7):
            for kick in ((0, 1.5, 2.5) if genre == "funk" else (0, 2)):
                add(kick, 35, "kick", 0.36)
            for hit in (1, 3):
                add(hit, 54, "snare", 0.16)
            for hit in range(8):
                swing = 0.135 if hit % 2 and genre in ("soul", "jazz") else 0
                add(hit / 2 + swing, 70, "hat", 0.042 if hit % 2 else 0.023, 0.28)
    fade = 3 * RATE
    data[-fade:] *= np.linspace(1, 0, fade)[:, None]
    with wave.open(str(path), "wb") as sink:
        sink.setparams((2, 2, RATE, 0, "NONE", "PCM"))
        sink.writeframes((np.tanh(data * 1.6) * 30000).astype("<i2").tobytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    folder = parser.parse_args().folder
    if folder.exists():
        parser.error("Choose a new directory. Existing files are never replaced.")
    folder.mkdir(mode=0o700, parents=True)
    with (folder / "tracks.toml").open("x", encoding="utf-8") as catalog:
        for name, title, genre, *score in TUNES:
            compose(folder / f"{name}.wav", genre, *score)
            print(f'[[tracks]]\nid = "{name}"\ntitle = "{title}"\nartist = "주파수 24"\n'
                  f'genre = "{genre}"\nfile = "{name}.wav"\n', file=catalog)


if __name__ == "__main__":
    main()
