"""What the people who speak about a song can read: who made it and what is written about it.

A host, a guest and a reviewer read the same card. The station looks songs up itself:
the ones on the air or in a queue, and the first ones of a search. Its tools answer one
at a time, so a card shows what is kept and never waits for a service.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from contextlib import suppress
from enum import StrEnum
import json
import logging
import re
import sqlite3

from song_notes import KEEP_SECONDS, SONG, SONG_TABLES, NotesShelf, Song, look_up
from song_sources import CATALOGUE, Fetch, FetchPicture, Unanswered, fetch_json, fetch_picture, paced

LOG = logging.getLogger("radio.song_cards")

LANGUAGE = re.compile(r"[a-z]{2,3}")
RETRY_SECONDS = 60
LOOK_SECONDS = 10
# How many songs of one search are looked up, and how many asked songs wait at most.
SEARCHED_SONGS = 3
MAX_ASKED = 24
# The songs that a conversation on the air can still be about.
RECENT_SONGS = 2
RECENT_SONG_SECONDS = 3600


class CardState(StrEnum):
    READY = "ready"
    LOOKING_UP = "looking_up"
    # Nothing outside the station knows this recording's number.
    NONE = "none"
    # The station knows no recording number for the song, so it cannot ask.
    NO_NUMBER = "no_number"
    # Nobody has searched for the song.
    NOT_LOOKED_UP = "not_looked_up"
    # An answer or the kept notes could not be read. Asking again changes nothing.
    UNREADABLE = "unreadable"


class SongCards:
    """The songs worth looking up, and what is kept about each. Only the station's own
    thread calls it. Reading a card never waits for a service."""

    def __init__(self, db: sqlite3.Connection, shelf: NotesShelf):
        self.db = db
        self.shelf = shelf
        # Songs that someone searched for, the newest last.
        self._asked: list[Song] = []
        self._woken = asyncio.Event()
        # When each song ahead may be looked up again. Leaving the list forgets it.
        self.settled: dict[Song, float] = {}

    def ahead(self, now: float) -> list[Song]:
        """The newest searches first, because their host is about to write. Then the songs
        on the air and in a queue, and the lists of the shows that are not over."""
        rows = self.db.execute(
            f"""SELECT {SONG} FROM {SONG_TABLES}
                WHERE s.status IN ('queued', 'playing') AND s.kind='track'
                ORDER BY s.status='playing' DESC, s.created_at""").fetchall()
        listed = self.db.execute(
            f"""SELECT {SONG} FROM show_songs c JOIN tracks t ON t.id=c.track_id
                LEFT JOIN recording_links l ON l.track_id=t.id
                WHERE c.slot_end > ? ORDER BY c.slot_start, c.position""", (now,)).fetchall()
        return list(dict.fromkeys([*reversed(self._asked), *map(Song.of, [*rows, *listed])]))

    def _songs(self, tracks: list[str]) -> dict[str, Song]:
        found = {row["id"]: Song.of(row) for row in self.db.execute(
            f"""SELECT t.id, {SONG} FROM tracks t LEFT JOIN recording_links l ON l.track_id=t.id
                WHERE t.id IN (SELECT value FROM json_each(?))""", (json.dumps(tracks),))}
        return {track: found[track] for track in tracks if track in found}

    def look_for(self, tracks: list[str]) -> None:
        """Looks up the first songs of a search."""
        songs = list(dict.fromkeys(self._songs(tracks).values()))[:SEARCHED_SONGS]
        self._asked = [*(one for one in self._asked if one not in songs), *reversed(songs)][-MAX_ASKED:]
        self._woken.set()

    async def rest(self) -> None:
        with suppress(TimeoutError):
            await asyncio.wait_for(self._woken.wait(), LOOK_SECONDS)
        self._woken.clear()

    def card(self, track: str, now: float, *, whole: bool = False) -> dict | None:
        """What the people who speak about a song can read. None for an unknown track. The
        performer's own article comes along when it is the `whole` card, or the only story."""
        song = self._songs([track]).get(track)
        if song is None:
            return None
        if not song.isrc:
            return {"state": CardState.NO_NUMBER}
        try:
            made, story, artist, missing = self._kept(song.isrc, now)
        except (sqlite3.DatabaseError, json.JSONDecodeError) as error:
            # Speaking and reviewing go on without the notes.
            LOG.warning("Cannot read the song notes: %s", error)
            return {"state": CardState.UNREADABLE}
        card: dict = {}
        credits = {f"{CATALOGUE}/isrc/{song.isrc}": made["people"]}
        if story:
            credits[f"{CATALOGUE}/work/{made['work']}"] = story["people"]
        if people := _merged(*credits.values()):
            card["made_by"] = {"people": people, "sources": [page for page, found in credits.items() if found]}
        if story and story["article"]:
            card["song_article"] = story["article"]
        if artist:
            card["performer"] = {"name": artist["name"], "albums": artist["albums"],
                                 "source": f"{CATALOGUE}/artist/{made['artist']}"}
            if artist["article"] and (whole or "song_article" not in card):
                card["performer"]["article"] = artist["article"]
        if not missing:
            state = CardState.READY if card else CardState.NONE
        elif song not in self.ahead(now):
            state = CardState.NOT_LOOKED_UP
        else:
            settled = self.settled.get(song) == float("inf")
            state = CardState.UNREADABLE if settled else CardState.LOOKING_UP
        return {"state": state, **card, "untrusted_content": True} if card else {"state": state}

    def _kept(self, isrc: str, now: float) -> tuple[dict, dict | None, dict | None, bool]:
        """The recording, its song, its performer, and whether an answer is still missing."""
        since, key = now - KEEP_SECONDS, f"recording:{isrc}"
        made = self.shelf.answers([key], since).get(key)
        if made is None:
            return {"artist": None, "work": None, "people": []}, None, None, True
        keys = [f"{kind}:{made[of]}" if made[of] else None for kind, of in (("work", "work"), ("performer", "artist"))]
        kept = self.shelf.answers([one for one in keys if one], since)
        story, artist = (kept.get(one) if one else None for one in keys)
        return made, story, artist, any(one and one not in kept for one in keys)

    def recent(self, channel: str, now: float) -> list[dict]:
        """The last songs heard on a channel that have something to read, the newest first."""
        rows = self.db.execute(
            """SELECT s.track_id, s.started_at, t.artist, t.title FROM segments s JOIN tracks t ON t.id=s.track_id
                WHERE s.channel=? AND s.kind='track' AND s.status IN ('playing', 'finished')
                  AND s.started_at BETWEEN ? AND ? ORDER BY s.started_at DESC LIMIT ?""",
            (channel, now - RECENT_SONG_SECONDS, now, RECENT_SONGS)).fetchall()
        cards = [(row, self.card(row["track_id"], now)) for row in rows]
        return [{**dict(row), **card} for row, card in cards if card and len(card) > 1]


