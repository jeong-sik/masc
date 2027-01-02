"""The station's private connection to its song researcher."""

from __future__ import annotations

import asyncio
import json
import logging
from pathlib import Path

from models import HOST_PIPE_TIMEOUT_SECONDS, STATION_HANDSHAKE_TIMEOUT
from patchbay_signal import decode_reply, has_protocol
from stdio_decider import ExchangeFailure, StdioLineProcess


LOG = logging.getLogger("radio.song_cards")
_CREDITS = {"track_id", "artist", "title"}
_MATERIAL = {"made_by", "song_article", "performer"}


class NotesUnavailable(Exception):
    """The station can continue a search or review without outside material."""


def _valid(value, *, recent=False):
    if not isinstance(value, dict) or not all(isinstance(value.get(key), str) for key in _CREDITS):
        return False
    if value.get("state") not in ("ready", "none", "no_number", "not_looked_up", "looking_up", "unreadable"):
        return False
    fields = set(value) - _CREDITS - {"state"}
    if recent:
        if type(value.get("started_at")) not in (float, int):
            return False
        fields.remove("started_at")
    if not fields:
        return not recent
    return (value.get("untrusted_content") is True and bool(fields & _MATERIAL)
            and fields <= _MATERIAL | {"untrusted_content"})


class SongCards(StdioLineProcess[str]):
    def __init__(self, program: str, state: Path, directory: Path, language: str):
        super().__init__(
            program, name="radio-research", logger=LOG, greeting_timeout=STATION_HANDSHAKE_TIMEOUT,
            same_names=lambda line: has_protocol(line, "radio_research", 1),
            not_runnable="unavailable", other_names="incompatible",
            arguments=("radio-research", "--state", str(state), "--data", str(directory), "--language", language),
            stream_limit=2 * 1024 * 1024, retry_incomplete_greeting=True,
        )

    async def _exchange(self, question: list):
        line = json.dumps(question, allow_nan=False, separators=(",", ":"))
        reply = await self.request_until(line, asyncio.get_running_loop().time() + HOST_PIPE_TIMEOUT_SECONDS)
        if isinstance(reply, ExchangeFailure):
            raise NotesUnavailable
        try:
            frame = decode_reply(reply)
        except (ValueError, RecursionError):
            raise NotesUnavailable from None
        if not isinstance(frame, dict) or frame.keys() != {"ok"}:
            raise NotesUnavailable
        return frame["ok"]

    async def look_for(self, tracks: list[str]):
        try:
            if await self._exchange(["search", tracks]) is not None:
                raise NotesUnavailable
        except NotesUnavailable:
            LOG.warning("Song research could not take the search results")

    async def card(self, track_id: str, *, whole=False) -> dict | None:
        card = await self._exchange(["card", track_id, whole])
        if card is not None and (not _valid(card) or card["track_id"] != track_id):
            raise NotesUnavailable
        return card

    async def recent(self, channel: str) -> list[dict]:
        rows = await self._exchange(["recent", channel])
        if not isinstance(rows, list) or not all(_valid(row, recent=True) for row in rows):
            raise NotesUnavailable
        return rows


class References:
    """Only a permitted read can request references. Its final read takes
    answers only for the same track identity, credit or channel."""

    def __init__(self, cards: SongCards, get_track):
        self.cards = cards
        self.get_track = get_track
        self.tracks: dict[tuple, dict] = {}
        self.channels: dict[str, list[dict] | None] = {}

    def card(self, track: dict, *, whole=False) -> dict:
        key = (track["id"], track["artist"], track["title"], track.get("isrc"), whole)
        return self.tracks.setdefault(key, {"state": "unreadable"})

    def recent(self, channel: str) -> list[dict] | None:
        rows = self.channels.setdefault(channel, None)
        if rows is None:
            return None
        return [item for item in rows
                if (track := self.get_track(item["track_id"])) is not None
                and (item["artist"], item["title"]) == (track["artist"], track["title"])]

    @property
    def pending(self):
        return bool(self.tracks or self.channels)

    async def read(self):
        # One budget for the entire permitted view, including time spent
        # waiting for the pipe. A partial view retains completed answers.
        for key in self.tracks:
            self.tracks[key] = {"state": "unavailable"}
        try:
            async with asyncio.timeout(HOST_PIPE_TIMEOUT_SECONDS):
                await self._collect()
        except TimeoutError:
            LOG.warning("The song notes deadline expired")

    async def _collect(self):
        for key in self.tracks:
            track_id, artist, title, _, whole = key
            try:
                card = await self.cards.card(track_id, whole=whole)
            except NotesUnavailable:
                LOG.warning("Cannot read the song notes")
                continue
            if card is not None and (card["artist"], card["title"]) == (artist, title):
                self.tracks[key] = {name: value for name, value in card.items() if name not in _CREDITS}
            else:
                self.tracks[key] = {"state": "unreadable"}
        for channel in self.channels:
            try:
                self.channels[channel] = await self.cards.recent(channel)
            except NotesUnavailable:
                LOG.warning("Cannot read the last songs")
