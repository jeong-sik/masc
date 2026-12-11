"""Render speech through MASC's runtime and play the resulting clip."""

from dataclasses import dataclass
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

from elevenlabs_player import play_audio


@dataclass(frozen=True)
class RuntimeVoice:
    binary: Path
    base_path: Path
    agent: str

    def command(self, afplay: str):
        return [sys.executable, "-B", str(Path(__file__).resolve()),
                str(self.binary), str(self.base_path), self.agent, afplay]


class RuntimeVoiceProcess(subprocess.Popen):
    def kill(self):
        # The helper handles SIGTERM while it owns the renderer. Once it
        # execs the audio player, SIGTERM stops playback directly.
        self.terminate()


def interrupt_synthesis(_signum, _frame):
    raise KeyboardInterrupt


def main():
    binary, base_path, agent, afplay = sys.argv[1:]
    signal.signal(signal.SIGTERM, interrupt_synthesis)
    try:
        with tempfile.TemporaryFile() as audio:
            subprocess.run([binary, "voice-render", "--base-path", base_path, "--agent", agent],
                           stdin=sys.stdin.buffer, stdout=audio, check=True)
            if not audio.tell():
                raise ValueError("MASC rendered an empty audio clip")
            play_audio(afplay, audio)
    except KeyboardInterrupt:
        return 1
    except (OSError, ValueError, subprocess.CalledProcessError):
        print("Runtime TTS could not render or play the Radio DJ announcement", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
