"""Synthesize one new Korean radio utterance using an operator-supplied local voice."""

import argparse
from pathlib import Path
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--style", required=True)
    args = parser.parse_args()
    words = sys.stdin.buffer.read(4097)
    if not words or len(words) > 4096:
        parser.error("One short spoken break is required")
    from supertonic import TTS
    model = TTS(model="supertonic-3", model_dir=args.model, auto_download=False,
                intra_op_num_threads=3, inter_op_num_threads=1)
    style = model.get_voice_style(args.style)
    wave, _ = model.synthesize(text=words.decode(), voice_style=style, lang="ko", total_steps=5)
    with tempfile.TemporaryDirectory() as folder:
        audio = Path(folder) / "speech.wav"
        model.save_audio(wave, str(audio))
        sys.stdout.buffer.write(audio.read_bytes())


if __name__ == "__main__":
    main()
