"""Render one consented live utterance. Never send provider keys to the listener."""

import asyncio
import http.client
import json
from contextlib import closing
import re
from threading import Event
import time

from voice_output import Voice, pipe


class ProviderUnavailable(ValueError):
    pass


class Voices:
    def __init__(self, home, ffmpeg, *, key=None):
        self.key = key
        self.profiles = {}
        config = home / "voices.json"
        if key and config.is_file():
            profiles = json.loads(config.read_bytes())
            for name, voice in profiles.items():
                if not re.fullmatch("[A-Za-z0-9_-]{1,80}", voice):
                    raise ValueError("Expected an ElevenLabs voice ID")
                self.profiles[name] = voice
        self.local = {style: Voice(home / "voice-venv/bin/python", home / "model", ffmpeg, style)
                      for style in ("F2", "M1")}
        self.blocked_until = 0
        self.provider = None

    def eleven(self, voice, words, allowed):
        if not allowed():
            return None
        with closing(http.client.HTTPSConnection("api.elevenlabs.io", timeout=12)) as connection:
            headers = {"xi-api-key": self.key, "Content-Type": "application/json", "Accept": "audio/mpeg"}
            body = json.dumps({"text": words, "model_id": "eleven_flash_v2_5", "language_code": "ko"},
                              ensure_ascii=False).encode()
            # The executor queue, DNS and TLS handshake may outlive a turn.
            connection.connect()
            if not allowed():
                return None
            connection.request("POST", "/v1/text-to-speech/" + voice + "?output_format=mp3_44100_128",
                               body=body, headers=headers)
            with connection.getresponse() as response:
                if response.status != 200 or response.headers.get_content_type() != "audio/mpeg":
                    raise ProviderUnavailable("Speech service unavailable")
                return response.read()

    async def produce(self, speaker, words, *, panel=False, live=None):
        local = self.local["M1" if panel else "F2"]
        # Only an active live turn supplies this permission. Rehearsals stay local.
        if live is not None and speaker in self.profiles and time.monotonic() >= self.blocked_until:
            abandoned = Event()

            def allowed():
                return not abandoned.is_set() and live() and not abandoned.is_set()

            try:
                async with asyncio.timeout(20):
                    mp3 = await asyncio.to_thread(self.eleven, self.profiles[speaker], words, allowed)
                    if mp3 is None or not allowed():
                        return None
                    audio = await pipe(tuple("mp3" if arg == "wav" else arg for arg in local.encode), mp3)
                    result = local.check(audio)
                self.provider = "elevenlabs"
                return result
            except (http.client.HTTPException, OSError, ValueError):
                # Never retry a possibly billed utterance. Use a new local
                # synthesis of that same current answer during the cooldown.
                self.blocked_until = time.monotonic() + 600
            finally:
                # Cancelling to_thread does not stop its worker.
                abandoned.set()
        if live is not None and not live():
            return None
        self.provider = "local"
        return await local.produce(words)
