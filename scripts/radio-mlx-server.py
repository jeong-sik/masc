#!/usr/bin/env python3
"""Run a local MLX Audio server with buffered MP3 encoding for Radio DJ."""

import argparse
import os
from pathlib import Path
import shlex
import shutil
import sys
import tempfile


def encode(binary: str, arguments: list[str]):
    # MLX Audio sends an entire synthesized PCM clip to ffmpeg. On macOS
    # its stdin writer and ffmpeg's output writer can block each other.
    # Drain the input before ffmpeg starts. Leave decoding and live input alone.
    pairs = set(zip(arguments, arguments[1:]))
    if {("-f", "s16le"), ("-i", "pipe:0"), ("-f", "mp3")} <= pairs and arguments[-1] == "pipe:1":
        with tempfile.TemporaryFile() as pcm:
            shutil.copyfileobj(sys.stdin.buffer, pcm)
            pcm.seek(0)
            os.dup2(pcm.fileno(), sys.stdin.fileno())
    os.execv(binary, [binary, *arguments])


def serve():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8051)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("Use a local HTTP port from 1 to 65535")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        parser.error("Install ffmpeg before starting the local MLX server")

    from mlx_audio.server import main

    # Limit the executable lookup to this process tree. Keep the interpreter
    # from the user's virtual environment, including when it is a symlink.
    with tempfile.TemporaryDirectory(prefix="radio-mlx-") as private:
        executables = Path(private) / "bin"
        executables.mkdir()
        wrapper = executables / "ffmpeg"
        command = shlex.join([sys.executable, str(Path(__file__).resolve()), "--encode", os.path.abspath(ffmpeg)])
        wrapper.write_text('#!/bin/sh\nexec ' + command + ' "$@"\n', encoding="utf-8")
        wrapper.chmod(0o700)
        os.environ["PATH"] = str(executables) + os.pathsep + os.environ.get("PATH", os.defpath)
        sys.argv[1:] = ["--host", "127.0.0.1", "--port", str(args.port),
                        "--allowed-origins", f"http://127.0.0.1:{args.port}",
                        "--log-dir", str(Path(private) / "logs")]
        return main()


if __name__ == "__main__":
    if sys.argv[1:2] == ["--encode"] and len(sys.argv) >= 3:
        encode(sys.argv[2], sys.argv[3:])
    sys.exit(serve())
