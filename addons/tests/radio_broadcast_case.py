"""A station on the air at 16:15 with two presenters, and the calls its tests share."""

from __future__ import annotations

import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts, attach_station_host
from air import AirEngine, LocalPlayback
from models import (
    LiveConfig,
    SegmentKind,
    SignalKind,
    TrackSource,
)
from protocol import webhook_event_id
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from worker import RadioWorker


class BroadcastCase(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.cfg_path = self.data_dir / "station.toml"
        self.cfg_path.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        os.chmod(self.cfg_path, 0o600)
        self.now = _kst_ts(16, 15)  # 16:15 KST: host-a on main, host-b on cinema

        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.voice = FakeVoice(self.store.audio_dir)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.air = AirEngine(
            self.store, self.config, self.voice,
            local_playback=LocalPlayback(enabled=False),
            wired_outputs={"mic-host-a", "mic-host-b", "panel-host-b", "panel-guest-c", "requests", "cue"},
            clock=lambda: self.now,
        )
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)
        attach_station_host(self, self.worker)
        # Seed one verified track
        self.track = self.store.upsert_track(
            track_id="dQw4w9WgXcQ",
            source=TrackSource.YOUTUBE,
            artist="Ennio Morricone",
            title="Cinema Paradiso [Official Audio]",
            seconds=185,
            channel="Official Soundtrack - Topic",
            added_by="host-b",
        )

    async def asyncTearDown(self):
        await self.air.shutdown()
        self.store.close()
        self.tmp.cleanup()

    async def _call_keeper(self, actor: str, tool: str, arguments: dict) -> dict:
        return await self.worker.call("lane_call", {
            "tool": tool, "arguments": arguments, "caller": {"kind": "keeper", "name": actor},
        })

    async def _call_op(self, tool: str, arguments: dict) -> dict:
        return await self.worker.call("lane_operator", {"tool": tool, "arguments": arguments})

    def _station_track(self, title, channel="main"):
        row = self.store.enqueue_segment(
            channel=channel, kind=SegmentKind.TRACK, duration=180, speaker="station",
            title=title, track_id=self.track["id"], now=self.now,
        )
        return self.store.start_segment(row["id"], self.now)

    def _add_substitute(self):
        schedule = MULTI_CHANNEL_TOML.replace(
            'hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-c"]'
        )
        self.cfg_path.write_text(schedule)
        self.config.reload_strict()

    async def _question_during_music(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        return await self.air.speak(actor="host-a", text="어느 악기부터 들리세요?", consent=True,
                                    ask_guest="guest-c", question="어느 악기부터 들리세요?")

    async def _prepared_followup(self, turn, guest="guest-c", question="한 박이요? 그럼 제가 지각한 거네요?"):
        reply = await self._call_keeper("host-a", "radio_speak", {
            "channel": "main", "text": question, "question": "답을 이어주세요.",
            "thread_id": turn["panel_ask"]["thread_id"], "ask_guest": guest, "consent": True,
        })
        self.assertFalse(reply["isError"], reply)
        return reply["structuredContent"]

    async def _live_fork(self, turn=None):
        if turn is None:
            turn = await self.ask_before_music()
        ask = turn["panel_ask"]["ask_id"]
        sig, = [row for row in self.store.due_signals(self.now, limit=50, prepare_panel=self.air.prepare_panel)
                if row["kind"] == SignalKind.PANEL_ASK and json.loads(row["payload_json"])["ask_id"] == ask]
        self.assertTrue(self.store.begin_signal_delivery(sig))
        grant = webhook_event_id("radio", sig["binding"], sig["id"])
        current = await self.worker.dispatch("guest-c", "radio_inbox", {"webhook_event_id": grant},
                                             lambda: None, grant=grant)
        return {"tool": "radio_panel_reply", "caller": {"kind": "keeper", "name": "guest-c"},
                "webhook_event_id": grant, "arguments": {
                    "webhook_event_id": grant, "ask_id": ask, "question_revision": current["question_revision"],
                    "decision": "accept", "consent": True, "text": "I hear the bass."}}

    async def _panel_inbox_entry(self, turn, guest="guest-c", *, history=True):
        response = await self._call_keeper(guest, "radio_inbox", {"channel": "main", "include_history": history})
        self.assertFalse(response["isError"], response)
        return next(q for q in response["structuredContent"]["questions"]
                    if q["ask_id"] == turn["panel_ask"]["ask_id"])

    async def _pump_invitations(self, *, receipt="retained"):
        from signal_delivery import pump_signals_once

        with patch("signal_delivery.deliver", return_value=(receipt, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        return [call for call in send.await_args_list if call.args[5] == SignalKind.PANEL_ASK]

    async def _restart_for_panel(self, *, connected):
        prepare = self.air.prepare_panel
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.voice = FakeVoice(self.store.audio_dir)
        outputs = {"mic-host-a", "cue"}
        if connected:
            outputs.add("panel-guest-c")
        self.air = AirEngine(self.store, self.config, self.voice, prepare_panel=prepare,
                             wired_outputs=outputs, clock=lambda: self.now)
        self.air.reconcile_on_boot()
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)

    def _add_breaks(self):
        clips = [
            StationClip("Station notice", "Station notice begins", "station-notice.mp3", 8, None),
            StationClip("Our instrumental", "Station original begins", "station-original.mp3", 37, 6,
                        Rotation("original")),
        ]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    def _with_campaign(self):
        self._add_breaks()
        campaign = StationClip("Campaign", "Station campaign", "station-campaign.mp3", 9, None,
                               Rotation("campaign", (6,), ("main",), self.now - 8 * 60, self.now + 86400, 30))
        (self.store.audio_dir / campaign.filename).write_bytes(b"ID3CAMPAIGN")
        self.air.breaks = StationBreaks(self.store.audio_dir,
                                         self.air.breaks.short + self.air.breaks.music + [campaign])

    async def ask_before_music(self, *, thread_id=None, channel="main"):
        actor = "host-a" if channel == "main" else "host-b"
        args = {"channel": channel, "text": "What do you hear before {song}?",
                "consent": True, "track_id": self.track["id"], "ask_guest": "guest-c",
                "question": "What do you hear?"}
        if thread_id:
            args["thread_id"] = thread_id
        result = await self._call_keeper(actor, "radio_speak", args)
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]

    async def answer_panel(self, turn):
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "I hear the bass."})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["segment"]

    async def finish_current(self, channel="main"):
        self.now = self.store.current_segment(channel)["ends_at"]
        await self.air.tick()
        return self.store.current_segment(channel)

    def _buffer_discussion(self, seconds=80, *, idle=0, start=None):
        self.air.prepare_panel = True
        policy = f"\npanel_start_seconds = {start}" if start is not None else ""
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\npanel_buffer_seconds = {seconds}\npanel_idle_seconds = {idle}{policy}", 1,
        ))
        self.config.reload_strict()
        self._add_breaks()

    async def ask_without_track(self):
        return await self.air.speak(actor="host-a", channel="main", text="What happened there?",
                                    ask_guest="guest-c", consent=True)

    def disable_auto_dj(self):
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\nauto_dj_enabled = false", 1))
