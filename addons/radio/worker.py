"""Unified Multi-Channel MASC Radio Broadcast Lane Add-on worker.

Provides one station-agnostic broadcast engine over MCP stdio + Patchbay
webhooks, with multi-channel concurrent scheduling, dynamic music search,
multi-turn host-panelist conversation, voice synthesis, optional embedded web
receiver, and optional local speaker playback for one monitored channel.
"""

from __future__ import annotations

import argparse
import asyncio
from collections.abc import Callable, Mapping
import contextlib
import json
import logging
import os
from pathlib import Path
import shutil
import signal
import sqlite3
import sys
import time
import tomllib
from typing import NamedTuple

HERE = Path(__file__).resolve().parent
if not (HERE / "protocol.py").is_file():
    sys.path.append(str(HERE.parent))

from air import AirEngine, LocalPlayback
import airplay
from clock_decider import Decider
from clock_shadow import ClockShadow
from daily_studio import daily_loop
from host_priority import hold_clock_priority
from hub import BroadcastHub
from inputs import GuestQuestionFields, Refusal, fields, require_bool, require_enum, require_int, require_str
from listener_tally import SECONDS_PER_HOUR, ListenerSampler, hour_start
from media_vault import ASSET_KINDS, ORIGINS
from models import (
    AIR_TICK_SECONDS, HOST_PIPE_TIMEOUT_SECONDS, LISTENER_REPORT_SECONDS_MIN, PRIVATE_NOTE_MAX,
    STANDALONE_ROSTER, STATION_HANDSHAKE_TIMEOUT, ControlCommand, Delivery, LiveConfig,
    PlaybackMode, PresenterReview, ReplyDecision, RequestStatus, SegmentStatus, directory, handle, load_spotify_toml,
    plain, read_private_file, slug, token, workspace_root,
)
from news_wire import news_loop, sync_feeds
from newsroom import handle_newsroom
from panel_inbox import inbox_payload, panel_delivery
from patchbay_signal import compatible, decode_reply
from protocol import INPUT_SCHEMA, OUTPUT_SCHEMA, InvalidInput, stable_id, validate_json
from radio_mcp import HostResult, after_send, closed, requests, tool_description, tool_result
from radio_tools import (
    CALL, CONFIGURE_ACTIONS, NAME, OPERATOR, OPERATOR_ONLY_TOOLS, PANEL_REPORT, READ_TOOLS,
    RECIPIENT_TOOLS, SCRIPT_SOURCE, SCRIPT_SOURCES_MAX, SELF_REVIEW, TOOL_SPECS, export_tool,
)
from receiver_version import ReceiverWatch
import reserve_desk
from reserve_music import reserve_loop
from script_desk import Verdict
from search import AutomaticFiles, TrackSearcher
from signal_delivery import signal_loop
from song_choices import song_choices
from song_cards import SongCards, notes_loop, reading_languages
from song_notes import NotesShelf
from song_search import asset_reply, search_songs
from spot_mix import _resolve_ffprobe
from spotify_bridge import Soloist, SpotifySync
from station_files import reading_loop, reload_readings, reload_station_breaks, station_break_loop
from stdio_decider import ExchangeFailure, StdioLineProcess, end_process
from station_status import listeners_payload, status_payload
from store import MAX_SEED_BYTES, RadioStore
from traffic import traffic_loop
from voice import DialogueChime, DialogueModel, DialogueVoices, HandoverTone, VoiceSynthesizer
from voice_desk import VoiceDesk
from weather_desk import weather_loop

LOG = logging.getLogger("radio.worker")


class HostLogFormatter(logging.Formatter):
    """Begin every line with its syslog priority, as sd-daemon(3) does.

    MASC reads this worker's stderr line by line and takes the level of each
    entry from that prefix. A traceback is several lines, so each has its own.
    """

    def format(self, record: logging.LogRecord) -> str:
        if record.levelno >= logging.ERROR:
            priority = 3
        elif record.levelno >= logging.WARNING:
            priority = 4
        else:
            priority = 6 if record.levelno >= logging.INFO else 7
        return "\n".join(f"<{priority}>{line}" for line in super().format(record).splitlines())

def _load_wired_outputs(manifest_path: Path) -> tuple[str, set[str]]:
    version = "0.1.0"
    outputs: set[str] = set()
    if manifest_path.is_file():
        manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
        version = str(manifest.get("revision", version))
        raw_out = (manifest.get("world") or {}).get("outputs") or {}
        if isinstance(raw_out, dict):
            outputs = {str(k) for k in raw_out}
    return version, outputs


class HostExchange(NamedTuple):
    reply: HostResult
    settings_changed: bool
    signals_ready: bool


