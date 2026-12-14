"""One optional, consented panel interjection over its own presenter's line."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
import logging
import math
from typing import TYPE_CHECKING

from inputs import fields, require_int, require_str
from models import AskState, PlaybackMode, SegmentStatus, spoken
from voice import SpeechTiming, render_invited, voice_stamp

if TYPE_CHECKING:
    from air import AirEngine, LocalPlayback

LOG = logging.getLogger("radio.panel_mix")


@dataclass(frozen=True)
class Backchannel:
    text: str
    at_ms: int

    @classmethod
    def parse(cls, value: dict, reply: str) -> Backchannel:
        item = fields(value, ("text", "at_ms"))
        # Both parts belong to the same spoken turn and share its existing allowance.
        words = spoken(require_str(item["text"], "backchannel.text"), 480 - len(reply))
        return cls(words, require_int(item["at_ms"], "backchannel.at_ms", minimum=0))


@dataclass(frozen=True)
class Clip:
    question: str
    reply: str
    cue: Backchannel
    filename: str
    seconds: float
    credit: str


class PanelMix:
    """The question owns the clock. Never hold its answer or add a second queue item."""

    def __init__(self, air: AirEngine, monitor: LocalPlayback):
        self.air = air
        self.store = air.store
        self.monitor = monitor
        self.clips: dict[str, Clip] = {}
        self.jobs: set[asyncio.Task] = set()
        self.monitored: str | None = None
        self.closed = False

    def available(self, ask: dict) -> bool:
        return bool(self.air.dialogue_voice and self.air.dialogue_voice.ffmpeg
                    and self.air.speaker_voice(ask["guest"], dialogue=True)
                    and self.air._preparation_wired(ask["guest"])
                    and ask["ask_segment_id"] and not self.closed)

    def _valid(self, question: dict, reply_id: str, now: float) -> bool:
        if self.closed or self.store.mode() != PlaybackMode.LIVE or not question:
            return False
        if question["status"] not in (SegmentStatus.QUEUED, SegmentStatus.PLAYING):
            return False
        ask = self.store.question_for_segment(question["id"])
        if (not ask or not self.available(ask) or ask["state"] != AskState.ANSWERED
                or ask["reply_segment_id"] != reply_id):
            return False
        reply = self.store.get_segment(reply_id)
        if not reply or reply["status"] != SegmentStatus.QUEUED or not self.air._voice_ready(reply):
            return False
        try:
            ch = self.air.config.station.channel(question["channel"])
        except ValueError:
            return False
        key = self.air._programme_key(ch, now)
        return (ch.enabled and self.air._matches_programme(question, ch, key, now)
                and self.air._matches_programme(reply, ch, key, now)
                and self.air._voice_ready(question))

    @staticmethod
    def _fits(question: dict, cue: Backchannel, now: float, seconds: float = 0) -> bool:
        if cue.at_ms >= question["duration"] * 1000:
            return False
        offset = cue.at_ms / 1000
        if question["started_at"] is None:
            return offset + seconds < question["duration"]
        start = question["started_at"] + offset
        return now <= start and start + seconds < question["ends_at"]

    def offer(self, ask: dict, reply: dict, cue: Backchannel, now: float) -> bool:
        question = self.store.get_segment(ask["ask_segment_id"])
        if not self._valid(question, reply["id"], now) or not self._fits(question, cue, now):
            return False
        job = asyncio.create_task(self._render(question["id"], reply, cue))
        self.jobs.add(job)
        job.add_done_callback(self.jobs.discard)
        return True

    async def _render(self, question_id: str, reply: dict, cue: Backchannel):
        filename = None
        try:
            def eligible():
                question = self.store.get_segment(question_id)
                now = float(self.air.clock())
                return self._valid(question, reply["id"], now) and self._fits(question, cue, now)

            if not eligible():
                return
            filename, duration = await render_invited(
                self.air.dialogue_voice, reply["speaker"], cue.text, eligible=eligible, key=f"backchannel:{reply['id']}",
                language=self.air.config.station.language, timing=SpeechTiming.BACKCHANNEL,
            )
            now = float(self.air.clock())
            question = self.store.get_segment(question_id)
            if (not filename or not math.isfinite(duration) or duration <= 0
                    or not self._valid(question, reply["id"], now)
                    or not self._fits(question, cue, now, duration)):
                return
            self.clips[question_id] = Clip(question_id, reply["id"], cue, filename, duration, reply["speaker_name"])
            filename = None
            self.air.notify_change(reply["channel"], "panel_backchannel")
        except Exception as exc:
            LOG.warning("Optional panel interjection unavailable (%s)", type(exc).__name__)
        finally:
            if filename:
                self._discard(filename)

    def _discard(self, filename: str):
        try:
            (self.store.audio_dir / filename).unlink(missing_ok=True)
        except OSError:
            LOG.warning("Could not retire a panel interjection")

    def scheduled(self, question: dict, now: float) -> Clip | None:
        clip = self.clips.get(question["id"])
        if not clip or question["status"] != SegmentStatus.PLAYING or not self._valid(question, clip.reply, now):
            return None
        end = question["started_at"] + clip.cue.at_ms / 1000 + clip.seconds
        if not question["started_at"] <= now < question["ends_at"] or end > question["ends_at"]:
            return None
        return clip if voice_stamp(self.store.audio_dir, clip.filename) is not None else None

    def active(self, question: dict, now: float) -> Clip | None:
        clip = self.scheduled(question, now)
        if clip:
            start = question["started_at"] + clip.cue.at_ms / 1000
            if start <= now < start + clip.seconds:
                return clip
        return None

    async def retire(self, question_id: str):
        clip = self.clips.pop(question_id, None)
        if self.monitored == question_id:
            self.monitored = None
            await self.monitor.stop_async()
        if clip:
            self._discard(clip.filename)

    async def tick(self, now: float):
        for qid, clip in list(self.clips.items()):
            now = max(now, float(self.air.clock()))
            question = self.store.get_segment(qid)
            if question and question["status"] == SegmentStatus.QUEUED and self._valid(question, clip.reply, now):
                continue
            if not question or not self.scheduled(question, now):
                await self.retire(qid)
                continue
            if not self.monitor.enabled or question["channel"] != self.air.local_channel:
                continue
            start = question["started_at"] + clip.cue.at_ms / 1000
            if now < start:
                if self.air._next_boundary is None or start < self.air._next_boundary:
                    self.air._next_boundary = start
            elif (self.monitored != qid and now < start + clip.seconds
                  and self.air.local.playing_channel == question["channel"]
                  and now + clip.seconds <= question["ends_at"]):
                self.monitored = qid

                def may_start(opens=start, latest=question["ends_at"] - clip.seconds, closes=start + clip.seconds):
                    at = float(self.air.clock())
                    return not self.closed and opens <= at < closes and at <= latest

                await self.monitor.play_segment_async(
                    {"channel": question["channel"], "audio_file": clip.filename}, self.store.audio_dir,
                    may_start=may_start,
                )

    async def stop(self):
        self.closed = True
        for qid in list(self.clips):
            await self.retire(qid)

    async def drain(self):
        # Let bounded provider writes finish so a late file is also removed.
        if self.jobs:
            await asyncio.gather(*self.jobs, return_exceptions=True)
