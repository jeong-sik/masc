#!/usr/bin/env python3
"""Render one approved spoken line to WAV on stdout via an installed Supertonic model."""

import argparse
from io import BytesIO
import json
from pathlib import Path
import sys
import wave

import numpy as np
from supertonic import TTS


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--style")
    parser.add_argument("--lang", default="ko")
    parser.add_argument("--threads", type=int)
    parser.add_argument("--check", action="store_true",
                        help="Instead of speaking, print as JSON the characters the model cannot read "
                             "and the installed Supertonic version")
    args = parser.parse_args()
    words = sys.stdin.buffer.read().decode("utf-8").strip()
    if not words:
        raise SystemExit(2)
    if args.check:
        # Imported here so a live line never depends on these modules.
        from importlib.metadata import version
        from supertonic.loader import load_text_processor
        # The same check synthesize() runs before it refuses a text.
        _, chars = load_text_processor(args.model).validate_text(words)
        print(json.dumps({"refused": chars, "supertonic": version("supertonic")}, ensure_ascii=False))
        return
    if not args.style:
        parser.error("--style is required to speak")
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
