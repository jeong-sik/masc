"""Process-local speech equipment, engine health and private previews."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import logging
from pathlib import Path
import secrets
import tempfile

from inputs import fields, require_enum
from local_voice import engine_running
from protocol import encode_output
from models import DialogueModel, LiveConfig, VoiceRoute, handle, identity, read_private_file, spoken, token
from voice import DialogueVoices, SpeechTiming, VoiceSynthesizer, VoiceTimeouts

STALE = "Station settings changed. Reload the voices before saving."

LOG = logging.getLogger("radio.voice_desk")
# Base64, the MCP envelope and the operator result share the worker's 512 KiB frame.
MAX_PREVIEW_BYTES = 320 * 1024
PREVIEW_TTL = 300
PAID = {DialogueModel.FLASH, DialogueModel.TURBO, DialogueModel.RUNTIME}


def _revision(raw, aliases):
    return identity("voice-desk-v1", hashlib.sha256(raw).hexdigest(), aliases)


def _registered(station, speaker):
    hosts, guests = station.all_participants()
    return (speaker in hosts or speaker in guests or speaker in station.all_standby_hosts()
            or speaker in station.all_newsroom() or speaker in station.speech)


def _installed_styles(client):
    if not client.voice_model_dir:
        return []
    styles = client.voice_model_dir / "voice_styles"
    result = []
    for path in styles.glob("*.json"):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            VoiceRoute.parse({"model": "supertonic", "voice": path.stem}, {})
        except ValueError:
            continue
        result.append(path.stem)
    return sorted(result)


def _check_mapping(route, speaker, aliases):
    if route.model in (DialogueModel.FLASH, DialogueModel.TURBO) and (route.voice or speaker) not in aliases:
        raise ValueError("Choose an installed voices.json alias for this speaker")


class VoiceDesk:
    def __init__(self, config: LiveConfig, voices: DialogueVoices, max_reply_bytes: int):
        self.config = config
        self.voices = voices
        # Reserve space for the MCP and Lane envelopes, summary and request ID.
        self.payload_limit = max_reply_bytes - 4096
        self._preview = None
        self._expiry = None
        self._id = None

    def close(self):
        if self._preview:
            self._preview.cancel()
        if self._expiry:
            self._expiry.cancel()
        self._preview = self._expiry = self._id = None

    def _client(self):
        if not self.config.station_path or not isinstance(self.voices, DialogueVoices):
            raise ValueError("Configure a radio data directory and station.toml first")
        return VoiceSynthesizer(dialogue_model=DialogueModel.RUNTIME, **self.voices.options)

    def equipment(self):
        """Only observed capabilities cross the pipe. The host reads and edits the files itself."""
        client = self._client()
        station = self.config.station
        if self.config.last_error:
            raise ValueError("Fix the station configuration before editing voices")
        return {
            "default_model": self.voices.default,
            "local_running": [name for name, engine in station.local_voices.items()
                              if client.ffmpeg and engine_running(self.config.data_dir, name, engine)],
            "supertonic": bool(client.ffmpeg and client.voice_python),
            "presets": _installed_styles(client),
            "runtime": bool(client.base_path and client._resolve_runtime_tts_bin()),
            "elevenlabs_key": bool(client._elevenlabs_key()),
        }

    def _preview_inputs(self):
        client = self._client()
        path = self.config.station_path
        raw = read_private_file(path)
        station = self.config.station
        if self.config.last_error:
            raise ValueError("Fix the station configuration before editing voices")
        if read_private_file(path) != raw:
            raise ValueError(STALE)
        aliases = client._load_voices()
        return station, aliases, _revision(raw, aliases)

    def _render(self, route, speaker, text, language, timing, revision, aliases, timeouts):
        # The temp directory belongs to this thread even if the worker is cancelled.
        # Preview never uses the on-air store, shared cache, or a fallback provider.
        # It lies in the station's own folder: in the system's temporary one the
        # commands of a Codex Keeper may write.
        with tempfile.TemporaryDirectory(prefix="radio-audition-", dir=self.voices.options["audio_dir"]) as tmp:
            options = {**self.voices.options, "audio_dir": Path(tmp)}
            client = VoiceSynthesizer(dialogue_model=route, local_data_dir=self.config.data_dir,
                                      voice_snapshot=aliases, timeouts=timeouts, **options)
            if _revision(read_private_file(self.config.station_path), client._load_voices()) != revision:
                raise ValueError(STALE)
            name, seconds = client._synthesize_sync(speaker, text, "", language, timing=timing)
            if not name:
                raise ValueError("Voice unavailable")
            limit = min(MAX_PREVIEW_BYTES, max(0, self.payload_limit // 4 * 3))
            audio = read_private_file(Path(tmp) / name, max_bytes=limit)
            if not audio:
                raise ValueError("Empty preview")
            return {"state": "ready", "audio_base64": base64.b64encode(audio).decode("ascii"),
                    "seconds": seconds}

    async def _audition(self, *parameters):
        try:
            return await asyncio.to_thread(self._render, *parameters)
        except Exception as exc:
            LOG.warning("Private voice preview unavailable (%s)", type(exc).__name__)
            return {"state": "failed", "message": "Check the selected model and preset, or try a shorter line."}

    def _schedule_expiry(self, job):
        if self._preview is job:
            self._expiry = asyncio.get_running_loop().call_later(PREVIEW_TTL, self.close)

    def _poll(self, args):
        fields(args, ("action", "preview_id"))
        if token(args["preview_id"]) != self._id or self._preview is None:
            raise ValueError("Unknown or expired voice preview")
        if not self._preview.done():
            return {"state": "pending"}
        return self._preview.result()

    async def invoke(self, args, mark_effect):
        action = require_enum(args["action"], "action", {"health", "preview", "preview_result"})
        if action == "health":
            fields(args, ("action",))
            if not isinstance(self.voices, DialogueVoices):
                raise ValueError("Configure a station speaker first")
            # Use the current key only to recognize a change. No upstream
            # request, script, alias, credential identifier or audio is needed.
            key = VoiceSynthesizer(**self.voices.options)._elevenlabs_key()
            result = self.voices.health.snapshot(key)
            if len(encode_output(result).encode("utf-8")) > self.payload_limit:
                raise ValueError("Voice health exceeds the station operator reply limit")
            return result
        if action == "preview_result":
            return self._poll(args)

        fields(args, ("action", "revision", "speaker", "route", "text"), ("allow_paid", "backchannel"))
        station, aliases, revision = self._preview_inputs()
        if token(args["revision"]) != revision:
            raise ValueError(STALE)
        speaker = handle(args["speaker"])
        if not _registered(station, speaker):
            raise ValueError("Select a registered station speaker")
        route = VoiceRoute.parse(args["route"], station.local_voices)
        _check_mapping(route, speaker, aliases)
        for field in ("allow_paid", "backchannel"):
            if field in args and type(args[field]) is not bool:
                raise ValueError(f"Expected a boolean for {field}")
        if route.model in PAID and args.get("allow_paid") is not True:
            raise ValueError("Confirm possible provider charges for this preview")
        text = spoken(args["text"], 80)
        timing = SpeechTiming.BACKCHANNEL if args.get("backchannel") else SpeechTiming.REPLY
        if self._preview and not self._preview.done():
            raise ValueError("A preview is already in progress. Wait for it to finish.")
        self.close()
        self._id = secrets.token_hex(32)
        mark_effect()
        self._preview = asyncio.create_task(
            self._audition(
                route, speaker, text, station.language, timing, revision, aliases,
                VoiceTimeouts.from_station(station),
            )
        )
        self._preview.add_done_callback(self._schedule_expiry)
        return {"preview_id": self._id, "state": "pending"}
