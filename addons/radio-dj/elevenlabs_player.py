"""Synthesize a Radio DJ announcement and play it on the host Mac."""

from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile


class SynthesisError(ValueError):
    def __init__(self, code, detail):
        self.code = code
        super().__init__(detail)


class SpeechProcess(subprocess.Popen):
    stop_signal = signal.SIGKILL

    def __init__(self, command, speech, log, *, output=None):
        # afplay owns the same PID after exec, so its exit code cannot identify
        # the phase that failed. Only the synthesis helper can write this file.
        self.synthesis_status = tempfile.TemporaryFile()
        self.synthesis_error = None
        try:
            fds = [self.synthesis_status.fileno()]
            if output is not None:
                fds.append(output.fileno())
            super().__init__([*command, *map(str, fds)], stdin=speech, stdout=subprocess.DEVNULL,
                             stderr=log, pass_fds=fds)
        except BaseException:
            self.synthesis_status.close()
            raise

    def wait(self, timeout=None):
        code = super().wait(timeout)
        if not self.synthesis_status.closed:
            with self.synthesis_status as status:
                status.seek(0)
                self.synthesis_error = status.read().decode("ascii") or None
        return code


class ElevenLabsVoice:
    def __init__(self, key_file: Path, voice_id: str):
        if re.fullmatch(r"[A-Za-z0-9_-]+", voice_id) is None:
            raise ValueError("Use an ElevenLabs voice ID")
        try:
            mode = key_file.stat().st_mode
        except OSError as error:
            raise SynthesisError("elevenlabs_key_file", "Cannot access the ElevenLabs API key file") from error
        if not stat.S_ISREG(mode) or mode & 0o077:
            raise SynthesisError("elevenlabs_key_file", "Use a private ElevenLabs API key file (chmod 600)")
        self.key_file = key_file
        self.voice_id = voice_id

    def command(self, afplay: str):
        return [sys.executable, "-B", str(Path(__file__).resolve()),
                str(self.key_file), self.voice_id, afplay]

    def synthesize(self, text, audio):
        try:
            key = self.key_file.read_text(encoding="utf-8").strip()
        except (OSError, UnicodeError) as error:
            raise SynthesisError("elevenlabs_key_file", "Cannot read the ElevenLabs API key file") from error
        if not key:
            raise SynthesisError("elevenlabs_key_file", "The ElevenLabs API key file is empty")
        data = json.dumps({"text": text, "model_id": "eleven_multilingual_v2"},
                          ensure_ascii=False).encode("utf-8")
        path = f"/v1/text-to-speech/{self.voice_id}?output_format=mp3_44100_128"
        headers = {"xi-api-key": key, "Content-Type": "application/json", "Accept": "audio/mpeg"}
        with closing(http.client.HTTPSConnection("api.elevenlabs.io", timeout=20)) as connection:
            connection.request("POST", path, body=data, headers=headers)
            with connection.getresponse() as response:
                if response.status != 200:
                    raise SynthesisError(f"elevenlabs_http_{response.status}",
                                         f"ElevenLabs rejected speech with HTTP {response.status}")
                if response.headers.get_content_type() != "audio/mpeg":
                    raise SynthesisError("elevenlabs_invalid_audio",
                                         "ElevenLabs did not return audio/mpeg")
                # Sized reads can stop at an early EOF without raising IncompleteRead.
                length = response.length
                try:
                    shutil.copyfileobj(response, audio)
                except http.client.IncompleteRead as error:
                    received = audio.tell() + len(error.partial)
                    raise SynthesisError("elevenlabs_incomplete_audio",
                                         f"ElevenLabs returned incomplete MP3 audio ({received} bytes)") from error
                if length is not None and audio.tell() != length:
                    raise SynthesisError("elevenlabs_incomplete_audio", "ElevenLabs returned incomplete MP3 audio "
                                         f"({audio.tell()} of {length} bytes)")
        if not audio.tell():
            raise SynthesisError("elevenlabs_empty_audio", "ElevenLabs returned empty audio (0 bytes)")


def synthesis_failed(fd, code, detail):
    # Detail goes straight to speech.log. Never include provider bodies, keys or child stderr.
    print(detail, file=sys.stderr, flush=True)
    os.write(fd, code.encode("ascii"))
    return 1


def speech_output(output):
    if not output:
        return tempfile.TemporaryFile()
    # A private descriptor from the parent means render only. The parent
    # owns the playback decision, including cancellation and listener inserts.
    destination, = output
    fd = int(destination)
    os.set_inheritable(fd, False)
    return os.fdopen(fd, "w+b")


def play_audio(afplay, audio):
    audio.seek(0)
    fd = audio.fileno()
    os.set_inheritable(fd, True)
    # The player takes over the worker PID and the unnamed audio file.
    os.execv(afplay, [afplay, f"/dev/fd/{fd}"])


def main():
    key_file, voice_id, afplay, status_fd, *output = sys.argv[1:]
    fd = int(status_fd)
    os.set_inheritable(fd, False)
    try:
        with speech_output(output) as audio:
            try:
                voice = ElevenLabsVoice(Path(key_file), voice_id)
                voice.synthesize(sys.stdin.buffer.read().decode("utf-8"), audio)
            except SynthesisError as error:
                return synthesis_failed(fd, error.code, str(error))
            except TimeoutError:
                return synthesis_failed(fd, "elevenlabs_timeout", "The ElevenLabs speech request timed out")
            except (OSError, ValueError, http.client.HTTPException):
                return synthesis_failed(fd, "elevenlabs_request_failed", "The ElevenLabs speech request failed")
            if not output:
                play_audio(afplay, audio)
    except OSError:
        print("Radio DJ could not start local speech playback", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