class StationHost(StdioLineProcess[str]):
    """Serialized requests to the native host. Never replay a lost reply."""

    def __init__(self, program: str, state: Path, settings: Path | None, limit: int):
        super().__init__(
            program, name="radio-patchbay", logger=LOG, greeting_timeout=STATION_HANDSHAKE_TIMEOUT,
            same_names=compatible,
            not_runnable="unavailable", other_names="incompatible",
            arguments=("radio-patchbay", "--state", str(state), "--max-reply-bytes", str(limit),
                       *(("--settings", str(settings)) if settings is not None else
                         ("--standalone-roster", str(STANDALONE_ROSTER)))),
            stream_limit=limit + len(b'{"reply":,"settings_changed":false,"signals_ready":false}\n'),
        )

    async def _exchange(self, frame: list) -> HostExchange:
        line = json.dumps(frame, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
        reply = await self.request_until(line, asyncio.get_running_loop().time() + HOST_PIPE_TIMEOUT_SECONDS)
        if reply in (ExchangeFailure.REFUSED, ExchangeFailure.CLOSED):
            raise Refusal("unavailable", "Republish the station with its matching host program.")
        if isinstance(reply, ExchangeFailure):
            raise OSError("The station lost its host connection")
        try:
            envelope = decode_reply(reply)
            validate_json(envelope)
        except (ValueError, RecursionError) as exc:
            raise OSError("Invalid station host reply") from exc
        if (not isinstance(envelope, dict) or envelope.keys() != {"reply", "settings_changed", "signals_ready"}
                or type(envelope["settings_changed"]) is not bool or type(envelope["signals_ready"]) is not bool
                or not isinstance(envelope["reply"], dict)
                or type(envelope["reply"].get("isError")) is not bool):
            raise OSError("Invalid station host envelope")
        return HostExchange(HostResult(envelope["reply"]), envelope["settings_changed"], envelope["signals_ready"])

    async def call(self, name: str, args: dict) -> dict:
        result = await self._exchange([name, args])
        if result.settings_changed or result.signals_ready:
            raise OSError("Unexpected station edit on a host question")
        return result.reply

    @staticmethod
    def _operator_result(reply: HostResult) -> None:
        status = reply.get("structuredContent")
        if (reply["isError"] or not isinstance(status, dict) or not isinstance(status.get("result"), dict)
                or status.get("status") not in ("confirmed", "failed_before_effect", "outcome_unknown")):
            raise OSError("Invalid station operator result")

    async def operator(self, args: dict, *, previous_pending: bool, equipment: dict | None = None) -> tuple[dict, bool]:
        frame = ["lane_operator", previous_pending, args]
        if equipment is not None:
            frame.append({"voice_equipment": equipment})
        result = await self._exchange(frame)
        if result.signals_ready:
            raise OSError("Unexpected signal from a station editor")
        self._operator_result(result.reply)
        return result.reply, result.settings_changed

    async def shifts(self, name: str, args: dict, *, previous_pending: bool, outputs: set[str]) -> tuple[HostResult, bool]:
        result = await self._exchange([name, previous_pending, args, {"station_outputs": sorted(outputs)}])
        if result.settings_changed:
            raise OSError("Unexpected settings change from the shift desk")
        if name == "lane_operator":
            self._operator_result(result.reply)
        elif name != "lane_call" or not isinstance(result.reply.get("structuredContent"), dict):
            raise OSError("Invalid station shift result")
        return result.reply, result.signals_ready


class RadioWorker:
    tools = [
        tool_description(
            "lane_observe",
            "Multi-channel broadcast status, active channels, queues, and catalog counts.",
            INPUT_SCHEMA,
            True,
            outputSchema=OUTPUT_SCHEMA,
        ),
        tool_description("lane_call", "Authenticated Keeper radio tool invocation.", CALL),
        tool_description("lane_operator", "Authenticated operator radio management.", OPERATOR),
        tool_description("lane_tool_effects", "Private observation effects for the host.", {
            **closed({}), "x-io.github.jeong-sik/masc.observation-effects": {"version": 1},
        }, True),
        tool_description("lane_host_requests", "List the station's pending questions for the patch.",
                         closed({"after": {"type": "string"}})),
        tool_description("lane_host_result", "Take the answer to a question of this station.",
                         closed({"request_id": {"type": "string"}, "result": {"type": "object"}},
                                ("request_id", "result"))),
        *(
            export_tool(name, desc, schema)
            for name, (desc, schema) in TOOL_SPECS.items()
            if name not in OPERATOR_ONLY_TOOLS
        ),
    ]

    def __init__(
        self,
        store: RadioStore,
        config: LiveConfig,
        search: TrackSearcher,
        air: AirEngine,
        *,
        hub: BroadcastHub | None = None,
        max_reply_bytes: int = 524288,
        receiver: ReceiverWatch | None = None,
        station_host: StationHost | None = None,
        build: Mapping[str, str] | None = None,
    ):
        self.store = store
        self.receiver = receiver
        self.station_host = station_host
        # Which radio this is. A publish starts a new worker, so it holds for the process.
        self.build = build or {}
        self.config = config
        self.search = search
        self.air = air
        self._hub: BroadcastHub | None = hub
        self._voice_desk: VoiceDesk | None = None
        self.briefs = air.briefs
        self.briefs.allow_youtube = search.allow_youtube
        self.max_reply_bytes = max_reply_bytes
        # Set once the host has every answer it needs before it offers our tools.
        self.host_has_tools = asyncio.Event()

    @property
    def hub(self) -> BroadcastHub:
        if self._hub is None:
            roots = tuple(r for r in (self.search.music_dir,) if r is not None)
            self._hub = BroadcastHub(
                self.store.state_dir,
                clock=self.air.clock,
                ffmpeg=self.air.voice.ffmpeg,
                allowed_roots=roots,
            )
            self.store.register_close(self._hub.close)
        return self._hub

    def snapshot(self, args: dict) -> dict:
        fields(args, INPUT_SCHEMA["required"])
        now = float(self.air.clock())
        st = self.config.station
        media_sum = self.hub.vault.summary()
        reading = {
            "mode": self.store.mode().value,
            "channels_active": self.store.active_channels_count(),
            "playing_segments": self.store.count_segments(SegmentStatus.PLAYING),
            "queued_segments": self.store.count_segments(SegmentStatus.QUEUED),
            "open_panel_asks": self.store.count_open_panel_asks(),
            "pending_requests": self.store.count_pending_requests(),
            "catalog_tracks": self.store.count_tracks(),
            "media_assets": media_sum["total"],
            "channels_quiet": self.air.quiet.reported,
        }
        voices = self.air.dialogue_voice
        if isinstance(voices, DialogueVoices) and voices.last_unvoiced_at is not None:
            reading["last_unvoiced_line_at"] = int(voices.last_unvoiced_at)
        # Without a report period no tab reports, so the count is unknown, not zero.
        if (limits := st.listener_counts) is not None:
            heard = self.store.listeners.counts(now=now, period=limits.period)
            reading.update(listeners=heard.listening, listeners_hidden=heard.hidden,
                           listeners_apple=heard.apple, listeners_station=heard.station)
            last = hour_start(now) - SECONDS_PER_HOUR
            for r in self.store.listeners.station_hours(first=last, last=last):
                reading.update(listeners_last_hour_low=r.low, listeners_last_hour_high=r.high,
                               listeners_last_hour_average=round(r.average, 1))
        reading.update(self.build)
        if self.receiver is not None:
            reading.update(self.receiver.fields(now))
        return {
            "rows": [{
                "id": stable_id(NAME, int(now), reading),
                "lane_id": "radio/air",
                "kind": "value",
                "title": st.name,
                "observed_at": int(now),
                "subject_id": NAME,
                "actor": None,
                "clock": None,
                "fields": reading,
                "evidence": [],
                "related_ids": [],
            }],
            "coverage": [],
        }

    async def _handle_configure(self, args: dict, mark_effect) -> dict:
        action = require_enum(args["action"], "action", CONFIGURE_ACTIONS)
        if action == "redispatch_reserve":
            return reserve_desk.redispatch_reserve(self.air, args, mark_effect)
        if "delivery_id" in args:
            raise Refusal("invalid_fields", "Only redispatch_reserve accepts delivery_id")
        if action == "status":
            st = self.config.station
            now = float(self.air.clock())
            tz = st.tz()
            return {
                "station_name": st.name,
                "revision": st.revision,
                "mode": self.store.mode().value,
                "config_error": self.config.last_error,
                "script_delivery": st.script_delivery.value,
                "review_repeated_questions": st.review_repeated_questions,
                "explicit_panel_turns": st.explicit_panel_turns,
                "review_prepared_replies": st.review_prepared_replies,
                "require_station_music_choice": st.station_music_choice_required,
                "prefer_auto_sources": st.prefer_auto_sources,
                "channels": [
                    {
                        "id": ch.id, "name": ch.name, "frequency": ch.frequency,
                        "enabled": ch.enabled, "dynamic": ch.dynamic,
                        "active_host": self.air.effective_host(ch, now, tz)[0],
                        "shows": len(ch.shows),
                    }
                    for ch in st.channels
                ],
                "spots": len(self.config.spots),
                "tracks": self.store.count_tracks(),
                "spotify_web_api": await asyncio.to_thread(self.search.has_spotify_credentials),
            }
        if action == "reload":
            # Pre-read optional seed library and validate optional spotify.toml outside event loop before mutating live config
            seed_bytes = None
            if self.config.seed_library_path and self.config.seed_library_path.exists():
                seed_bytes = await asyncio.to_thread(
                    read_private_file, self.config.seed_library_path, max_bytes=MAX_SEED_BYTES, secret=False
                )
            sp_ready = await asyncio.to_thread(_validate_optional_spotify_toml, self.search.spotify_toml)
            info = self.config.reload_strict()
            mark_effect()
            self.search.invalidate_spotify_token()
            seeded = self.store.seed_library_bytes(seed_bytes) if seed_bytes is not None else 0
            local_scanned = await self.search.scan_local_music_async()
            self.air.notify_change(None, "channel_config", category="config")
            return {
                **info,
                "seeded_tracks": seeded,
                "local_tracks": local_scanned,
                "spotify_web_api": sp_ready,
            }

        if action == "open_channel":
            cid = slug(require_str(args.get("channel_id"), "channel_id", max_len=64), "channel_id")
            name = plain(require_str(args.get("name"), "name", max_len=80), 80)
            freq = plain(require_str(args["frequency"], "frequency", max_len=24), 24) if "frequency" in args else cid.upper()
            desc = plain(require_str(args["description"], "description", max_len=180), 180) if "description" in args else ""
            host = handle(require_str(args["host"], "host", max_len=63)) if "host" in args else None
            title = plain(require_str(args["title"], "title", max_len=120), 120) if "title" in args else ""
            sh = require_int(args.get("start_hour", 0), "start_hour", minimum=0, maximum=23)
            eh = require_int(args.get("end_hour", 24), "end_hour", minimum=1, maximum=24)
            if sh >= eh:
                raise Refusal("invalid_hours", "start_hour must be < end_hour")
            concept = plain(require_str(args["concept"], "concept", max_len=160), 160) if "concept" in args else ""
            topic = plain(require_str(args["topic"], "topic", max_len=240), 240) if "topic" in args else ""
            sound = plain(require_str(args["sound"], "sound", max_len=120), 120) if "sound" in args else ""
            raw_panels = args.get("panelists", [])
            if not isinstance(raw_panels, list) or len(raw_panels) > 16:
                raise Refusal("invalid_input", "panelists must be a list of at most 16 handles")
            panels = [handle(require_str(p, "panelist", max_len=63)) for p in raw_panels]

            # Refresh config from disk first, then pre-validate against static & cross-channel conflicts
            _ = self.config.station
            candidate = {
                "id": cid, "name": name, "frequency": freq, "description": desc,
                "host": host, "title": title, "start_hour": sh, "end_hour": eh,
                "concept": concept, "topic": topic, "sound": sound,
                "panelists": panels, "enabled": True,
            }
            existing_dyn = [d for d in self.store.list_dynamic_channels() if d["id"] != cid]
            merged_dyn = self.config._station.with_dynamic_channels([*existing_dyn, candidate])
            sched_map = self.store.list_channel_slots()
            if sched_map:
                merged_dyn.with_channel_slots(sched_map, strict_unknown=False)

            mark_effect()
            saved = self.store.upsert_dynamic_channel(
                channel_id=cid, name=name, frequency=freq, description=desc,
                host=host, title=title, start_hour=sh, end_hour=eh,
                concept=concept, topic=topic, sound=sound, panelists=panels,
                enabled=True, now=float(self.air.clock()),
            )
            self.air.notify_change(None, "channel_config", category="config")
            return {"opened": saved}

        if action == "close_channel":
            cid = slug(require_str(args.get("channel_id"), "channel_id", max_len=64), "channel_id")
            dyn_ids = {d["id"] for d in self.store.list_dynamic_channels()}
            if cid not in dyn_ids:
                raise Refusal("not_dynamic_channel", f"Channel '{cid}' is not an open pop-up channel")
            mark_effect()
            runtime_info = await self.air.close_channel_runtime(cid)
            cleared_cues = self.hub.stage.clear_channel(cid, now=float(self.air.clock()))
            self.store.delete_dynamic_channel(cid)
            return {"closed": cid, **runtime_info, "cleared_cues": cleared_cues}

        if action == "set_schedule":
            cid = slug(require_str(args.get("channel_id"), "channel_id", max_len=64), "channel_id")
            raw_slots = args.get("slots")
            if not isinstance(raw_slots, list) or not raw_slots:
                raise Refusal("invalid_input", "set_schedule requires a non-empty slots list")
            st_cur = self.config.station
            st_cur.channel(cid)  # Must reference an existing static or dynamic channel
            # Pre-validate slots and cross-channel host constraints fail-closed before writing SQLite
            candidate_map = dict(self.store.list_channel_slots())
            candidate_map[cid] = raw_slots
            dyn_rows = self.store.list_dynamic_channels()
            base_merged = self.config._station.with_dynamic_channels(dyn_rows) if dyn_rows else self.config._station
            proposed = base_merged.with_channel_slots(candidate_map, strict_unknown=False)
            if any(s.music_editor and not proposed.is_newsroom(s.music_editor) for s in proposed.channel(cid).shows):
                raise Refusal("invalid_input", "Choose a music_editor in participants.newsroom")
            mark_effect()
            saved = self.store.replace_channel_slots(cid, raw_slots, now=float(self.air.clock()))
            self.air.notify_change(None, "channel_config", category="config")
            return {"channel_id": cid, "slots": saved}

        if action == "clear_schedule":
            cid = slug(require_str(args.get("channel_id"), "channel_id", max_len=64), "channel_id")
            st_cur = self.config.station
            cur_slots = self.store.list_channel_slots()
            if cid not in cur_slots:
                st_cur.channel(cid)  # Validate channel exists if no orphaned rows present
            # Pre-validate that reverting cid to its static/dynamic default does not conflict with other channels
            remaining_map = {k: v for k, v in cur_slots.items() if k != cid}
            dyn_rows = self.store.list_dynamic_channels()
            base_merged = self.config._station.with_dynamic_channels(dyn_rows) if dyn_rows else self.config._station
            if remaining_map:
                base_merged.with_channel_slots(remaining_map, strict_unknown=False)
            mark_effect()
            removed = self.store.clear_channel_slots(cid)
            self.air.notify_change(None, "channel_config", category="config")
            return {"channel_id": cid, "cleared_slots": removed}

        raise Refusal("invalid_action", f"Unsupported configure action: {action}")

    def _rendering(self) -> VoiceDesk:
        if self._voice_desk is None:
            self._voice_desk = VoiceDesk(self.config, self.air.dialogue_voice, self.max_reply_bytes)
            self.store.register_close(self._voice_desk.close)
        return self._voice_desk

    async def dispatch(self, actor: str | None, tool: str, args: dict, mark_effect, *, grant: str | None = None) -> dict:
        files = AutomaticFiles(self.search.music_dir, lambda: self.hub.vault)
        result = await self._dispatch(actor, tool, args, mark_effect, grant=grant, files=files)
        if tool in ("radio_status", "radio_scripts", "radio_requests") and files.pending:
            # These views are pure reads. Rebuild under current roster, queue and
            # review authority after I/O, without replaying a search or a command.
            await files.verify()
            return await self._dispatch(actor, tool, args, mark_effect, grant=grant, files=files)
        return result

    async def _dispatch(self, actor: str | None, tool: str, args: dict, mark_effect, *,
                        grant: str | None, files: AutomaticFiles) -> dict:
        if tool not in TOOL_SPECS:
            raise Refusal("unknown_tool", "Unknown radio tool")
        if tool in OPERATOR_ONLY_TOOLS and actor is not None:
            raise Refusal("operator_only", f"{tool} is restricted to operator authority")
        schema = TOOL_SPECS[tool][1]
        fields(args, schema.get("required", ()), schema.get("properties", {}).keys())
        report = fields(args["panel_report"], PANEL_REPORT["required"]) if "panel_report" in args else None
        script_sources = None
        if "script_sources" in args:
            named = args["script_sources"]
            if not isinstance(named, list) or len(named) > SCRIPT_SOURCES_MAX:
                raise Refusal("invalid_input", f"script_sources must list at most {SCRIPT_SOURCES_MAX} sources")
            script_sources = [fields(source, SCRIPT_SOURCE["required"]) for source in named]
        break_note = (require_str(args["break_note"], "break_note", max_len=PRIVATE_NOTE_MAX)
                      if "break_note" in args else None)
        self_review = None
        if "self_review" in args:
            note = fields(args["self_review"], SELF_REVIEW["required"])
            self_review = {"voice_segment_id": token(note["voice_segment_id"]),
                           **{key: plain(require_str(note[key], key, max_len=PRIVATE_NOTE_MAX), PRIVATE_NOTE_MAX)
                              for key in ("observation", "change")}}
        allow_station_music: bool | None = (require_bool(args["allow_station_music"], "allow_station_music")
                               if "allow_station_music" in args else None)
        revision = require_str(args["queue_revision"], "queue_revision") if "queue_revision" in args else None

        st = self.config.station
        if "webhook_event_id" in args:
            requested = require_str(args["webhook_event_id"], "webhook_event_id")
            if not grant or grant != requested:
                raise Refusal("unverified_delivery", "This operation requires a host-verified Patchbay delivery")
        elif grant is not None:
            raise Refusal("unexpected_delivery", "No webhook event was requested")
        recipient_action = bool(grant) and tool in RECIPIENT_TOOLS
        if actor is not None and not recipient_action and not st.is_participant(actor):
            raise Refusal("unauthorized_participant", f"'{actor}' is not in the station participant roster")

        if tool == "radio_scripts":
            return self.air.scripts.list(
                actor, grant=grant, file_ready=files.ready,
                script_id=token(args["script_id"]) if "script_id" in args else None,
                channel=slug(args["channel"], "channel") if "channel" in args else None,
                include_closed=require_bool(args.get("include_closed", False), "include_closed"),
                before=token(args["before"]) if "before" in args else None,
                before_revision=require_int(args["before_revision"], "before_revision", minimum=1)
                if "before_revision" in args else None,
                aired_phrase=require_str(args["aired_phrase"], "aired_phrase", max_len=64)
                if "aired_phrase" in args else None,
            )
        if tool in ("radio_script_review", "radio_script_revise", "radio_script_cancel", "radio_script_redispatch"):
            sid = token(args["script_id"])
            revision = require_int(args["revision"], "revision", minimum=1)
            if tool == "radio_script_review":
                verdict = Verdict(require_enum(args["decision"], "decision", set(Verdict)))
                return await self.air.scripts.review(
                    actor, sid, revision, verdict,
                    require_str(args["feedback"], "feedback", max_len=PRIVATE_NOTE_MAX) if "feedback" in args else None,
                    require_str(args["suggestion"], "suggestion", max_len=600) if "suggestion" in args else None,
                    grant, mark_effect,
                    verified_excerpt_id=token(args["verified_excerpt_id"]) if "verified_excerpt_id" in args else None,
                    verified_source=require_bool(args.get("verified_source", False), "verified_source"),
                )
            if tool == "radio_script_redispatch":
                result = self.air.scripts.redispatch(actor, sid, revision, token(args["delivery_id"]))
            elif tool == "radio_script_revise":
                result = self.air.scripts.revise(
                    actor, sid, revision, require_str(args["text"], "text", max_len=600),
                    require_bool(args["consent"], "consent"),
                    require_str(args["listen_for"], "listen_for", max_len=180) if "listen_for" in args else None,
                    break_note=break_note, report=report, script_sources=script_sources,
                    self_review=self_review,
                    allow_station_music=allow_station_music,
                    drop_invitation=require_bool(args.get("drop_invitation", False), "drop_invitation"),
                    drop_track=require_bool(args.get("drop_track", False), "drop_track"),
                    drop_listen_for=require_bool(args.get("drop_listen_for", False), "drop_listen_for"),
                    replacement_track_id=require_str(args["replacement_track_id"], "replacement_track_id")
                    if "replacement_track_id" in args else None,
                )
            else:
                result = self.air.scripts.cancel(actor, sid, revision)
            mark_effect()
            return result

        match tool:
            case "radio_listeners":
                return listeners_payload(self.air, args)

            case "radio_status":
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                reserve_only = require_bool(args.get("music_reserve_only", False), "music_reserve_only")
                desk_only = require_bool(args.get("desk_only", False), "desk_only")
                if ((reserve_only and args.keys() - {"channel", "music_reserve_only"})
                        or (desk_only and args.keys() - {"channel", "desk_only"})):
                    raise ValueError("Choose just one report")
                if "airplay_at" in args and "airplay_offset" not in args:
                    raise ValueError("airplay_at requires airplay_offset")
                if "airplay_offset" in args or "chart" in args:
                    if "queue_offset" in args or "discussion" in args or ("airplay_offset" in args and "chart" in args):
                        raise ValueError("Choose just one report")
                    at = float(self.air.clock())
                    as_of = args.get("airplay_at", at)
                    if type(as_of) not in (float, int) or not 0 < as_of <= at:
                        raise ValueError("Use a valid airplay_at from the first page")
                    channel = st.channel(ch_id) if ch_id else self.air.default_channel(actor, as_of)
                    if not channel.enabled:
                        raise Refusal("channel_disabled", "The channel is disabled")
                    if "chart" in args:
                        require_enum(args["chart"], "chart", {"apple_music"})
                        return await asyncio.to_thread(airplay.apple_chart, st.country)
                    page = require_int(args["airplay_offset"], "airplay_offset", minimum=0, maximum=2**63 - 1)
                    # Keep the same month and ranking while new songs go on air.
                    if page and (not ch_id or "airplay_at" not in args):
                        raise ValueError("Continue with channel and airplay_at from the first page's channel and now")
                    return airplay.overview(self.store, st, channel.id, as_of, page, 20)
                offset = require_int(args.get("queue_offset", 0), "queue_offset", minimum=0)
                discussion = require_bool(args.get("discussion", False), "discussion")
                status = status_payload(self.air, self.hub, actor, ch_id, st, offset, discussion=discussion, files=files)
                if desk_only:
                    # Keep private links in the tool response even when a
                    # full rundown or the dialogue would spill into a file.
                    shift = status["my_active_shift"]
                    return {
                        "now": status["now"], "queue_revision": status["queue_revision"],
                        "channel": {"id": status["channel"]["id"]},
                        "my_active_shift": ({k: shift[k] for k in (
                            "id", "channel", "previous_shift_id", "previous_report",
                        ) if k in shift} if shift else None),
                        **({"my_music_assignments": status["my_music_assignments"]}
                           if "my_music_assignments" in status else {}),
                    }
                if not reserve_only:
                    if not discussion and (plans := self.briefs.my_day_plans(actor, st, status["now"])):
                        return {"my_day_plans": plans, **status}
                    return status
                # Project the same authorized read, including omissions. Long
                # exchanges can otherwise hide the offer in a stored tool result.
                channel = status["channel"]
                return {
                    "now": status["now"], "queue_revision": status["queue_revision"],
                    "channel": {k: channel[k] for k in ("id", "active_host", "next_break", "music_reserve")
                                if k in channel},
                }

            case "radio_search":
                return await search_songs(self.air, self.search, self.hub, actor, args, revision, files, mark_effect)

            case "radio_song_notes":
                track_id = require_str(args["track_id"], "track_id", max_len=128)
                if (cards := self.air.song_cards) is None:
                    raise Refusal("song_notes_off", "This station keeps no song notes")
                track = self.store.get_track(track_id)
                card = cards.card(track_id, float(self.air.clock()), whole=True)
                if track is None or card is None:
                    raise Refusal("unknown_track", "No such song in the catalog. Find it with radio_search first.")
                return {"track_id": track_id, "artist": track["artist"], "title": track["title"], **card}

            case "radio_speak":
                text = require_str(args["text"], "text", max_len=600)
                consent = require_bool(args["consent"], "consent")
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                track_id = require_str(args["track_id"], "track_id", max_len=128) if "track_id" in args else None
                listen_for = require_str(args["listen_for"], "listen_for", max_len=180) if "listen_for" in args else None
                ask_guest = handle(require_str(args["ask_guest"], "ask_guest", max_len=63)) if "ask_guest" in args else None
                question = require_str(args["question"], "question", max_len=240) if "question" in args else None
                thread_id = token(require_str(args["thread_id"], "thread_id", max_len=64)) if "thread_id" in args else None
                request_id = token(require_str(args["request_id"], "request_id", max_len=64)) if "request_id" in args else None
                if actor is None and ch_id is None:
                    ch_id = st.channels[0].id
                return await self.air.speak(
                    actor=actor, text=text, consent=consent, channel=ch_id,
                    excerpt_id=token(args["excerpt_id"]) if "excerpt_id" in args else None,
                    delivery=Delivery(require_enum(args["delivery"], "delivery", set(Delivery))) if "delivery" in args else None,
                    track_id=track_id, listen_for=listen_for, ask_guest=ask_guest,
                    no_reply=require_bool(args.get("no_reply", False), "no_reply"),
                    question=question, thread_id=thread_id, request_id=request_id,
                    panel_reply_id=token(args["panel_reply_id"]) if "panel_reply_id" in args else None,
                    self_review=self_review,
                    break_note=break_note, report=report, script_sources=script_sources,
                    allow_station_music=allow_station_music,
                    queue_revision=revision,
                    mark_effect=mark_effect,
                )

            case "radio_play":
                track_id = require_str(args["track_id"], "track_id", max_len=128)
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                intro = require_str(args["intro"], "intro", max_len=600) if "intro" in args else None
                consent = require_bool(args["consent"], "consent") if "consent" in args else False
                request_id = token(require_str(args["request_id"], "request_id", max_len=64)) if "request_id" in args else None
                return await self.air.play_track(
                    actor=actor, track_id=track_id, channel=ch_id, intro=intro, queue_revision=revision,
                    break_note=break_note, allow_station_music=allow_station_music,
                    delivery=Delivery(require_enum(args["delivery"], "delivery", set(Delivery))) if "delivery" in args else None,
                    consent=consent, request_id=request_id, mark_effect=mark_effect,
                )

            case "radio_inbox":
                if grant is not None:
                    fields(args, ("webhook_event_id",))
                    return panel_delivery(self.air, actor, grant)
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                inc_hist = require_bool(args.get("include_history", True), "include_history")
                offset = require_int(args.get("question_offset", 0), "question_offset", minimum=0)
                return inbox_payload(self.air, actor, ch_id, inc_hist, question_offset=offset)

            case "radio_panel_reply":
                ask_id = token(require_str(args["ask_id"], "ask_id", max_len=64))
                validate_delivery = None
                identity_fields = None
                if grant is not None:
                    fields(args, ("webhook_event_id", "question_revision", "ask_id", "decision"),
                           ("text", "consent", "reason", "submit_for_review"))
                    expected = require_str(args["question_revision"], "question_revision")

                    def validate_delivery():
                        current = panel_delivery(self.air, actor, grant)
                        if current["ask_id"] != ask_id or current.get("question_revision") != expected:
                            raise Refusal("invitation_changed", "Read the same invitation again before answering")
                        return {key: current[key] for key in (
                            "webhook_event_id", "question_revision", "installation", "output",
                            "ask_id", "guest", "channel", "thread_id",
                        )}

                    identity_fields = validate_delivery()
                elif "question_revision" in args:
                    raise Refusal("unverified_delivery", "A question revision requires its verified delivery")
                decision = ReplyDecision(require_enum(args["decision"], "decision", {"accept", "decline"}))
                consent = require_bool(args["consent"], "consent") if "consent" in args else None
                text = require_str(args["text"], "text", max_len=480) if "text" in args else None
                reason = require_str(args["reason"], "reason", max_len=160) if "reason" in args else None
                callout_guest = handle(require_str(args["callout_guest"], "callout_guest", max_len=63)) if "callout_guest" in args else None
                cue = fields(args["backchannel"], ("text", "at_ms")) if "backchannel" in args else None
                response = await self.air.panel_reply(
                    actor=actor, ask_id=ask_id, decision=decision, consent=consent,
                    revalidate_invitation=validate_delivery,
                    share_for_review=require_bool(args.get("share_for_review", False), "share_for_review"),
                    submit_for_review=require_bool(args.get("submit_for_review", False), "submit_for_review"),
                    self_review=self_review,
                    text=text, reason=reason, callout_guest=callout_guest, backchannel=cue, mark_effect=mark_effect,
                )
                if identity_fields is not None:
                    return {**response, "panel_delivery": identity_fields}
                return response

            case "radio_panel_withdraw":
                ask_id = token(require_str(args["ask_id"], "ask_id", max_len=64))
                reason = require_str(args["reason"], "reason", max_len=160) if "reason" in args else None
                return await self.air.panel_withdraw(
                    actor=actor, ask_id=ask_id, reason=reason, mark_effect=mark_effect,
                )

            case "radio_standby_reply":
                offer_id = token(require_str(args["offer_id"], "offer_id", max_len=64))
                decision = ReplyDecision(require_enum(args["decision"], "decision", {"accept", "decline"}))
                consent = require_bool(args["consent"], "consent") if "consent" in args else None
                text = require_str(args["text"], "text", max_len=600) if "text" in args else None
                track_id = require_str(args["track_id"], "track_id", max_len=128) if "track_id" in args else None
                listen_for = require_str(args["listen_for"], "listen_for", max_len=180) if "listen_for" in args else None
                reason = require_str(args["reason"], "reason", max_len=160) if "reason" in args else None
                return await self.air.standby_reply(
                    actor=actor,
                    offer_id=offer_id,
                    decision=decision,
                    consent=consent,
                    text=text,
                    track_id=track_id,
                    listen_for=listen_for,
                    reason=reason,
                    mark_effect=mark_effect,
                )

            case "radio_newsroom":
                return await handle_newsroom(self.air, actor, args, mark_effect)

            case "radio_requests":
                now = float(self.air.clock())
                ch_id = (
                    slug(require_str(args["channel"], "channel", max_len=64), "channel")
                    if "channel" in args else self.air.default_channel(actor, now).id
                )
                ch = st.channel(ch_id)
                status_raw = require_enum(
                    args.get("status", "pending"), "status",
                    {"pending", "played", "replied", "dismissed", "all"},
                )
                lim = require_int(args.get("limit", 20), "limit", minimum=1, maximum=50)
                status_filter = None if status_raw == "all" else RequestStatus(status_raw)
                priority_since = None
                if status_filter == RequestStatus.PENDING and self.air.prepare_panel:
                    show, start, _ = ch.current_show(now, st.tz())
                    if show and show.panelists:
                        priority_since = start
                rows = self.store.list_listener_requests(
                    channel=ch_id, status=status_filter, limit=lim, priority_since=priority_since,
                    reserved=self.air.scripts.reserved_requests(ch_id, now) if priority_since is not None else None,
                )
                choices = song_choices(self.air, [row["track"] for row in rows if row.get("track")], files, ch_id)
                return {
                    "channel": ch_id,
                    "untrusted_listener_data": True,
                    "requests": [
                        {
                            "request_id": r["id"],
                            "channel": r["channel"],
                            "listener_name": r["listener_name"],
                            "query_text": r["query_text"],
                            "note": r["note"],
                            "status": r["status"],
                            "queued_segment_id": r["queued_segment_id"],
                            "track": choices.get(r["track_id"]),
                            "created_at": r["created_at"],
                        }
                        for r in rows
                    ],
                }

            case "radio_request_reply":
                req_id = token(require_str(args["request_id"], "request_id", max_len=64))
                new_status = RequestStatus(
                    require_enum(args["status"], "status", {"played", "replied", "dismissed"})
                )
                existing = self.store.get_listener_request(req_id)
                if existing is None:
                    raise Refusal("not_found", "Listener request not found")
                now = float(self.air.clock())
                self.air._check_host_authority(st, st.channel(existing["channel"]), actor, now)
                if existing["status"] == new_status:
                    return {"request_id": req_id, "channel": existing["channel"], "status": new_status.value}
                if new_status == RequestStatus.PLAYED:
                    raise Refusal("not_played", "Pass request_id with the track. Playback confirms the request.")
                linked = existing.get("reply_segment_id")
                if existing["status"] != RequestStatus.PENDING or (
                    linked and (self.store.get_segment(linked) or {}).get("status") == "queued"
                ):
                    raise Refusal("already_handled", "This request is already queued or handled")
                mark_effect()
                self.store.update_listener_request(
                    req_id, status=new_status, handled_by=actor or "operator", now=now,
                )
                return {"request_id": req_id, "channel": existing["channel"], "status": new_status.value}

            case "radio_control":
                cmd = ControlCommand(require_enum(args["command"], "command", {"pause", "resume", "skip", "stop"}))
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                res = await self.air.control(actor=actor, command=cmd, channel=ch_id, mark_effect=mark_effect)
                if cmd == ControlCommand.STOP and res.get("channel"):
                    res["cleared_cues"] = self.hub.stage.clear_channel(res["channel"], now=float(self.air.clock()))
                    self.air.notify_change(res["channel"], "stage_clear")
                return res

            case "radio_media":
                action = require_enum(args["action"], "action", {"register", "list", "get"})
                if action == "list":
                    kind = require_enum(args["kind"], "kind", set(ASSET_KINDS)) if "kind" in args else None
                    origin = require_enum(args["origin"], "origin", set(ORIGINS)) if "origin" in args else None
                    ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel") if "channel" in args else None
                    q = require_str(args["query"], "query", max_len=160) if "query" in args else None
                    lim = require_int(args.get("limit", 30), "limit", minimum=1, maximum=100)
                    items = self.hub.vault.search(kind=kind, origin=origin, channel=ch_id, query=q, limit=lim)
                    return {"count": len(items), "assets": items, "summary": self.hub.vault.summary()}
                if action == "get":
                    aid = require_str(args.get("asset_id"), "asset_id", max_len=64)
                    return {"asset": self.hub.vault.require(aid)}
                reg_args = {k: v for k, v in args.items() if k != "action"}
                now = float(self.air.clock())
                if "channel" in reg_args:
                    ch_obj = st.channel(slug(require_str(reg_args["channel"], "channel", max_len=64), "channel"))
                    self.air._check_host_authority(st, ch_obj, actor, now)
                elif actor is not None and not st.is_host(actor):
                    raise Refusal("unauthorized_host", f"'{actor}' is not configured as a broadcast host")
                asset = await self.hub.vault.register_existing_async(
                    actor or "operator", reg_args, allow_any_path=(actor is None), mark_effect=mark_effect,
                )
                return await asset_reply(self.air, self.search, self.hub, asset, actor, reg_args.get("duration"))

            case "radio_generate":
                gen_args = dict(args)
                now = float(self.air.clock())
                if "channel" in gen_args:
                    ch_obj = st.channel(slug(require_str(gen_args["channel"], "channel", max_len=64), "channel"))
                else:
                    ch_obj = self.air.default_channel(actor, now)
                    gen_args["channel"] = ch_obj.id
                self.air._check_host_authority(st, ch_obj, actor, now)
                asset = await self.hub.vault.generate_async(actor or "operator", gen_args, mark_effect=mark_effect)
                return await asset_reply(self.air, self.search, self.hub, asset, actor)

            case "radio_cue":
                ch_id = slug(require_str(args["channel"], "channel", max_len=64), "channel")
                now = float(self.air.clock())
                ch = st.channel(ch_id)
                self.air._check_host_authority(st, ch, actor, now)
                if actor and self.air.uses_station_breaks and (
                    any(args.get(field) for field in ("audio_asset", "video_url", "apple_music", "spotify_uri"))
                    or self.hub.stage.visual_has_audio(args.get("visual_asset"))
                ):
                    raise Refusal("introduction_required", "Introduce the track through radio_speak with track_id")
                cue = self.hub.stage.cue(actor or "operator", args, vault=self.hub.vault, mark_effect=mark_effect)
                if not cue["duplicate"]:
                    _, slot_start, _ = ch.current_show(now, st.tz())
                    self.air.record_host_response(ch_id, actor, now, slot_start=slot_start)
                    self.air.stage_started(ch_id, now)
                self.air.notify_change(ch_id, "stage_cue")
                return {"cue": cue}

            case "radio_voices":
                return await self._rendering().invoke(args, mark_effect)

            case "radio_configure":
                return await self._handle_configure(args, mark_effect)

        raise Refusal("unknown_tool", "Unhandled radio tool")

    async def call(self, name: str, args: dict, *, previous_pending: bool = False,
                   host_ready: Callable[[], None] | None = None) -> dict:
        operator = name == "lane_operator"
        effect_started = False

        def mark_effect():
            nonlocal effect_started
            effect_started = True

        try:
            validate_json(args)
            if name == "lane_observe":
                return tool_result(self.snapshot(args), summary="Radio air state")
            if name == "lane_tool_effects":
                fields(args)
                # The host asks this last. With this answer it offers the tools.
                after_send(self.host_has_tools.set if host_ready is None else host_ready)
                return tool_result({"tools": {"radio_status": "reads_only"}})
            if name in ("lane_host_requests", "lane_host_result"):
                if self.station_host is None:
                    raise OSError("The radio host is unavailable")
                mark_effect()
                return await self.station_host.call(name, args)
            if operator:
                fields(args, OPERATOR["required"])
                profile = (args["tool"] == "radio_voices" and isinstance(args["arguments"], dict)
                           and args["arguments"].get("action") in ("status", "save"))
                if args["tool"] == "radio_settings" or profile:
                    if self.station_host is None:
                        raise Refusal("unavailable", "The radio host is unavailable")
                    equipment = self._rendering().equipment() if profile and not previous_pending else None
                    reply, changed = await self.station_host.operator(
                        args, previous_pending=previous_pending, equipment=equipment)
                    if changed:
                        mark_effect()
                        self.air.notify_change(None, "channel_config", category="config")
                    return reply
                actor = None
            elif name == "lane_call":
                fields(args, CALL["required"], ("webhook_event_id",))
                fields(args["caller"], ("kind", "name"))
                if args["caller"]["kind"] != "keeper":
                    raise Refusal("invalid_caller", "A Keeper identity is required")
                actor = handle(args["caller"]["name"])
            else:
                raise Refusal("invalid_entrypoint", "Use a MASC host connection")

            if previous_pending and args["tool"] != "radio_status":
                raise Refusal("controller_busy", "Check radio_status again after the previous operation settles.")
            if args["tool"] == "radio_shifts":
                if self.station_host is None:
                    raise Refusal("unavailable", "The radio host is unavailable")
                reply, signals_ready = await self.station_host.shifts(
                    name, args, previous_pending=previous_pending, outputs=self.air.wired_outputs)
                if signals_ready:
                    self.store.notify_signal_listeners()
                return reply
            controller = self.store.controller_generation
            result = await self.dispatch(actor, args["tool"], args["arguments"], mark_effect,
                                         grant=args.get("webhook_event_id"))
            if operator:
                result = {"status": "confirmed", "result": result}
                if (args["tool"] in READ_TOOLS
                        or (args["tool"] == "radio_voices" and args["arguments"]["action"] in ("health", "preview_result"))):
                    result["io.github.jeong-sik/masc.observation-effect"] = "reads_only"
                if args["tool"] == "radio_voices":
                    return tool_result(result, summary="Radio voice settings")
            response = tool_result(result)
            if actor and args["tool"] == "radio_scripts" and (grant := args.get("webhook_event_id")):
                def delivered() -> None:
                    if controller == self.store.controller_generation:
                        self.air.scripts.review_returned(actor, grant, result)
                after_send(delivered)
            return response
        except (Refusal, ValueError, InvalidInput, OSError, sqlite3.Error, TypeError, KeyError, OverflowError) as exc:
            is_rejection = isinstance(exc, (Refusal, ValueError, InvalidInput))
            unknown = effect_started or (not is_rejection)
            code = exc.code if isinstance(exc, Refusal) else ("unavailable" if unknown else "refused")
            message = "Radio service temporarily unavailable" if unknown else str(exc)[:240]
            payload = {"code": code, "message": message}
            if not unknown and isinstance(exc, GuestQuestionFields):
                payload["question_fields"] = exc.question_fields
            if operator:
                return tool_result({
                    "status": "outcome_unknown" if unknown else "failed_before_effect",
                    "result": payload,
                })
            return tool_result(
                payload,
                error=True,
                effect="effect_outcome_unknown" if unknown else "proven_pre_effect",
                error_class="runtime_failure" if unknown else "workflow_rejection",
            )


async def air_loop(air: AirEngine):
    while True:
        delay = AIR_TICK_SECONDS
        try:
            await air.tick()
            # A polling interval must not become silence after every song.
            delay = air.next_tick_delay(delay)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            LOG.warning("Air tick error (%s): %s", type(exc).__name__, exc)
        await air.wait_for_boundary(delay)

def _validate_optional_spotify_toml(path: Path | None) -> bool:
    if path is None:
        return False
    try:
        load_spotify_toml(path)
        return True
    except FileNotFoundError:
        return False
    except OSError as exc:
        raise ValueError(f"spotify.toml cannot be read safely: {exc.strerror or type(exc).__name__}") from None

async def listener_loop(air: AirEngine):
    sampler = ListenerSampler()
    while True:
        wait = LISTENER_REPORT_SECONDS_MIN
        try:
            # Reading the station can reload dynamic channels from the store.
            st = air.config.station
            enabled = [ch.id for ch in st.channels if ch.enabled]
            wait = sampler.tick(air.store.listeners, st.listener_counts, enabled, float(air.clock()))
        except sqlite3.Error as exc:
            # The next tick samples again; this hour keeps one sample fewer.
            LOG.warning("Listener sample not stored (%s)", type(exc).__name__)
        await asyncio.sleep(wait)


async def prepare_handover(air: AirEngine, ffmpeg: str | None):
    # The HTTP listener and the clock must never wait for this optional render.
    air.handover_tone = await asyncio.to_thread(HandoverTone.prepare, ffmpeg)

def _log_failed_task(task: asyncio.Task[None]) -> None:
    if not task.cancelled() and (exc := task.exception()) is not None:
        LOG.error("A background task of the station ended", exc_info=exc)


async def serve(args):
    import station_service

    path = getattr(args, "station_socket", None)
    if path and not args.station_service:
        raise ValueError("Start the native controller from the published lane.toml")
    if not path and getattr(args, "station_service", False):
        raise ValueError("--station-service requires --station-socket")
    hold_clock_priority()
    loop = asyncio.get_running_loop()
    current_task = asyncio.current_task()
    registered = False
    if current_task is not None:
        with contextlib.suppress(NotImplementedError):
            loop.add_signal_handler(signal.SIGTERM, current_task.cancel)
            registered = True
    try:
        with contextlib.ExitStack() as resources:
            root = directory(args.state_dir)
            resources.enter_context(station_service.exclusive(root / "radio-clock.lock"))
            sock = resources.enter_context(station_service.bind_socket(path)) if path else None
            await run_station(args, sock)
    finally:
        if registered:
            with contextlib.suppress(NotImplementedError):
                loop.remove_signal_handler(signal.SIGTERM)


async def _publication_line(program: str, folder: Path) -> bytes:
    # Keep the pipe independent of Process.wait(). A detached helper can
    # inherit stdout and outlive the entire group of the publisher.
    reader = asyncio.StreamReader()
    left, right = os.pipe()
    with os.fdopen(right, "wb", buffering=0) as writer:
        transport, _ = await asyncio.get_running_loop().connect_read_pipe(
            lambda: asyncio.StreamReaderProtocol(reader), os.fdopen(left, "rb", buffering=0))
        try:
            child = await asyncio.create_subprocess_exec(
                program, "radio-install", "--publication", str(folder),
                stdin=asyncio.subprocess.DEVNULL, stdout=writer, start_new_session=True,
            )
            writer.close()
            try:
                async with asyncio.timeout(STATION_HANDSHAKE_TIMEOUT):
                    line = await reader.readline()
                    if await reader.read(1) or await child.wait() != 0:
                        raise ValueError("Invalid station card response")
                    return line
            finally:
                if child.returncode is None:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(child.pid, signal.SIGKILL)
                    await end_process(child)
        finally:
            transport.close()


async def publication(program: str, folder: Path) -> dict[str, str]:
    """Ask the publisher once. A missing card cannot veto a broadcast."""
    try:
        card = json.loads(await _publication_line(program, folder))
        if (isinstance(card, dict) and "radio_version" in card
                and card.keys() <= {"radio_version", "radio_commit", "radio_published"}
                and all(isinstance(field, str) for field in card.values())):
            return card
        LOG.warning("The radio publisher returned an invalid station card")
    except (OSError, ValueError, RecursionError) as exc:
        LOG.warning("The radio publisher could not supply the station card (%s)", type(exc).__name__)
    return {"radio_version": "unknown"}


async def run_station(args, sock):
    version, wired_outputs = _load_wired_outputs(HERE / "lane.toml")
    workspace = workspace_root(args.base_path) if args.base_path else None
    review = args.presenter_review
    if review == PresenterReview.PATCH and args.data_dir is None:
        raise ValueError("script_verdict needs --data-dir with station.toml")
    program = args.patchbay_worker
    if (workspace and args.masc_port) or review == PresenterReview.PATCH:
        program = shutil.which(program)
        if program is None:
            raise ValueError("Install masc-addon-worker or pass --patchbay-worker")
    store = RadioStore(args.state_dir)
    tasks: list[asyncio.Task] = []
    web_shutdown = None
    air: AirEngine | None = None
    spotify: SpotifySync | None = None
    connections = contextlib.AsyncExitStack()
    try:
        if sock is not None:
            from station_service import station_link
            ready = await connections.enter_async_context(station_link(sock, args))
        if args.mode:
            # Before the mode closes playing segments: a reading cut off by the restart reads again.
            store.interrupt_open_readings(time.time())
            store.set_mode(PlaybackMode(args.mode))
        config = LiveConfig(
            args.data_dir,
            dynamic_provider=store.list_dynamic_channels,
            schedule_provider=store.list_channel_slots,
        )
        if config.seed_library_path and config.seed_library_path.exists():
            store.seed_library(config.seed_library_path)

        apple_origin = (
            (args.origin or f"http://127.0.0.1:{args.web_port}")
            if args.web_port
            else config.station.outlet
        )
        search = TrackSearcher(
            store,
            music_dir=args.music_dir,
            ffprobe=_resolve_ffprobe(args.ffmpeg) if args.ffmpeg else None,
            allow_youtube=not args.no_youtube,
            allow_live_network=True,
            spotify_toml=args.spotify_toml or config.spotify_path,
            apple_token_file=args.apple_music_token_file,
            apple_origin=apple_origin,
            recording_bin=args.recording,
        )
        search.start_recording_decider()
        if args.music_dir:
            await search.scan_local_music_async()

        bgm_dirs = tuple(
            d for d in (((args.data_dir / "intervals") if args.data_dir else None), args.music_dir)
            if d is not None
        )
        voice_options = dict(
            audio_dir=store.audio_dir,
            voices_path=config.voices_path,
            elevenlabs_key_file=args.elevenlabs_key_file,
            voice_python=args.voice_python,
            voice_model_dir=args.voice_model_dir,
            ffmpeg=args.ffmpeg,
            runtime_tts=args.runtime_tts,
            base_path=args.base_path,
            masc_port=args.masc_port,
            bgm_dirs=bgm_dirs,
        )
        voice = VoiceSynthesizer(**voice_options, config=config)
        dialogue_model = getattr(args, "dialogue_model", None)
        dialogue_voice = DialogueVoices(config, dialogue_model, health=voice.health, **voice_options)
        dialogue_chime = None
        if getattr(args, "dialogue_chime", False):
            dialogue_chime = await asyncio.to_thread(DialogueChime.prepare, voice.ffmpeg)
        allowed_roots = tuple(r for r in (args.music_dir, args.media_dir) if r is not None)
        hub = BroadcastHub(
            args.state_dir,
            ffmpeg=args.ffmpeg,
            image_gen=args.image_gen,
            video_gen=args.video_gen,
            music_gen=args.music_gen,
            allowed_roots=allowed_roots,
        )
        store.register_close(hub.close)
        spotify = (
            SpotifySync(Soloist(args.spotify_soloist, device_name=config.station.device_name))
            if args.spotify_soloist else None
        )
        local = LocalPlayback(
            enabled=args.local_audio,
            music_dir=args.music_dir,
            vault_root=hub.vault.root,
            vault_file_fn=hub.vault.file_path_async,
            spotify_sync=spotify if args.local_audio else None,
        )
        def _on_track_queued(track_id: str) -> None:
            if not search.allow_live_network or store.is_resolution_fresh(track_id):
                return
            if not (search.has_apple_credentials() or search.has_spotify_credentials() or search.yt_dlp):
                return
            try:
                loop = asyncio.get_running_loop()
            except RuntimeError:
                return

            async def _resolve() -> None:
                try:
                    await search.resolve_track_bundle_async(
                        track_id,
                        country=config.station.country,
                        unavailable_youtube=config.recording_access.unavailable_youtube_embeds,
                    )
                except Exception:
                    LOG.debug("Queued track resolution failed for %s", track_id, exc_info=True)

            task = loop.create_task(_resolve())
            search._bg_tasks.add(task)
            task.add_done_callback(search._bg_tasks.discard)

        air = AirEngine(
            store,
            config,
            voice,
            dialogue_voice=dialogue_voice,
            dialogue_chime=dialogue_chime,
            prepare_panel=getattr(args, "prepare_panel", False),
            local_playback=local,
            vault=hub.vault,
            local_channel=args.local_channel,
            wired_outputs=wired_outputs,
            presenter_review=review,
            installation=args.installation,
            companion=program,
            stage_active_fn=hub.stage.has_audio,
            on_track_queued=_on_track_queued,
        )
        sync_feeds(air, args.data_dir)
        await air.music.refresh()
        revision = await reload_station_breaks(air, args.data_dir, None)
        reading_revision = await reload_readings(air, args.data_dir, None)
        if decide := getattr(args, "decide", None):
            air.decider = Decider(decide)
            air.shadow = ClockShadow(air.decider, args.state_dir)
        # A public receiver reports its page and code with each schedule poll.
        receiver = ReceiverWatch(HERE) if args.web_port else None
        notes = NotesShelf(args.data_dir / "song-notes.sqlite3") if args.data_dir else None
        air.song_cards = SongCards(store.db, notes) if notes else None
        # The first host call opens the process. A web-only station has no caller.
        station_host = StationHost(program, args.state_dir, args.data_dir, args.max_reply_bytes)
        connections.push_async_callback(station_host.close)
        # Bind the installed media capabilities before reconciling any reviewed excerpts.
        worker = RadioWorker(store, config, search, air, hub=hub, max_reply_bytes=args.max_reply_bytes,
                             station_host=station_host, receiver=receiver, build=await publication(program, HERE))
        air.reconcile_on_boot()
        for ch in config.station.channels:
            if not ch.enabled:
                continue
            cur = store.current_segment(ch.id)
            if cur and cur.get("track_id"):
                _on_track_queued(cur["track_id"])
            for qseg in store.queued_segments(ch.id, limit=20):
                if qseg.get("track_id"):
                    _on_track_queued(qseg["track_id"])

        if args.web_port:
            try:
                from web import start_web_servers
            except ModuleNotFoundError as exc:
                if exc.name in ("web", "aiohttp"):
                    raise RuntimeError("Embedded web receiver requires web.py and aiohttp") from exc
                raise
            web_shutdown = await start_web_servers(
                store, config, search, air,
                companion=program,
                port=args.web_port,
                origin=args.origin or f"http://127.0.0.1:{args.web_port}",
                local_port=args.local_port,
                hub=hub,
                apple_token_file=args.apple_music_token_file,
                spotify=spotify,
                receiver=receiver,
                notes=notes,
            )

        tasks = [
            asyncio.create_task(air_loop(air)),
            asyncio.create_task(daily_loop(air, args.data_dir, program=program)),
            asyncio.create_task(station_break_loop(air, args.data_dir, revision)),
            asyncio.create_task(reading_loop(air, args.data_dir, reading_revision)),
            asyncio.create_task(news_loop(air, args.data_dir)),
            asyncio.create_task(weather_loop(air, args.data_dir)),
            asyncio.create_task(traffic_loop(air, args.data_dir)),
            asyncio.create_task(reserve_loop(air, args.data_dir)),
            asyncio.create_task(signal_loop(air, workspace, args.masc_port, args.installation,
                                            host_has_tools=worker.host_has_tools, program=program)),
            asyncio.create_task(listener_loop(air)),
        ]
        if air.song_cards:
            tasks.append(asyncio.create_task(notes_loop(
                air.song_cards, languages=lambda: reading_languages(config.station.language), clock=air.clock)))
        if getattr(args, "dialogue_chime", False):
            tasks.append(asyncio.create_task(prepare_handover(air, voice.ffmpeg)))
        for task in tasks:
            task.add_done_callback(_log_failed_task)

        if sock is None:
            await requests(worker, args.max_reply_bytes, args.installation, version)
        else:
            ready.set_result((worker, version))
            await asyncio.Future()
    finally:
        try:
            try:
                await connections.aclose()
            except OSError as exc:
                LOG.warning("Radio controller shutdown failed: %s", exc)
            for task in tasks:
                task.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)
            if web_shutdown is not None:
                try:
                    await web_shutdown()
                except Exception as exc:
                    LOG.warning("Radio web server shutdown failed: %s", exc)
            if air is not None:
                try:
                    await air.shutdown()
                except Exception as exc:
                    LOG.warning("Air engine shutdown failed: %s", exc)
            if search is not None:
                try:
                    await search.cancel_background_tasks()
                except Exception as exc:
                    LOG.warning("Search background task shutdown failed: %s", exc)
        finally:
            try:
                if spotify is not None:
                    try:
                        await asyncio.to_thread(spotify.stop)
                    except Exception as exc:
                        LOG.warning("Spotify Soloist shutdown stop failed: %s", exc)
            finally:
                store.close()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--station-socket", type=Path, help="Private Unix socket of a separately supervised station")
    service = parser.add_mutually_exclusive_group()
    service.add_argument("--station-service", dest="station_service", action="store_const", const="direct",
                         help="Run a standalone station with its own command line")
    service.add_argument("--published-service", dest="station_service", action="store_const", const="published",
                         help="Use the launcher declared in this package's radio-service.toml")
    parser.add_argument("--max-reply-bytes", type=int, default=524288)
    parser.add_argument("--patchbay-worker", default="masc-addon-worker")
    parser.add_argument("--presenter-review", type=PresenterReview, choices=list(PresenterReview),
                        default=PresenterReview.INVITATION)
    parser.add_argument("--base-path", type=Path)
    parser.add_argument("--masc-port", type=int)
    parser.add_argument("--installation", default=NAME)
    parser.add_argument("--data-dir", type=Path, help="External station config dir (station.toml, voices.json, spots.json, library.json, spotify.toml)")
    parser.add_argument("--music-dir", type=Path, help="Optional local audio files folder")
    parser.add_argument("--media-dir", type=Path, help="Optional local images/video/audio folder allowed for Keeper vault registration")
    parser.add_argument("--mode", choices=("live", "rehearsal", "off"), default=None)
    parser.add_argument("--ffmpeg", type=str)
    parser.add_argument("--decide", type=str,
                        help="masc-radio-decide. The clock records the model's choice beside its own (RFC #60381 stage 1)")
    parser.add_argument("--recording", type=str,
                        help="Path to masc-radio-recording. The worker delegates recording search planning and selection to it")
    parser.add_argument("--elevenlabs-key-file", type=Path)
    parser.add_argument("--dialogue-chime", action="store_true",
                        help="Use station chimes for late guest replies and notices too long for a show change")
    parser.add_argument("--prepare-panel", action="store_true",
                        help="Invite the named panel Keeper when a question is ready in the live queue")
    parser.add_argument("--dialogue-model", choices=list(DialogueModel),
                        help="Enable voice profiles with a default workspace, Supertonic or ElevenLabs dialogue model")
    parser.add_argument("--runtime-tts", action="store_true", help="Enable MASC runtime TTS fallback (masc voice-render)")
    parser.add_argument("--voice-python", type=str, help="Optional Python binary with local Supertonic TTS installed")
    parser.add_argument("--voice-model-dir", type=Path, help="Optional local Supertonic ONNX model directory")
    parser.add_argument("--apple-music-token-file", type=Path, help="Optional chmod 600 Apple MusicKit developer JWT file")
    parser.add_argument("--spotify-toml", type=Path, help="Optional chmod 600 TOML file with [spotify] client_id/client_secret (defaults to <data-dir>/spotify.toml)")
    parser.add_argument("--spotify-soloist", type=Path, help="Optional chmod 700 Spotify Soloist pairing dir (loopback only)")
    parser.add_argument("--image-gen", type=Path, help="Optional pluggable image generator executable")
    parser.add_argument("--video-gen", type=Path, help="Optional pluggable video generator executable")
    parser.add_argument("--music-gen", type=Path, help="Optional pluggable music generator executable")
    parser.add_argument("--local-audio", action="store_true", help="Play speech and local audio on host speaker")
    parser.add_argument("--local-channel", type=str, help="Channel slug monitored on host speaker when --local-audio is set")
    parser.add_argument("--no-youtube", action="store_true", help="Disable live YouTube track search")
    parser.add_argument("--web-port", type=int, help="Optional embedded HTTP web listener port")
    parser.add_argument("--origin", type=str, help="Public origin URL for web listener (e.g. https://radio.example.org)")
    parser.add_argument("--local-port", type=int, help="Optional secondary local loopback HTTP port")
    return parser


if __name__ == "__main__":
    os.umask(0o077)
    host_log = logging.StreamHandler()
    host_log.setFormatter(HostLogFormatter("%(asctime)s %(name)s %(message)s"))
    logging.basicConfig(handlers=[host_log], level=logging.INFO)
    with contextlib.suppress(asyncio.CancelledError):
        settings = build_parser().parse_args()
        if settings.station_service:
            from station_service import invocation
            settings.station_command = invocation(settings.station_service, sys.orig_argv)
        asyncio.run(serve(settings))
