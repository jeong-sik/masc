"""The songs a team wants for one show, in the order they gave.

When nobody speaks, the station plays the first of them that is free (see reserve_music).
The list books nothing, and a presenter may introduce any other song.
"""
from __future__ import annotations

from typing import TYPE_CHECKING, NamedTuple

from inputs import Refusal, fields, require_str
from models import ChannelConfig, TrackSource, plain
from programme_briefs import Occurrence, named_slot, occurrence, song_order
from radio_mcp import closed

if TYPE_CHECKING:
    from air import AirEngine

ACTION = "choose_songs"
MOST_SONGS = 20
TRACK_ID_MAX = 128
REASON_MAX = 160
SONGS = {
    "type": "array", "maxItems": MOST_SONGS,
    "items": closed({"track_id": {"type": "string", "minLength": 1, "maxLength": TRACK_ID_MAX},
                     "reason": {"type": "string", "minLength": 1, "maxLength": REASON_MAX}}, ("track_id", "reason")),
}
SOURCES = (TrackSource.YOUTUBE, TrackSource.APPLE_MUSIC, TrackSource.SPOTIFY)


class Wanted(NamedTuple):
    track_id: str
    reason: str


def _wanted(songs: object) -> list[Wanted]:
    if not isinstance(songs, list) or len(songs) > MOST_SONGS:
        raise Refusal("invalid_input", f"Send songs as a list of at most {MOST_SONGS}")
    for song in songs:
        fields(song, ("track_id", "reason"))
    wanted = [Wanted(plain(song["track_id"], TRACK_ID_MAX), plain(song["reason"], REASON_MAX)) for song in songs]
    if len({song.track_id for song in wanted}) != len(wanted):
        raise Refusal("invalid_input", "Name each song once")
    return wanted


class ShowSongs:
    def __init__(self, air: AirEngine):
        self.air = air

    def of(self, slot: Occurrence) -> list[dict]:
        """Another presenter or timetable leaves the list behind, as it does the working copy."""
        rows = self.air.store.db.execute(
            """SELECT c.track_id, t.artist, t.title, c.reason, c.chosen_by
               FROM show_songs c JOIN tracks t ON t.id=c.track_id
               WHERE c.channel=? AND c.slot_start=? AND c.programme=? ORDER BY c.position""",
            (slot.channel, slot.start, slot.key))
        return [dict(row) for row in rows]

    def for_the_editor(self, slot: Occurrence, now: float) -> list[dict]:
        """With whether the station may play each song when nobody introduces it."""
        songs = self.of(slot)
        ready = self.air.reserve.needs_no_presenter(self.air, slot.channel, now) if songs else set()
        return [{**song, "plays_without_a_presenter": song["track_id"] in ready} for song in songs]

    def on_now(self, ch: ChannelConfig, now: float) -> tuple[str, ...]:
        """The songs for the show on the air."""
        station = self.air.config.station
        _, start, _ = ch.current_show(now, station.tz())
        slot = occurrence(self.air, station, ch, start)
        return tuple(song["track_id"] for song in self.of(slot)) if slot else ()

    def choose(self, actor: str | None, args: dict, mark_effect) -> dict:
        fields(args, ("action", "channel", "slot_start", "brief_revision", "songs"))
        channel, start = named_slot(args)
        revision = require_str(args["brief_revision"], "brief_revision", max_len=64)
        wanted = _wanted(args["songs"])
        store = self.air.store
        with store.transaction():
            slot, now, _ = self.air.briefs.open_to_edit(actor, channel, start, revision)
            known = store.tracks_by_id([song.track_id for song in wanted])
            unknown = [song.track_id for song in wanted
                       if song.track_id not in known or known[song.track_id]["source"] not in SOURCES]
            if unknown:
                raise Refusal("unavailable_recording", f"radio_search did not return {', '.join(unknown)}")
            order = [(song.track_id, song.reason, actor or "operator") for song in wanted]
            # A repeat save must not move the comparison past an already aired recording.
            if song_order(self.of(slot)) != order:
                mark_effect()
                store.db.execute("DELETE FROM show_songs WHERE channel=? AND slot_start=?", (channel, start))
                store.db.executemany(
                    """INSERT INTO show_songs(channel, slot_start, position, slot_end, programme,
                                              track_id, reason, chosen_by, chosen_at)
                       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    [(channel, start, position, slot.end, slot.key, *choice, now)
                     for position, choice in enumerate(order)])
            return {"channel": channel, "slot_start": start, "programme": slot.title,
                    "song_list": self.for_the_editor(slot, now)}
