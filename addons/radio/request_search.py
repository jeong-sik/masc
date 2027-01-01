"""Record which choices reached the presenter for a written listener request."""
from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

from inputs import Refusal
from models import RequestStatus, TrackSource

if TYPE_CHECKING:
    from air import AirEngine


@dataclass(frozen=True, slots=True)
class WrittenRequest:
    request_id: str
    channel: str
    presenter: str
    programme: str
    controller: int
    query: str
    created_at: float
    updated_at: float

    @classmethod
    def snapshot(cls, row: dict, presenter: str, programme: str, controller: int):
        return cls(row["id"], row["channel"], presenter, programme, controller,
                   row["query_text"], row["created_at"], row["updated_at"])

    @classmethod
    def read(cls, air: AirEngine, presenter: str | None, channel: str, request_id: str, now: float):
        station = air.config.station
        ch = station.channel(channel)
        if presenter is None:
            raise Refusal("not_authorized", "Only a presenter can look up a listener's request")
        air._check_host_authority(station, ch, presenter, now)
        programme = air._programme_key(ch, now)
        if programme is None:
            raise Refusal("programme_changed", "No current programme on this channel")
        row = air.store.check_listener_request(request_id, channel, None)
        if row["track_id"] is not None:
            raise Refusal("listener_selected", "Use the listener's selected track from radio_requests")
        return cls.snapshot(row, presenter, programme, air.store.controller_generation)


@dataclass(frozen=True, slots=True)
class Recording:
    track_id: str
    source: TrackSource
    address: str
    artist: str
    title: str
    seconds: int
    local_path: str | None

    @classmethod
    def of(cls, row: dict):
        return cls(row["id"], TrackSource(row["source"]), row["url"], row["artist"], row["title"],
                   row["seconds"], row.get("local_path"))


@dataclass(frozen=True, slots=True)
class SearchPage:
    request: WrittenRequest
    choices: frozenset[Recording]
    reply: dict


class RequestSearches:
    """Only the last delivered page for each presenter and pending request."""

    def __init__(self):
        self._pages: dict[WrittenRequest, frozenset[Recording]] = {}

    def prepare(self, air: AirEngine, request: WrittenRequest, reply: dict, tracks: list[dict]) -> SearchPage:
        current = WrittenRequest.read(air, request.presenter, request.channel,
                                      request.request_id, float(air.clock()))
        if current != request:
            raise Refusal("request_changed", "Read the listener request again")
        # A related recording, comparison, hidden candidate or unregistered
        # result is not a choice. The catalogue can change during a lookup.
        originals = {row["id"]: Recording.of(row) for row in tracks}
        choices = frozenset(originals[row["id"]] for row in reply["tracks"])
        catalog = air.store.tracks_by_id([choice.track_id for choice in choices])
        if any(choice.track_id not in catalog or Recording.of(catalog[choice.track_id]) != choice
               for choice in choices):
            raise Refusal("recording_changed", "A recording changed during the search. Search again.")
        pending = {row[0] for row in air.store.db.execute(
            "SELECT id FROM listener_requests WHERE channel=? AND status=?", (request.channel, RequestStatus.PENDING))}
        self._pages = {key: value for key, value in self._pages.items()
                       if key.controller == current.controller
                       and (key.channel != request.channel or key.request_id in pending)}
        return SearchPage(request, choices, {**reply, "request_id": request.request_id,
                                             "untrusted_listener_data": True})

    def delivered(self, page: SearchPage) -> None:
        request = page.request
        self._pages = {key: value for key, value in self._pages.items()
                       if (key.presenter, key.request_id) != (request.presenter, request.request_id)}
        if page.choices:
            self._pages[request] = page.choices

    def require(self, row: dict, presenter: str, programme: str | None, controller: int, track: dict):
        # The caller supplies the currently claimable request and checked
        # catalogue row from the same admission as the voice and song.
        if programme is None:
            raise Refusal("programme_changed", "No current programme on this channel")
        request = WrittenRequest.snapshot(row, presenter, programme, controller)
        if Recording.of(track) not in self._pages.get(request, ()):
            raise Refusal("request_search_required",
                          "Call radio_search with this channel and request_id. Choose a tracks[].id from "
                          "that reply or submit the introduction with delivery=scripted for review.")
