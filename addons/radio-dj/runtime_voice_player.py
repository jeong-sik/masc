"""Render speech through MASC's runtime and play the resulting clip."""

from dataclasses import dataclass
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile

from elevenlabs_player import SpeechProcess, play_audio, speech_output, synthesis_failed


@dataclass(frozen=True)
class RuntimeVoice:
    binary: Path
    base_path: Path
    agent: str

    def command(self, afplay: str):
        return [sys.executable, "-B", str(Path(__file__).resolve()),
                str(self.binary), str(self.base_path), self.agent, afplay]


class RuntimeVoiceProcess(SpeechProcess):
    stop_signal = signal.SIGTERM

    def kill(self):
        # The helper handles SIGTERM while it owns the renderer. Once it
        # execs the audio player, SIGTERM stops playback directly.
        self.send_signal(self.stop_signal)


def interrupt_synthesis(_signum, _frame):
    raise KeyboardInterrupt


def render(command, status, audio):
    # A signal can arrive after fork but before Popen returns the handle.
    # Defer interruption across that interval so the renderer always has an owner.
    stopping = False

    def request_stop(_signum, _frame):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, request_stop)
    try:
        child = subprocess.Popen(command, pass_fds=(status.fileno(),), stdin=sys.stdin.buffer,
                                 stdout=audio, stderr=subprocess.DEVNULL)
    except OSError:
        if stopping:
            raise KeyboardInterrupt from None
        raise
    try:
        signal.signal(signal.SIGTERM, interrupt_synthesis)
        if stopping:
            raise KeyboardInterrupt
        return child.wait()
    except BaseException:
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        child.kill()
        child.wait()
        raise


# Only the documented wire codes may reach either the receipt or speech.log.
# Renderer stderr, stdout and malformed status records can contain private data.
RENDER_ERRORS = {
    b"server_not_running", b"server_unavailable", b"session_unavailable",
    b"empty_message", b"no_tts_configured", b"invalid_configuration",
    b"request_failed", b"provider_timeout", b"provider_failed",
    b"invalid_audio", b"empty_audio", b"clip_unavailable",
}


def render_failed(fd, status, returncode):
    status.seek(0)
    code = status.read()
    if code in RENDER_ERRORS or re.fullmatch(rb"(?:provider_)?http_[1-5][0-9]{2}", code):
        reason = code.decode("ascii")
        return synthesis_failed(fd, "runtime_tts_" + reason, f"MASC voice-render failed ({reason})")
    return synthesis_failed(fd, "runtime_tts_render_failed", f"MASC voice-render failed (exit {returncode})")


def main():
    binary, base_path, agent, afplay, status_fd, *output = sys.argv[1:]
    fd = int(status_fd)
    os.set_inheritable(fd, False)
    signal.signal(signal.SIGTERM, interrupt_synthesis)
    try:
        with speech_output(output) as audio, tempfile.TemporaryFile() as status:
            try:
                code = render([binary, "voice-render", "--base-path", base_path, "--agent", agent,
                               "--status-fd", str(status.fileno())], status, audio)
            except OSError:
                return synthesis_failed(fd, "runtime_tts_start_failed", "Could not start MASC voice-render")
            if code:
                return render_failed(fd, status, code)
            if not audio.tell():
                return synthesis_failed(fd, "runtime_tts_empty_audio", "MASC rendered an empty audio clip (0 bytes)")
            if not output:
                play_audio(afplay, audio)
    except KeyboardInterrupt:
        signal.signal(RuntimeVoiceProcess.stop_signal, signal.SIG_DFL)
        os.kill(os.getpid(), RuntimeVoiceProcess.stop_signal)
        return 1
    except OSError:
        print("Radio DJ could not start local speech playback", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
