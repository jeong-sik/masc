"""Opt-in music for a long run of station announcements.

The desk prepares one fresh station announcement. Only the broadcast clock
can take it, and only paired with an already approved and aired recording.
"""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field, replace
from datetime import datetime
import json
import logging
import math
from pathlib import Path
import re
import secrets
from string import Formatter

import reserve_desk
from audio_files import AudioStamp
from models import (AIR_TICK_SECONDS, LIVE_QUEUE, PanelQueue, PlaybackMode, SegmentKind, ShiftStatus, SlotFormat,
                    TrackSource, handle, identity, plain, read_private_file, slug, speech_label, spoken)
from programme_music import MusicKind
from song_rotation import expand, used_in_rotation
from station_breaks import Rotation, StationClip, StationRoom, StationService
from voice import voice_stamp

LOG = logging.getLogger("radio.reserve")


@dataclass(frozen=True)
class Credit:
    match: str
    artist: str
    title: str
    note: str


@dataclass(frozen=True)
class Policy:
    channels: frozenset[str]
    after_seconds: int
    min_seconds: int
    introductions: tuple[str, ...]
    credits: dict[str, Credit]
    before_panel: bool
    curator: str | None


def _unique(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate music reserve setting")
    return result


def policy(home: Path) -> Policy | None:
    try:
        doc = json.loads(read_private_file(home / "music-reserve.json"), object_pairs_hook=_unique)
    except FileNotFoundError:
        return None
    if (not isinstance(doc, dict)
            or set(doc) - {"credits", "before_panel", "curator"} != {
                "version", "channels", "after_seconds", "min_seconds", "introductions",
            }
            or type(doc.get("before_panel", False)) is not bool
            or not isinstance(doc.get("credits", {}), dict)
            or type(doc["version"]) is not int or doc["version"] != 1
            or any(type(doc[k]) is not int or doc[k] <= 0 for k in ("after_seconds", "min_seconds"))
            or not isinstance(doc["channels"], list) or not isinstance(doc["introductions"], list)
            or not doc["introductions"]):
        raise ValueError("Invalid music-reserve.json")
    templates = []
    for value in doc["introductions"]:
        fields = set()
        for _, key, spec, conversion in Formatter().parse(spoken(value)):
            if key is not None:
                if spec or conversion or key not in {"artist", "title", "month", "day"}:
                    raise ValueError("Unknown reserve introduction field")
                fields.add(key)
        if not fields.issuperset({"artist", "title"}):
            raise ValueError("A station introduction must identify the artist and title")
        templates.append(value)
    credits = {}
    for track_id, entry in doc.get("credits", {}).items():
        if not isinstance(entry, dict) or set(entry) - {"note"} != {"match", "artist", "title"}:
            raise ValueError("Invalid reserve credit")
        credits[plain(track_id, 128)] = Credit(
            plain(entry["match"], 400), spoken(entry["artist"], 120), spoken(entry["title"], 180),
            spoken(entry["note"], 180) if "note" in entry else "",
        )
    return Policy(frozenset(slug(c, "channel") for c in doc["channels"]),
                  doc["after_seconds"], doc["min_seconds"], tuple(templates), credits, doc.get("before_panel", False),
                  handle(doc["curator"]) if "curator" in doc else None)


@dataclass(frozen=True, slots=True)
class Broken:
    """music-reserve.json is there, but nobody can tell what it asks for."""

    why: str


@dataclass(frozen=True)
class Recording:
    track_id: str
    source: str
    artist: str
    title: str
    seconds: int
    heard: float
    listen_for: str | None
    script: str
    revision: int
    channel: str | None
    # Who plays the same recording, says Apple Music or Spotify. A link made since does not change the take.
    catalogue_artists: tuple[str, ...] = field(default=(), compare=False)
    youtube_explicit_credit: bool = field(default=False, compare=False)


_UPLOAD_LABEL = (
    r"(?:official(?:\s+(?:hd|music|lyrics?))?\s+video|"
    r"(?:official\s+)?(?:audio|music\s+video|lyrics?(?:\s+video)?|m/?v|visuali[sz]er))"
)
# Only what an upload says of itself after the song's name: in brackets, behind a
# separator, as "official video", or "lyrics" behind a closed bracket. The same
# words elsewhere, as in "Audio" or "Live Audio", can be the name itself.
_UPLOAD_ENDING = re.compile(
    rf"(?:(?:^|\s+)(?:\(\s*{_UPLOAD_LABEL}\s*\)|\[\s*{_UPLOAD_LABEL}\s*\]|official\s+(?:(?:hd|music|lyrics?)\s+)?video)"
    rf"|\s+[-–—|]\s*{_UPLOAD_LABEL}|(?<=[)\]])\s+lyrics)+\s*$", re.I)


def _name(value: str) -> str:
    return " ".join(value.split()).casefold()


def _introduction_credit(song: Recording, plan: Policy | None) -> Credit | None:
    """The names that the station may say of a song. None if nothing says who plays it."""
    match = f"{song.artist} - {song.title}"
    credit = plan.credits.get(song.track_id) if plan else None
    if credit and credit.match == match:
        return credit
    artist, title = song.artist, song.title
    if song.source == TrackSource.YOUTUBE:
        # Some uploaders append a promotion after a disclosure marker. In the
        # artist prefix of that format, the Japanese quotation is the song name.
        artist = re.sub(r"\s*「[^」]+」\s*▼[^▼]+▼.+$", "", artist)
        title = _UPLOAD_ENDING.sub("", title)
    try:
        artist = spoken(speech_label(artist), 120)
        title = spoken(speech_label(title, maximum=180), 180)
    except ValueError:
        return None
    # Without an explicit upload credit, a matching channel may be the fallback artist.
    if (song.source == TrackSource.YOUTUBE and not song.youtube_explicit_credit
            and song.channel and _name(song.channel) in (_name(song.artist), _name(artist))):
        if _name(song.channel) not in map(_name, song.catalogue_artists):
            return None
    return Credit(match, artist, title, note="")


@dataclass(frozen=True)
class Window:
    programme: str
    day: int
    deadline: float
    question: str | None
    # What the team chose for this show, in order. A changed list is another window.
    wanted: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class PanelProbe:
    """A private window already checked on the clock's surviving queue."""
    question: dict
    remaining: float
    view: PanelQueue


@dataclass(frozen=True)
class Inventory:
    """Distinct recordings before the clock checks the exact cut and intro."""

    available: dict[str, Recording]
    held: int
    too_short: int
    unavailable: int
    missing_introduction_credit: int

    def counts(self, minimum: int) -> dict:
        return {
            "min_seconds": minimum,
            "reviewed_and_aired": (self.held + self.too_short + self.unavailable
                                  + self.missing_introduction_credit + len(self.available)),
            "held": self.held,
            "too_short": self.too_short,
            "unavailable_source": self.unavailable,
            "missing_introduction_credit": self.missing_introduction_credit,
            "available": len(self.available),
        }

    def fitting(self, start: float, deadline: float) -> dict[str, Recording]:
        return {k: song for k, song in self.available.items()
                if start + song.seconds + AIR_TICK_SECONDS < deadline}


@dataclass(frozen=True)
class Pick:
    window: Window
    station_revision: str
    recording: Recording
    clip: StationClip
    stamp: AudioStamp
    # Set when no fresh song fits: the last start of a song returning inside its rotation window.
    last_heard: float | None = None
    # Do not keep requesting the same failed replacement at a fixed cut.
    tried: tuple[float, float] | None = field(default=None, compare=False)

    @property
    def duration(self) -> float:
        return self.clip.duration + self.recording.seconds

    def fits(self, start: float, *, until: float = math.inf) -> bool:
        finish = start + self.clip.duration + self.recording.seconds + AIR_TICK_SECONDS
        return finish <= self.window.deadline and finish <= until


def _approved(store, channel, before, script=None):
    # Never reuse a speaker's audio, script, listener message or private note.
    # A search hit, a review receipt or a partially played song alone is insufficient.
    rows = store.db.execute("""
        SELECT t.id, t.source, t.artist, t.title, t.seconds, s.started_at,
               s.text, c.script_id, c.revision, t.channel,
               (SELECT json_group_array(o.artist)
                FROM recording_links mine
                JOIN recording_links other ON other.recording_key=mine.recording_key
                JOIN tracks o ON o.id=other.track_id
                WHERE mine.track_id=t.id AND o.id<>t.id AND o.source IN ('apple_music','spotify')),
               t.youtube_credit_names = json_array(t.artist, t.title)
        FROM radio_scripts c
        JOIN radio_script_versions v USING (script_id, revision)
        JOIN track_intros i ON i.track_segment_id=c.track_segment_id AND i.intro_segment_id=c.voice_segment_id
        JOIN segments s ON s.id=c.track_segment_id AND s.channel=c.channel AND s.speaker=c.author
        JOIN segments a ON a.id=c.voice_segment_id AND a.channel=c.channel AND a.speaker=c.author
        JOIN tracks t ON t.id=s.track_id
        WHERE c.channel=? AND (? IS NULL OR c.script_id=?) AND c.state='queued'
          AND v.decision='approve' AND v.reviewer<>c.author AND v.reviewed_at<=a.started_at
          AND a.kind='voice' AND a.status='finished' AND a.ends_at<=s.started_at
          AND s.kind='track' AND s.status='finished' AND s.ends_at<=?
          AND s.ends_at>=s.started_at+t.seconds AND t.seconds>0
          AND t.source IN ('youtube','apple_music','spotify')
          AND json_extract(v.copy_json,'$.recording.id')=t.id
          AND json_extract(v.copy_json,'$.recording.source')=t.source
          AND json_extract(v.copy_json,'$.recording.artist')=t.artist
          AND json_extract(v.copy_json,'$.recording.title')=t.title
          AND json_extract(v.copy_json,'$.recording.seconds')=t.seconds
          AND json_extract(v.copy_json,'$.listen_for') IS s.text
        ORDER BY s.started_at DESC""", (channel, script, script, before))
    for row in rows:
        *take, artists, explicit_credit = row
        yield Recording(*take, tuple(json.loads(artists)), bool(explicit_credit))


class MusicReserve:
    def __init__(self, home: Path | None = None):
        self.home = home
        self.plan: Policy | None = None
        self.broken: Broken | None = None
        self.prepared: dict[str, Pick] = {}
        # Voiced introductions whose opening closed before they could air.
        self.aside: dict[str, Pick] = {}
        # An introduction can make the first song on the show's list too long.
        # Keep its measurement for this opening so the next pass tries the next song.
        self._overruns: dict[str, dict[str, Pick]] = {}
        self.retry = {}

    def _read_policy(self) -> Policy | Broken | None:
        try:
            return policy(self.home) if self.home else None
        except OSError as exc:
            # Keepers read this. The full text names the station folder.
            return Broken(exc.strerror or type(exc).__name__)
        except (TypeError, ValueError, RecursionError) as exc:
            return Broken(str(exc))

    def current_policy(self) -> Policy | None:
        """A file that nobody can read does not take back the settings in force."""
        read = self._read_policy()
        return self.plan if isinstance(read, Broken) else read

    def _configure(self):
        read = self._read_policy()
        if isinstance(read, Broken):
            if read != self.broken:
                LOG.warning("Cannot use music-reserve.json (%s). %s", read.why,
                            "The last valid settings stay." if self.plan else "There is no music reserve.")
            self.broken = read
            return
        self.broken = None
        if read != self.plan:
            self.plan = read
            self.prepared.clear()
            self.aside.clear()
            self._overruns.clear()
            self.retry.clear()

    def _opening(self, air, ch, now, *, booking=False, probe: PanelProbe | None = None) -> Window | None:
        plan = self.plan
        view = probe.view if probe else LIVE_QUEUE
        st = air.config.station
        # A scheduled clip gets its channel and minute from the station reel.
        # The music policy owns only reserve introductions and songs.
        if not booking and not (st.auto_dj_enabled and plan and ch.id in plan.channels):
            return None
        if (not ch.enabled or air.config.last_error
                or not air.breaks or air.breaks.suspended or air.store.mode() != PlaybackMode.LIVE):
            return None
        tz = st.tz()
        show, _, end = ch.current_show(now, tz)
        host, shift, _, _ = air.effective_host(ch, now, tz)
        if (not host or (ch.shows and (not show or show.format == SlotFormat.READING
                                      or not shift or shift["status"] != ShiftStatus.ON_AIR))):
            return None
        key = air._programme_key(ch, now)
        if not key:
            return None
        # With timed notices, nothing else covers a presenter who is still
        # preparing. The song plays out and the prepared line follows it.
        if not st.timed_minutes:
            turn = air._host_turns.get(ch.id)
            if ((not booking and air.store.announcement_seconds(ch.id, key, now) < plan.after_seconds)
                    or (turn and turn.lock.locked())
                    or (st.one_song_ahead and air.scripts.next_song_reserved(ch.id, excluding=view.skipped,
                                                                             for_fill=True))):
                return None
        if ((air.stage_active_fn and air.stage_active_fn(ch.id, now))
                or air.listener_has_priority(ch, now, for_fill=True, view=view)
                or air.pickup_holds_floor(ch.id, key, now)):
            return None
        day, midnight = st.broadcast_day(now)
        deadline = min(end, midnight) if ch.shows else midnight
        if not booking:
            # Only reserve songs wait behind the next booking or a whole
            # presenter pick. A campaign uses the same room as playout.
            approved = air.scripts.fill_deadline(ch.id, now, whole_picks=not st.rests_notices)
            deadline = min(deadline, approved)
            if timed := air.breaks.next_timed_at(ch.id, now, tz, st.timed_window_seconds):
                deadline = min(deadline, timed)
        head = probe.question if probe else air.store.next_queued(ch.id)
        if head:
            if (not head["thread_id"]
                    or (not booking and not st.timed_minutes and air.store.panel_reserve_used(ch.id, head["id"]))):
                return None
            ask = air.store.question_for_segment(head["id"])
            if not ask or head["started_at"] is not None:
                return None
            if booking:
                if not st.timed_minutes and not air._discussion_opening(st, ask):
                    return None
            elif not plan.before_panel or (not st.timed_minutes and ask["turn_index"] != 1):
                return None
            # Only the private opening batch can wait. Live questions, a
            # separate conversation and the presenter's close keep the floor.
            if probe:
                lead = probe.remaining
            else:
                window = air._panel_window(ch, st, head, host, key, now, end)
                lead = window.seconds if booking else window.wait
            if lead <= 0:
                return None
            queued = {line["id"] for line in air.store.queued_ownership(ch.id, excluding=view.skipped)}
            pending = set(air.store.pending_question_ids(ch.id))
            if probe:
                pending.difference_update(probe.view.withdrawn)
            if not queued.issuperset(pending):
                return None
            deadline = min(deadline, now + lead)
        elif booking or air.store.count_open_panel_asks(ch.id):
            return None
        return Window(key, day, deadline, head["id"] if head else None, air.show_songs.on_now(ch, now))

    @staticmethod
    def _station_tracks(air):
        # Releasing a station master through an external catalogue does not
        # turn it into a reserve song. Credits alone do not prove identity.
        masters = {c.original_sha256 for c in air.breaks.music if c.original_sha256} if air.breaks else set()
        masters.update(cue.sha256 for cue in air.music.library.values())
        masters.update(air.music.gap_masters())
        return expand(air.store, air.config.station, set(), masters, match_credits=False).catalog

    @staticmethod
    def _reserved(air, channel, now):
        return air.scripts.pending_tracks(channel, now) | air.store.pending_request_tracks(channel)

    @staticmethod
    def _held(air, channel, now):
        held = used_in_rotation(air.store, air.config.station, air.breaks, channel, now,
                                reserved=MusicReserve._reserved(air, channel, now), include_today=True).catalog
        return held | MusicReserve._station_tracks(air)

    @staticmethod
    def _booked(air, channel, now):
        """Songs someone is about to play, and the station's own recordings."""
        booked = MusicReserve._reserved(air, channel, now) | air.store.scheduled_tracks(channel)
        return expand(air.store, air.config.station, booked, set()).catalog | MusicReserve._station_tracks(air)

    @staticmethod
    def _playable(air, ids):
        # A request can still name this video. The unattended desk must
        # never announce an upload the station found cannot be embedded.
        access = air.config.recording_access
        available = set(ids) - access.unavailable_youtube_embeds
        if not available or not air.config.station.prefer_auto_sources:
            return available
        tracks = air.store.tracks_by_id(list(available))
        sources = air.store.auto_sources(list(tracks.values()), access,
                                         file_ready=lambda *_: False)
        return {k for k, options in sources.items() if TrackSource.YOUTUBE in options}

    def inventory(self, air, channel, now, day, minimum: int, *, plan: Policy | None = None) -> Inventory:
        """Use the same reviewed takes, rotation and receiver checks as playout."""
        blocked = self._held(air, channel, now)
        reviewed = {}
        for song in _approved(air.store, channel, day):
            reviewed.setdefault(song.track_id, song)
        free = {k: song for k, song in reviewed.items() if k not in blocked}
        long_enough = {k: song for k, song in free.items() if song.seconds >= minimum}
        if plan is None:
            plan = self.current_policy()
        credited = {k for k, song in long_enough.items()
                    if _introduction_credit(song, plan) is not None}
        playable = self._playable(air, credited)
        return Inventory({k: song for k, song in long_enough.items() if k in playable},
                         len(reviewed) - len(free), len(free) - len(long_enough),
                         len(credited) - len(playable), len(long_enough) - len(credited))

    def needs_no_presenter(self, air, channel: str, now: float) -> set[str]:
        """The songs that may play with the station's own introduction, whenever rotation allows it."""
        plan = self.current_policy()
        if not plan or channel not in plan.channels:
            return set()
        return self._playable(air, {song.track_id for song in _approved(air.store, channel, now)
                                    if song.seconds >= plan.min_seconds
                                    and _introduction_credit(song, plan) is not None})

    def status(self, air, ch, now, *, actor=None, include_desk=False, panel_return=False):
        # A status read must never withdraw an introduction or reset preparation retries.
        if air.config.last_error:
            return None
        read = self._read_policy()
        plan, error = (self.plan, {"config_error": read.why}) if isinstance(read, Broken) else (read, {})
        if not plan or ch.id not in plan.channels:
            return error or None
        st = air.config.station
        day, _ = st.broadcast_day(now)
        inventory = self.inventory(air, ch.id, now, day, plan.min_seconds, plan=plan)
        counts = {**inventory.counts(plan.min_seconds), **error}
        if include_desk and plan.curator and not counts["available"]:
            if view := reserve_desk.view(air, ch, now, plan, actor, panel_return=panel_return):
                counts["curation"] = view
        return counts

    @staticmethod
    def _cut(air, ch, now: float) -> float:
        """An ordinary song must finish. Only a signal or gap song can yield a beat to the reserve."""
        current = air.current_air(ch, now, observe=True)
        if current and (cue := air.music.library.get(current["audio_file"])) and cue.kind is MusicKind.OPENING:
            return current["ends_at"]
        return air.music.next_handoff(current, now)

    def _choose(self, air, channel, now, start, opening: Window, prefer_end: float,
                ready: Pick | None, *, closing: bool = False) -> tuple[Recording, float | None] | None:
        day, deadline = opening.day, opening.deadline
        plan = self.plan
        # Read ownership, requests and rotation at the real clock, not in the future.
        # Only the available playing time starts at the next handoff.
        measured = {
            track_id: pick for track_id, pick in self._overruns.get(channel, {}).items()
            if pick.window == opening and pick.station_revision == air.config.station.revision
            and not pick.fits(start, until=prefer_end)
            and voice_stamp(air.store.audio_dir, pick.clip.filename) == pick.stamp
        }
        self._overruns[channel] = measured
        missed = {key for key, pick in measured.items() if not pick.fits(start)}
        songs = self.inventory(air, channel, now, day, plan.min_seconds, plan=plan).fitting(start, deadline)
        songs = {key: song for key, song in songs.items() if key not in missed}
        for track_id in opening.wanted:
            if track_id in songs:
                return songs[track_id], None
        if closing and ready:
            # Estimate with the introduction we can already play. Only a second
            # measurement can replace it, and only if the whole pair fits.
            longer = (song for key, song in songs.items() if key not in measured
                      and song.seconds > ready.recording.seconds
                      and start + ready.clip.duration + song.seconds + AIR_TICK_SECONDS <= deadline)
            candidate = max(longer, key=lambda song: song.seconds, default=None)
            return (candidate, None) if candidate else None
        # A draft cannot silence the station or change the order on the editor's list.
        # Try a shorter fresh song before accepting a cut at the programme boundary.
        if prefer_end < deadline:
            earlier = [key for key, song in songs.items() if key not in measured
                       and start + song.seconds + AIR_TICK_SECONDS < prefer_end
                       and (not ready or key != ready.recording.track_id)]
            if earlier:
                if ready:
                    # A measured pair already overran. Try the widest margin next.
                    return min((songs[k] for k in earlier), key=lambda s: s.seconds), None
                return songs[secrets.choice(earlier)], None
            if songs and not ready:
                return min(songs.values(), key=lambda s: s.seconds), None
        if ready:
            return None
        choices = list(songs)
        if choices:
            return songs[secrets.choice(choices)], None
        # With timed notices the alternative is silence, so the song that has
        # rested longest returns early. The inventory still reports an empty supply.
        if air.config.station.timed_minutes:
            # Earlier approved scripts for an overlong recording are not new candidates.
            return self._longest_rested(air, channel, now, start, opening, missed)
        return None

    @staticmethod
    def _same_song(air, track_id: str) -> set[str]:
        """This recording and its other uploads."""
        return expand(air.store, air.config.station, {track_id}, set()).catalog

    def _longest_rested(self, air, channel, now, start, opening: Window,
                        missed: set[str]) -> tuple[Recording, float] | None:
        excluded = self._booked(air, channel, now) | missed
        songs = {}
        for song in _approved(air.store, channel, opening.day):
            if (song.track_id not in excluded and song.seconds >= self.plan.min_seconds
                    and start + song.seconds + AIR_TICK_SECONDS < opening.deadline
                    and _introduction_credit(song, self.plan) is not None):
                songs.setdefault(song.track_id, song)
        songs = {k: songs[k] for k in self._playable(air, songs)}
        aired = air.store.last_track_starts(channel)
        # The song that just played never follows itself.
        best, since = None, max(aired.values(), default=-math.inf)
        for tid in sorted(songs, key=aired.__getitem__):
            if aired[tid] >= since:
                break
            heard = max(aired[k] for k in self._same_song(air, tid) if k in aired)
            if heard < since:
                best, since = songs[tid], heard
        return (best, since) if best else None

    def _rotation_allows(self, air, channel, pick: Pick, now) -> bool:
        tid = pick.recording.track_id
        if pick.last_heard is None:
            return tid not in self._held(air, channel, now)
        heard = air.store.last_track_starts(channel, self._same_song(air, tid)).values()
        return tid not in self._booked(air, channel, now) and max(heard, default=None) == pick.last_heard

    def _carry(self, air, ch, now, start, opening: Window) -> Pick | None:
        pick = self.prepared.get(ch.id)
        if pick and pick.window == opening and self.hint(air, ch.id, start):
            return pick
        pick = self.prepared.pop(ch.id, None) or self.aside.get(ch.id)
        self.aside.pop(ch.id, None)
        if pick and pick.recording and pick.recording.track_id:
            air._notify_track_queued(pick.recording.track_id)
        # A presenter who speaks often closes each opening within seconds.
        # Voice one introduction and keep it for the next opening it fits.
        if pick and (again := self._reopen(air, ch, pick, opening, now)):
            self.prepared[ch.id] = again
            air.report_ready(ch.id, "reserve")
            return again
        return None

    def _last_song(self, air, ch, ready: Pick, now: float, start: float) -> bool:
        """Would the prepared pair rule out even the shortest second song?"""
        opening = ready.window
        st = air.config.station
        # Leave the ordinary draw alone if a second introduction still has
        # any room. Its length is unknown until the station records it.
        following = start + ready.duration + AIR_TICK_SECONDS
        if (not ch.shows or not st.timed_minutes or opening.question or opening.wanted
                or start <= now or following + self.plan.min_seconds + AIR_TICK_SECONDS < opening.deadline):
            return False
        host, _, _, end = air.effective_host(ch, now, st.tz())
        turn = air._host_turns.get(ch.id)
        current = air.current_air(ch, now, observe=True)
        return bool(host and end == opening.deadline and current and current["ends_at"] == start
                    and not (turn and turn.lock.locked())
                    and not air.store.panel_pickup_pending(ch.id, opening.programme)
                    and not air.scripts.pending_host_script(ch.id, host, now)
                    and not air.scripts.next_song_reserved(ch.id))

    async def refresh(self, air, home):
        self.home = home
        self._configure()
        plan = self.plan
        if not plan:
            return
        st = air.config.station
        for ch in st.channels:
            now = air.clock()
            # The retry delay only limits preparation. Withdraw a superseded
            # intro immediately, even while synthesis is still throttled.
            if (prior := self.prepared.get(ch.id)) and prior.station_revision != st.revision:
                self.prepared.pop(ch.id)
            if ch.id not in plan.channels:
                continue
            if plan.curator:
                try:
                    reserve_desk.request(air, ch, now, plan)
                except Exception as exc:
                    # A failed private delivery must not hold up ordinary playout.
                    LOG.warning("Cannot request music for %s (%s)", ch.id, type(exc).__name__)
            if now < self.retry.get(ch.id, 0):
                continue
            opening = self._opening(air, ch, now)
            if opening is None:
                if (pick := self.prepared.pop(ch.id, None)) and st.timed_minutes:
                    self.aside[ch.id] = pick
                continue
            start = self._cut(air, ch, now)
            ready = self._carry(air, ch, now, start, opening)
            prefer_end = self._prefer_end(air, ch, opening, now)
            if not ready:
                ready = await self._record(air, ch, opening, prefer_end, None)
                if not ready:
                    continue
                # Make this pair playable immediately, even if a second take would leave more room.
                self.prepared[ch.id] = ready
                air.report_ready(ch.id, "reserve")
                now = air.clock()
                start = self._cut(air, ch, now)
                prefer_end = self._prefer_end(air, ch, opening, now)
            if (ready.recording.track_id in opening.wanted or start + plan.min_seconds + AIR_TICK_SECONDS >= prefer_end
                    or ready.tried == (start, prefer_end)):
                continue
            closing = ready.fits(start, until=prefer_end)
            if closing and (not math.isinf(prefer_end) or ready.last_heard is not None
                            or not self._last_song(air, ch, ready, now, start)):
                continue
            # Keep a playable pair throughout. Never run an unbounded synthesis loop.
            ready = replace(ready, tried=(start, prefer_end))
            self.prepared[ch.id] = ready
            alternative = await self._record(air, ch, opening, prefer_end, ready, closing_at=start if closing else None)
            if not alternative:
                continue
            if closing:
                # One longer take per cut, even if the measured introduction
                # leaves more space than expected. Never delay an available start.
                # A campaign can finish resting inside the current window.
                # Check the projected start before giving up the shorter pair.
                if (alternative.duration > ready.duration
                        and self._can_start(air, ch, opening.programme, alternative, air.clock(), start)):
                    self.prepared[ch.id] = replace(alternative, tried=ready.tried)
                    air.report_ready(ch.id, "reserve")
                continue
            if alternative.fits(self._cut(air, ch, air.clock()), until=prefer_end):
                self.prepared[ch.id] = alternative
                air.report_ready(ch.id, "reserve")
            else:
                # This measured pair misses the draft budget. Leave it eligible as ordinary
                # backup and try a different recording on the next pass.
                self._overruns.setdefault(ch.id, {})[alternative.recording.track_id] = alternative
                self.prepared[ch.id] = replace(ready, tried=None)

    @staticmethod
    def _prefer_end(air, ch, opening: Window, now: float) -> float:
        if air.config.station.timed_minutes and ch.shows and not opening.question:
            return air.scripts.preferred_pick_start(ch.id, now)
        return math.inf

    async def _record(self, air, ch, opening: Window, prefer_end: float, ready: Pick | None, *,
                      closing_at: float | None = None) -> Pick | None:
        plan = self.plan
        st = air.config.station
        day, deadline = opening.day, opening.deadline
        now = air.clock()
        start = self._cut(air, ch, now)
        self.retry[ch.id] = now + min(plan.after_seconds, 60)
        choice = self._choose(air, ch.id, now, start, opening, prefer_end, ready, closing=closing_at is not None)
        if not choice:
            return None
        song, last_heard = choice
        when = datetime.fromtimestamp(song.heard, st.tz())
        credit = _introduction_credit(song, plan)
        if credit is None:
            return None
        # Most openings close before the song can start. The same words under the same name are
        # recorded once. A stand-in voice may have made that file, so the next day records again.
        wording = int(identity("reserve-introduction", song.script, day)[:8], 16) % len(plan.introductions)
        text = plan.introductions[wording].format(
            artist=credit.artist,
            title=credit.title,
            month=when.month, day=when.day,
        )
        text = spoken(text + (" " + credit.note if credit.note else ""))

        def eligible():
            self._configure()
            at = air.clock()
            return (plan == self.plan and st.revision == air.config.station.revision
                    and opening == self._opening(air, ch, at)
                    and (closing_at is None or (ready is not None and self._cut(air, ch, at) == closing_at
                                                and self._last_song(air, ch, ready, at, closing_at)))
                    and (not ready or (self.prepared.get(ch.id) is ready
                                       and prefer_end == self._prefer_end(air, ch, opening, at)))
                    and self._cut(air, ch, at) + song.seconds + AIR_TICK_SECONDS < deadline)

        name, duration = await air.render_speech(
            air.station_voice(), "station", text, station=st,
            key=f"reserve:{ch.id}:{song.script}:{day}", eligible=eligible,
        )
        if (not name or not math.isfinite(duration) or duration <= 0 or not eligible()
                or not (stamp := voice_stamp(air.store.audio_dir, name))):
            return None
        clip = StationClip(st.name, text, name, duration, None, Rotation("reserve", end=deadline))
        prepared = Pick(opening, st.revision, song, clip, stamp, last_heard)
        cut = self._cut(air, ch, air.clock())
        if not self._fits_or_remember(ch.id, prepared, cut):
            # A measured overrun rules out this recording, not the next one.
            # Keep the normal backoff for failed synthesis and an empty pool.
            if ready and closing_at is None:
                self.prepared[ch.id] = replace(ready, tried=None)
            self.retry.pop(ch.id, None)
            return None
        return prepared

    def _fits_or_remember(self, channel: str, pick: Pick, start: float) -> bool:
        if pick.fits(start):
            return True
        self._overruns.setdefault(channel, {})[pick.recording.track_id] = pick
        return False

    def _reopen(self, air, ch, pick: Pick, opening: Window, now: float) -> Pick | None:
        # A new day frees songs again, so an early return is no longer needed.
        if pick.window.day != opening.day:
            return None
        if opening.wanted and opening.wanted != pick.window.wanted:
            return None
        clip = replace(pick.clip, rotation=Rotation("reserve", end=opening.deadline))
        pick = replace(pick, window=opening, clip=clip)
        start = self._cut(air, ch, now)
        if not self._fits_or_remember(ch.id, pick, start):
            return None
        return pick if self._can_start(air, ch, opening.programme, pick, now, start) else None

    def hint(self, air, channel, now):
        pick = self.prepared.get(channel)
        if (pick and pick.station_revision == air.config.station.revision
                and pick.fits(now)
                and voice_stamp(air.store.audio_dir, pick.clip.filename) == pick.stamp):
            return pick.clip
        return None

    def panel_booking(self, air, ch, now, room: StationRoom, *, probe: PanelProbe | None = None):
        """A due spot has first claim on the same private opening window."""
        window = self._opening(air, ch, now, booking=True, probe=probe)
        if not window or not window.question:
            return None
        service = StationService(air.store, ch.id, air.config.station, now)
        spots = service.playable(air.breaks, room.material, observe=bool(probe))
        if probe:
            first = next(spots, None)
            return first.clip if first is not None else None
        return air.breaks.choose_spot(ch.id, spots)

    def panel_song(self, air, ch, key, now, *, probe: PanelProbe | None = None):
        """A hint is tentative until take() checks it. A probe must check it without taking it."""
        if probe is None:
            self._configure()
        clip = self.hint(air, ch.id, now)
        if clip is None or probe is None:
            return clip
        pick = self.prepared[ch.id]
        if self.plan == self.current_policy() and self._can_start(air, ch, key, pick, now, now, probe=probe):
            return clip
        return None

    def has_due_spot(self, air, ch, now, remaining, *, observe=False, service: StationService | None = None):
        service = service or StationService(air.store, ch.id, air.config.station, now)
        return next(service.playable(air.breaks, remaining, observe=observe), None) is not None

    @staticmethod
    def _fits(air, ch, now, duration, deadline):
        # A campaign can become eligible again *inside* its minute, e.g. as
        # the rest between two plays ends. Check the entire uninterrupted pair.
        st = air.config.station
        tz = st.tz()
        end = ch.current_show(now, tz)[2] if ch.shows else st.broadcast_day(now)[1]
        if not air.breaks or deadline is None or now + duration > min(end, deadline):
            return False
        service = StationService(air.store, ch.id, st, now)
        return not air.breaks.missed_opening(
            StationClip("", "", "", duration, None), channel=ch.id, now=now, tz=tz,
            window=st.timed_window_seconds, rest=st.timed_rest_seconds, remaining=end - now,
            last_slot=service.served, recent_timed=service.recent,
        )

    def expired(self, air, ch, seg, now, *, observe=False):
        # The intro and the music can be separated by a late tick or a reboot.
        # Persist the original cutoff with the intro. Never start a partial song.
        row = air.store.db.execute("""
            SELECT p.valid_until FROM track_intros i JOIN station_plays p ON p.segment_id=i.intro_segment_id
             WHERE i.track_segment_id=? AND p.category='reserve'""", (seg["id"],)).fetchone()
        if row is None:
            return False
        if row[0] is None:
            return True
        if air.breaks and air.store.is_panel_reserve(ch.id, seg["id"]):
            # The private conversation still holds the mic after the song.
            # A spot added during the intro cannot rely on that later cut.
            st = air.config.station
            timed = air.breaks.next_timed_at(ch.id, now, st.tz(), st.timed_window_seconds)
            if (timed is not None and now + seg["duration"] + AIR_TICK_SECONDS > timed
                    or self.has_due_spot(air, ch, now, row[0] - now, observe=observe)):
                return True
        return (not self._fits(air, ch, now, seg["duration"], row[0])
                or seg["track_id"] in self._station_tracks(air)
                or not self._playable(air, [seg["track_id"]]))

    def _can_start(self, air, ch, key, pick: Pick, now: float, start: float, *,
                   probe: PanelProbe | None = None) -> bool:
        # Check the live queue now. Budget the whole pair from the actual beat.
        song, clip = pick.recording, pick.clip
        window = pick.window
        return (window.programme == key and pick.station_revision == air.config.station.revision
                and pick.fits(start)
                and voice_stamp(air.store.audio_dir, clip.filename) == pick.stamp
                and self._opening(air, ch, now, probe=probe) == window
                and self._fits(air, ch, start, pick.duration, window.deadline)
                and song.track_id in self._playable(air, [song.track_id])
                and self._rotation_allows(air, ch.id, pick, now)
                and next(_approved(air.store, ch.id, window.day, song.script), None) == song)

    def ready_at_cut(self, air, ch, key, now: float, cut: float) -> bool:
        self._configure()
        pick = self.prepared.get(ch.id)
        return pick is not None and self._can_start(air, ch, key, pick, now, cut)

    def take(self, air, ch, key, now, clip, segment_id):
        self._configure()
        pick = self.prepared.pop(ch.id, None)
        if not pick or pick.clip != clip or not self._can_start(air, ch, key, pick, now, now):
            return None
        song, opening = pick.recording, pick.window
        store = air.store
        with store.transaction():
            head = store.next_queued(ch.id)
            if store.current_segment(ch.id) or (head["id"] if head else None) != opening.question:
                return None
            common = dict(channel=ch.id, speaker="station", speaker_name=air.config.station.name,
                          programme_key=key, now=now)
            intro = store.enqueue_segment(**common, kind=SegmentKind.VOICE, seg_id=segment_id,
                                          audio_file=clip.filename, duration=clip.duration,
                                          text=clip.notice, title=clip.title)
            track = store.enqueue_segment(**common, kind=SegmentKind.TRACK, track_id=song.track_id,
                                          title=f"{song.artist} - {song.title}", text=song.listen_for,
                                          duration=float(song.seconds))
            store.attach_intro(track["id"], intro["id"])
            started = store.start_segment(intro["id"], now)
            if not started:
                raise RuntimeError("Could not start the reserve introduction")
            store.record_station_play(started, "reserve", None, opening.deadline)
            if opening.question:
                store.reserve_before_panel(ch.id, opening.question, track["id"])
        air._notify_track_queued(song.track_id)
        return started


async def reserve_loop(air, home):
    if not home:
        return
    while True:
        try:
            await air.reserve.refresh(air, home)
        except Exception as exc:
            LOG.warning("Reserve music unavailable (%s)", type(exc).__name__)
        await asyncio.sleep(5)
