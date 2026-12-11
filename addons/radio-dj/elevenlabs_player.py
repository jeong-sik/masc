"""Synthesize a Radio DJ announcement and play it on the host Mac."""

from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tempfile


class ElevenLabsVoice:
    def __init__(self, key_file: Path, voice_id: str):
        if re.fullmatch(r"[A-Za-z0-9_-]+", voice_id) is None:
            raise ValueError("Use an ElevenLabs voice ID")
        mode = key_file.stat().st_mode
        if not stat.S_ISREG(mode) or mode & 0o077:
            raise ValueError("Use a private ElevenLabs API key file (chmod 600)")
        self.key_file = key_file
        self.voice_id = voice_id

    def command(self, afplay: str):
        return [sys.executable, "-B", str(Path(__file__).resolve()),
                str(self.key_file), self.voice_id, afplay]

    def synthesize(self, text, audio):
        key = self.key_file.read_text(encoding="utf-8").strip()
        if not key:
            raise ValueError("The ElevenLabs API key file is empty")
        data = json.dumps({"text": text, "model_id": "eleven_multilingual_v2"},
                          ensure_ascii=False).encode("utf-8")
        path = f"/v1/text-to-speech/{self.voice_id}?output_format=mp3_44100_128"
        headers = {"xi-api-key": key, "Content-Type": "application/json", "Accept": "audio/mpeg"}
        with closing(http.client.HTTPSConnection("api.elevenlabs.io", timeout=20)) as connection:
            connection.request("POST", path, body=data, headers=headers)
            with connection.getresponse() as response:
                if response.status != 200 or response.headers.get_content_type() != "audio/mpeg":
                    raise ValueError("ElevenLabs did not return MP3 audio")
                # Sized reads can stop at an early EOF without raising IncompleteRead.
                length = response.length
                shutil.copyfileobj(response, audio)
                if length is not None and audio.tell() != length:
                    raise ValueError("ElevenLabs returned incomplete MP3 audio")
        if not audio.tell():
            raise ValueError("ElevenLabs returned empty audio")


def main():
    key_file, voice_id, afplay = sys.argv[1:]
    try:
        voice = ElevenLabsVoice(Path(key_file), voice_id)
        with tempfile.TemporaryFile() as audio:
            voice.synthesize(sys.stdin.buffer.read().decode("utf-8"), audio)
            audio.seek(0)
            fd = audio.fileno()
            os.set_inheritable(fd, True)
            # Keep the same process so Stop also interrupts synthesis and playback.
            os.execv(afplay, [afplay, f"/dev/fd/{fd}"])
    except (OSError, ValueError, http.client.HTTPException):
        print("ElevenLabs Radio DJ speech failed", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
