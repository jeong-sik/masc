"""Private operator controls and station-lifetime previews for speech profiles."""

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
from models import DialogueModel, HANDLE_RE, LiveConfig, SpeechProfile, VoiceRoute, handle, identity, read_private_file, spoken, token
from voice import DialogueVoices, SpeechTiming, VoiceSynthesizer, VoiceTimeouts
from voice_config import STALE, edit_profile, replace_station

LOG = logging.getLogger("radio.voice_desk")
# Base64, the MCP envelope and the operator result share the worker's 512 KiB frame.
MAX_PREVIEW_BYTES = 320 * 1024
PREVIEW_TTL = 300
PAID = {DialogueModel.FLASH, DialogueModel.TURBO, DialogueModel.RUNTIME}


def _revision(raw, aliases):
    return identity("voice-desk-v1", hashlib.sha256(raw).hexdigest(), aliases)


def _speakers(station):
    hosts, guests = station.all_participants()
    groups = {"host": hosts, "panel": guests, "standby": station.all_standby_hosts(),
              "newsroom": station.all_newsroom()}
    names = dict.fromkeys([name for group in groups.values() for name in group] + list(station.speech))
    return {name: {"speaker": name, "label": station.participant_credit(name),
                   "roles": [role for role, members in groups.items() if name in members],
                   "profile": station.speech.get(name, SpeechProfile()).document()} for name in names}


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


def _catalog(station, data_dir, client, aliases):
    def item(model, label, available, choices, *, required=False):
        return {"model": model, "label": label, "available": bool(available), "may_charge": model in PAID,
                "voice_required": required, "speaker_mapping": model in (DialogueModel.FLASH, DialogueModel.TURBO),
                "voices": [{"id": k, "label": v} for k, v in choices.items()]}

    styles = _installed_styles(client)
    mapped = {key: key for key in sorted(aliases) if HANDLE_RE.fullmatch(key) and ".." not in key}
    eleven = bool(mapped and client._elevenlabs_key())
    return [
        *(item(name, engine.label, client.ffmpeg and engine_running(data_dir, name, engine),
               engine.voices, required=True) for name, engine in station.local_voices.items()),
        item(DialogueModel.SUPERTONIC, "Supertonic", client.ffmpeg and client.voice_python and styles,
             {key: key for key in styles}),
        item(DialogueModel.RUNTIME, "MASC Runtime", client.base_path and client._resolve_runtime_tts_bin(), {}),
        item(DialogueModel.FLASH, "ElevenLabs Flash", eleven, mapped),
        item(DialogueModel.TURBO, "ElevenLabs Turbo", eleven, mapped),
    ]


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

    def _read(self):
        path = self.config.station_path
        if not path or not isinstance(self.voices, DialogueVoices):
            raise ValueError("Configure a radio data directory and station.toml first")
        raw = read_private_file(path)
        station = self.config.station
        if self.config.last_error:
            raise ValueError("Fix the station configuration before editing voices")
        if read_private_file(path) != raw:
            raise ValueError(STALE)
        client = VoiceSynthesizer(dialogue_model=DialogueModel.RUNTIME, **self.voices.options)
        aliases = client._load_voices()
        revision = _revision(raw, aliases)
        return station, raw, client, aliases, revision

    def _status(self, snapshot, edit=None):
        station, _, client, aliases, revision = snapshot
        speakers = _speakers(station)
        if edit:
            name, profile = edit
            speakers[name]["profile"] = profile.document()
        result = {"revision": revision, "language": station.language, "default_model": self.voices.default,
                  "speakers": list(speakers.values()),
                  "models": _catalog(station, self.config.data_dir, client, aliases)}
        if len(encode_output(result).encode("utf-8")) > self.payload_limit:
            raise ValueError("Voice catalog exceeds the station operator reply limit")
        return result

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
        action = require_enum(args["action"], "action", {"status", "health", "save", "preview", "preview_result"})
        if action == "status":
            fields(args, ("action",))
            return self._status(self._read())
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

        required = ("action", "revision", "speaker")
        if action == "save":
            fields(args, (*required, "profile"))
        else:
            fields(args, (*required, "route", "text"), ("allow_paid", "backchannel"))
        snapshot = self._read()
        station, raw, client, aliases, revision = snapshot
        if token(args["revision"]) != revision:
            raise ValueError(STALE)
        speaker = handle(args["speaker"])
        if speaker not in _speakers(station):
            raise ValueError("Select a registered station speaker")
        if action == "save":
            profile = SpeechProfile.parse(args["profile"], station.local_voices)
            for route in profile.models + profile.backchannel_models:
                _check_mapping(route, speaker, aliases)
            self._status(snapshot, (speaker, profile))  # Ensure the resulting catalog fits before any write.
            updated = edit_profile(raw, speaker, profile)

            def commit():
                if client._load_voices() != aliases:
                    raise ValueError(STALE)
                mark_effect()

            await asyncio.to_thread(replace_station, self.config.station_path, raw, updated, commit)
            result = self._status(self._read())
            if result["revision"] != _revision(updated, aliases):
                raise ValueError(STALE)
            return result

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
