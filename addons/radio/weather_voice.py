"""Local Korean radio closings. Run with the installed voice environment.

The parent supplies only KMA readings, never a listener's position or choice.
Generate every city in one model session and fit each closing to one clock.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import subprocess
import sys

import numpy as np
from supertonic import TTS


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--ffmpeg", required=True)
    args = parser.parse_args()
    jobs = json.load(sys.stdin)
    # Leave the other cores to the live clock and on-air voices. Sharing
    # each short sentence between threads can stall on a busy station.
    tts = TTS(model_dir=str(args.model), auto_download=False,
              intra_op_num_threads=1, inter_op_num_threads=1)
    style = tts.get_voice_style("F1")
    for code, words in jobs.items():
        if not code.isascii() or not code.isdecimal():
            raise ValueError("Expected a station number")
        audio, _ = tts.synthesize(words, style, lang="ko", speed=1.05, total_steps=6)
        samples = audio[0]
        if not np.isfinite(samples).all():
            continue
        active = np.flatnonzero(np.abs(samples) > 0.004)
        if not len(active):
            continue
        guard = tts.sample_rate // 7
        samples = samples[max(0, active[0] - guard):active[-1] + guard]
        seconds = len(samples) / tts.sample_rate
        if not 2.0 <= seconds <= 11:
            continue
        gain = min(0.92 / np.max(np.abs(samples)), 0.09 / np.sqrt(np.mean(samples ** 2)))
        pcm = (np.clip(samples * gain, -1, 1) * 32767).astype("<i2").tobytes()
        # Keep the voice natural and pad the difference. Never cut a sentence.
        tempo = max(0.86, seconds / 6.7)
        path = args.output / f"{code}.mp3"
        part = path.with_suffix(".part.mp3")
        subprocess.run([
            args.ffmpeg, "-nostdin", "-v", "error", "-f", "s16le", "-ar", str(tts.sample_rate),
            "-ac", "1", "-i", "-", "-af", f"atempo={tempo:.6f},apad=whole_dur=7.2",
            "-ar", "44100", "-ac", "1", "-b:a", "96k", "-reservoir", "0",
            "-write_xing", "0", "-id3v2_version", "0", "-map_metadata", "-1",
            str(part),
        ], input=pcm, capture_output=True, check=True, timeout=20)
        part.replace(path)
        print(code, flush=True)


if __name__ == "__main__":
    main()
