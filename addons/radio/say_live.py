#!/usr/bin/env python3
"""Render one approved spoken line to WAV on stdout via an installed Supertonic model."""

import argparse
from io import BytesIO
from pathlib import Path
import sys
import wave

import numpy as np
from supertonic import TTS


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--style", required=True)
    parser.add_argument("--lang", default="ko")
    parser.add_argument("--threads", type=int)
    args = parser.parse_args()
    words = sys.stdin.buffer.read().decode("utf-8").strip()
    if not words:
        raise SystemExit(2)
    options = {"intra_op_num_threads": args.threads, "inter_op_num_threads": 1} if args.threads else {}
    tts = TTS(model_dir=str(args.model), auto_download=False, **options)
    style = tts.get_voice_style(args.style)
    audio, _ = tts.synthesize(words, style, lang=args.lang, speed=1.05, total_steps=6)
    samples = np.clip(audio[0], -1.0, 1.0)
    pcm = (samples * 32767).astype("<i2").tobytes()
    out = BytesIO()
    with wave.open(out, "wb") as stream:
        stream.setnchannels(1)
        stream.setsampwidth(2)
        stream.setframerate(tts.sample_rate)
        stream.writeframes(pcm)
    sys.stdout.buffer.write(out.getvalue())


if __name__ == "__main__":
    main()