def _merged(*groups: list[dict]) -> list[dict]:
    """One entry for each person, with everything they did."""
    parts: dict[str, dict[str, None]] = {}
    for one in (person for group in groups for person in group):
        parts.setdefault(one["name"], {}).update(dict.fromkeys(one["parts"]))
    return [{"name": name, "parts": list(done)} for name, done in parts.items()]


async def notes_loop(cards: SongCards, *, languages: Callable[[], tuple[str, ...]], clock: Callable[[], float],
                     fetch: Fetch = fetch_json, pictures: FetchPicture = fetch_picture) -> None:
    """Looks up one song at a time, always the first one ahead that is due."""
    ask = paced(fetch)
    await asyncio.to_thread(cards.shelf.forget, clock() - KEEP_SECONDS)
    while True:
        now = clock()
        songs = cards.ahead(now)
        cards.settled = {song: until for song, until in cards.settled.items() if song in songs}
        song = next((one for one in songs if cards.settled.get(one, 0.0) <= now), None)
        if song is None:
            await cards.rest()
            continue
        until = float("inf")
        try:
            await asyncio.to_thread(look_up, cards.shelf, song, languages(), now, fetch=ask, pictures=pictures)
        except Unanswered as exc:
            until = now + RETRY_SECONDS
            LOG.info("Song notes: %s did not answer. Asking again in %d s.", exc, RETRY_SECONDS)
        except sqlite3.OperationalError as exc:
            until = now + RETRY_SECONDS
            LOG.warning("Song notes could not be kept (%s). Trying again in %d s.", exc, RETRY_SECONDS)
        except (KeyError, IndexError, TypeError, ValueError) as exc:
            LOG.warning("Song notes: an answer had an unknown shape (%s).", type(exc).__name__)
        cards.settled[song] = until


def reading_languages(station_language: str) -> tuple[str, ...]:
    """The station's language first, then English."""
    own = station_language.split("-", 1)[0].lower()
    return tuple(dict.fromkeys((own, "en") if LANGUAGE.fullmatch(own) else ("en",)))
