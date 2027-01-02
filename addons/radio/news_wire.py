"""Opt-in newsroom leads from dated publisher feeds. Never produces speech."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime
from enum import StrEnum
import json
import logging
import math
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfo

from editorial import brief, desk_binding
from fed_program import BulletinError, decode_bulletin, read_bulletin
from models import PlaybackMode, SignalKind, identity, plain, read_private_file, slug
from stdio_decider import end_process


LOG = logging.getLogger("radio.news")
DC_DATE = "{http://purl.org/dc/elements/1.1/}date"


@dataclass(frozen=True)
class Feed:
    publisher: str
    url: str
    label: str
    lifetime: int
    article: re.Pattern[str]
    page_title_suffix: str
    section: str
    rss_suffix: str
    date_field: str


def _catalogue():
    # The installer checks the digest against the native reader. Live
    # configuration selects IDs only, never an RSS address or a pattern.
    with Path(__file__).with_name("news-sources.toml").open("rb") as source:
        catalogue = tomllib.load(source)
    request, edition, reader = (catalogue[name] for name in (
        "request_timeout_seconds", "edition_timeout_seconds", "reader_timeout_seconds",
    ))
    if not (all(type(value) is int for value in (request, edition, reader)) and 0 < request < edition < reader):
        raise ValueError("News timeouts must increase from request to edition to reader")
    slots = catalogue["preview_concurrency"]
    if type(slots) is not int or slots < 1:
        raise ValueError("Preview concurrency must be a positive integer")
    publishers = {p["id"]: p for p in catalogue["publishers"]}
    dates = {"pubDate": "pubDate", "dc:date": DC_DATE}
    feeds = {}
    for row in catalogue["feeds"]:
        publisher = publishers[row["publisher"]]
        feeds[row["id"]] = Feed(
            publisher["id"], row["url"], row["credit"], row["lifetime_seconds"],
            re.compile(re.escape(publisher["article_prefix"]) + "(?:" + publisher["article_tail"] + ")"),
            publisher["title_suffix"], row["section"], row["rss_suffix"], dates[publisher["date_field"]],
        )
    return catalogue["refresh_seconds"], reader, slots, feeds


REFRESH_SECONDS, READER_TIMEOUT_SECONDS, PREVIEW_CONCURRENCY, FEEDS = _catalogue()
CONFIG = "news-feeds.json"


def load_sources(home: Path | None) -> dict[str, tuple[str, ...]]:
    if home is None:
        return {}
    try:
        data = json.loads(read_private_file(home / CONFIG))
    except FileNotFoundError:
        return {}
    if (not isinstance(data, dict) or set(data) != {"version", "channels"} or data["version"] != 1
            or not isinstance(data["channels"], dict)):
        raise ValueError("Invalid news feed configuration")
    sources = {}
    for channel, keys in data["channels"].items():
        if (not isinstance(keys, list) or not keys or not all(isinstance(k, str) and k in FEEDS for k in keys)
                or len(keys) != len(set(keys))):
            raise ValueError("Choose distinct feeds for each channel")
        sources[slug(channel, "channel")] = tuple(keys)
    return sources


def active_sources(home: Path | None) -> dict[str, tuple[str, ...]] | None:
    """A failed read cannot withdraw a previously verified source."""
    try:
        return load_sources(home)
    except (OSError, ValueError, TypeError):
        return None


def sources_for_channel(sources: dict[str, tuple[str, ...]] | None, channel: str) -> tuple[str, ...] | None:
    # None preserves the stored source and its deadline. An empty tuple
    # applies an explicit withdrawal, including removal of the file.
    return None if sources is None else sources.get(channel, ())


def selected_article(air, item: dict | None, now: float, *, allow_stored=False, commit=False) -> dict | None:
    """Project the remaining cross-post between syncs. Commit only inside a playout transaction."""
    if not item or not item.get("source"):
        return item
    return article_for_sources(air.store, item, now, active_sources(air.config.data_dir),
                               allow_stored=allow_stored, commit=commit)


def article_for_sources(store, item: dict, now: float, sources, *, allow_stored=False, commit=False) -> dict | None:
    """Choose the edition of a wire lead using the selection read for this operation."""
    selected = sources_for_channel(sources, item["channel"])
    # A new source check requires readable configuration. An existing
    # reservation can use its verified edition until its stored deadline.
    if selected is None and not allow_stored:
        return None
    current = store.selected_feed(item["id"], item["source"], selected, commit_at=now if commit else None)
    return {**item, "source": current} if current and now < current["expires_at"] else None


def retire_news(air, now: float):
    # Consult the local selection only for wires reaching the stored deadline.
    def selected(channel: str):
        return sources_for_channel(active_sources(air.config.data_dir), channel)

    air.store.retire_news(now, sources_for=selected)


def _edition(key: str, rows) -> list[dict]:
    publisher = FEEDS[key]
    if not isinstance(rows, list):
        raise ValueError("Edition unavailable")
    for row in rows:
        if not isinstance(row, dict) or row.keys() != {"url", "title", "published_at", "expires_at"}:
            raise ValueError("Invalid article")
        at, end = row["published_at"], row["expires_at"]
        if (type(at) not in (int, float) or type(end) not in (int, float)
                or not math.isfinite(at) or not math.isfinite(end) or end != at + publisher.lifetime
                or not isinstance(row["url"], str) or not publisher.article.fullmatch(row["url"])
                or plain(row["title"], 140) != row["title"] or any(c in row["title"] for c in "<>")):
            raise ValueError("Invalid article")
    return [dict(row, source_id=key, publisher=publisher.label) for row in rows]


async def _fetch_editions(program: str, requested: list[str]) -> dict:
    return await asyncio.to_thread(
        read_bulletin, [program, "radio-news", "--fetch", *requested], b"", timeout=READER_TIMEOUT_SECONDS,
    )


async def _editions(program: str, requested: list[str], read) -> dict[str, list[dict]]:
    try:
        results = await read(program, requested)
    except BulletinError:
        LOG.warning("News reader unavailable")
        return {}
    if results.keys() != set(requested):
        LOG.warning("News reader did not identify the requested editions")
        return {}
    # A failed source is absent, a successful empty issue is present. Keep
    # all dates because a correction outside the live window can revoke copy.
    editions = {}
    for key, rows in results.items():
        try:
            editions[key] = _edition(key, rows)
        except (ValueError, OverflowError):
            LOG.warning("No usable RSS edition from %s", key)
    return editions


class NoPublication(StrEnum):
    MISSING = "missing"
    INVALID = "invalid"
    AMBIGUOUS = "ambiguous"


@dataclass(frozen=True)
class PublisherPreview:
    summary: str
    published: datetime | NoPublication


def publication_check(item: dict, zone: ZoneInfo, preview: PublisherPreview | None) -> dict:
    """Compare instants. Show both dates on the station's calendar, without changing the edition."""
    feed = datetime.fromtimestamp(item["source"]["published_at"], zone)
    result = {"timezone": zone.key, "feed": feed.isoformat(), "article": None}
    if preview is None:
        return {**result, "status": "not_checked"}
    if isinstance(preview.published, NoPublication):
        return {**result, "status": preview.published.value}
    try:
        local = preview.published.astimezone(zone)
    except (OverflowError, ValueError):
        return {**result, "status": "invalid"}
    status = "matches" if local.timestamp() == item["source"]["published_at"] else "different"
    return {**result, "status": status, "article": local.isoformat()}


def _preview_frame(url: str, title: str) -> bytes:
    return (json.dumps([url, title], ensure_ascii=False, allow_nan=False, separators=(",", ":")) + "\n").encode()


async def _fetch_preview(program: str, key: str, url: str, title: str) -> dict:
    # Cancelling an expired or withdrawn edition must also stop its request.
    process = await asyncio.create_subprocess_exec(
        program, "radio-news", "--preview", key,
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        async with asyncio.timeout(READER_TIMEOUT_SECONDS):
            reply, _ = await process.communicate(_preview_frame(url, title))
        if process.returncode:
            raise BulletinError("Article reader unavailable")
        return decode_bulletin(reply)
    finally:
        if process.returncode is None:
            await end_process(process)


def _preview(reply: dict) -> PublisherPreview:
    if reply.keys() != {"summary", "published"}:
        raise BulletinError("Invalid article reply")
    summary = plain(reply["summary"], 1200)
    match reply["published"]:
        case ["published", str() as stamp]:
            published = datetime.fromisoformat(stamp)
            if published.tzinfo is None:
                raise BulletinError("Missing publication offset")
        case [str() as status]:
            published = NoPublication(status)
        case _:
            raise BulletinError("Invalid publication reply")
    return PublisherPreview(summary, published)


def _publisher(source: dict) -> Feed | None:
    feed = FEEDS.get(source["source_id"])
    return feed if feed and feed.article.fullmatch(source["url"]) else None


async def read_preview(item: dict, *, program: str) -> PublisherPreview:
    source = item["source"]
    if not _publisher(source):
        raise ValueError("No supported publisher for this article")
    return _preview(await _fetch_preview(program, source["source_id"], source["url"], item["title"]))


class PublisherPreviews:
    """The single MCP reader never waits for a news site. Share checks by edition."""

    def __init__(self, program: str):
        self.program = program
        self.jobs: dict[str, tuple[float, asyncio.Task]] = {}
        self.closed = False

    async def _fetch(self, item):
        try:
            return await read_preview(item, program=self.program)
        except Exception as exc:
            LOG.warning("Publisher summary unavailable (%s)", type(exc).__name__)
            return None

    def retire(self, now):
        for key, (until, task) in list(self.jobs.items()):
            if now >= until:
                if not task.done():
                    task.cancel()
                del self.jobs[key]

    @staticmethod
    def _key(item: dict) -> str:
        # Keep each channel's credit and deadline separate from the shared page.
        source = item["source"]
        return identity(source["url"], source["published_at"], " ".join(item["title"].split()),
                        item.get("replaces", ""))

    def cached(self, item: dict, now: float) -> PublisherPreview | None:
        """Opening a review never schedules a request or extends a preview."""
        job = self.jobs.get(self._key(item))
        if self.closed or not job or now >= min(job[0], item["source"]["expires_at"]) or not _publisher(item["source"]):
            return None
        task = job[1]
        return task.result() if task.done() and not task.cancelled() else None

    def lookup(self, item: dict, now: float) -> tuple[bool, PublisherPreview | None]:
        """Return (finished, preview). Failures are cached only until the next refresh."""
        self.retire(now)
        source = item["source"]
        if self.closed or now >= source["expires_at"] or not _publisher(source):
            return True, None
        key = self._key(item)
        if key not in self.jobs:
            # A busy desk returns checking without accumulating more jobs.
            if sum(not job.done() for _, job in self.jobs.values()) >= PREVIEW_CONCURRENCY:
                return False, None
            until = min(source["expires_at"], now + REFRESH_SECONDS)
            self.jobs[key] = until, asyncio.create_task(self._fetch(item))
        task = self.jobs[key][1]
        if task.cancelled():
            return True, None
        return (True, task.result()) if task.done() else (False, None)

    async def close(self):
        self.closed = True
        jobs = [task for _, task in self.jobs.values()]
        self.jobs.clear()
        for task in jobs:
            task.cancel()
        await asyncio.gather(*jobs, return_exceptions=True)


def sync_feeds(air, home) -> dict[str, tuple[str, ...]]:
    """Apply withdrawals even while paused, on restart or during network failure."""
    selected = active_sources(home)
    if selected is None:
        if not air.news_config_error:
            LOG.warning("Invalid news feed configuration. Suspending news intake.")
        air.news_config_error = True
        return {}
    air.news_config_error = False
    configured = {ch.id: selected[ch.id] for ch in air.config.station.channels if ch.enabled and ch.id in selected}
    if configured != air.news_feeds:
        air.store.withdraw_feeds(configured, float(air.clock()))
        for channel in list(air.news_updates):
            if configured.get(channel) != (air.news_feeds or {}).get(channel):
                del air.news_updates[channel]
        air.news_feeds = configured
    return configured


def notify_desk(air, channel: str, edition: str, now: float, item_ids: list[str] | None):
    """One alert per new edition, routed to whoever currently has the mic."""
    st = air.config.station
    ch = next((c for c in st.channels if c.enabled and c.id == channel), None)
    if not ch or not air.store.unreported_leads(channel, now, 1):
        return
    host, _, start, end = air.effective_host(ch, now, st.tz())
    if not host:
        return
    air.store.enqueue_signal(
        binding=air._host_binding(host),
        kind=SignalKind.NEWSROOM_BRIEF,
        payload={"channel": ch.id, "host": host, "slot_start": start, "slot_end": end,
                 "source": "wire", "items": item_ids, "tools": ["radio_status", "radio_newsroom"]},
        dedup_key=f"wire:{ch.id}:{edition}",
        now=now,
    )


async def refresh_news(air, home, *, read=_fetch_editions):
    """The mic only receives new editions. An assigned desk also sees outages."""
    air.news_refresh_generation += 1
    generation = air.news_refresh_generation
    sources = sync_feeds(air, home)
    requested = sorted({key for keys in sources.values() for key in keys})
    if not requested or air.store.mode() != PlaybackMode.LIVE:
        return
    by_source = await _editions(air.news_program, requested, read)
    if generation != air.news_refresh_generation:
        return
    if sync_feeds(air, home) != sources or air.store.mode() != PlaybackMode.LIVE:
        return
    now = float(air.clock())
    st = air.config.station
    for ch in st.channels:
        keys = sources.get(ch.id)
        if not ch.enabled or not keys:
            continue
        host, _, start, end = air.effective_host(ch, now, st.tz())
        # The desk must withdraw corrected copy even between shows.
        on_air = bool(host) and start <= now < end
        copies = {}
        for key in keys:
            for article in by_source.get(key, []):
                copies.setdefault(article["url"], []).append(article)
        new_ids = []
        conflicts = 0
        complete = all(key in by_source for key in keys)
        with air.store.transaction():
            for versions in copies.values():
                saved, conflict = air.store.accept_news_copies(
                    ch.id, versions, now, withdraw=air.scripts.dismiss_newsroom,
                    complete=complete, on_air=on_air,
                )
                conflicts += int(conflict)
                if saved is not None:
                    new_ids.append(saved)
            if not on_air:
                continue
            # Existing Patchbay mic cable. No separate periodic Keeper wake.
            if new_ids:
                notify_desk(air, ch.id, new_ids[0], now, new_ids)
            # Represent a handoff through an unassigned period, too.
            desk_key = f"news_desk:{ch.id}"
            binding = desk_binding(air, st.news_editor) or ""
            changed = air.store.get_meta(desk_key, "") != binding
            if changed:
                air.store.set_meta(desk_key, binding)
            if binding:
                items = air.store.pending_lead_ids(ch.id, now) if changed else sorted(new_ids)
                if items:
                    brief(air, ch.id, st.news_editor, "news_review", identity(items), now, items=items)
                if any(source not in by_source for source in keys):
                    day = datetime.fromtimestamp(now, st.tz()).date().isoformat()
                    brief(air, ch.id, st.news_editor, "news_unavailable", day, now)
        air.news_updates[ch.id] = {
            "checked_at": now,
            "available": [key for key in keys if key in by_source],
            "unavailable": [key for key in keys if key not in by_source],
            "new_items": len(new_ids),
            "conflicts": conflicts,
        }


async def news_loop(air, home, *, read=_fetch_editions):
    last_selection, due = None, 0.0
    while True:
        wait = REFRESH_SECONDS
        try:
            sources = sync_feeds(air, home)
            # A new live slot or configuration should not wait a full refresh interval.
            now = float(air.clock())
            st = air.config.station
            selection = (sources, air.store.mode(), st.news_editor, tuple(
                (ch.id, host, start if ch.shows else None)
                for ch in st.channels if ch.id in sources
                for host, _, start, _ in [air.effective_host(ch, now, st.tz())]
            ))
            if selection != last_selection or now >= due:
                due = now + REFRESH_SECONDS
                await refresh_news(air, home, read=read)
                last_selection = selection
            wait = max(1, min(15, due - now))
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            LOG.warning("News desk refresh failed (%s)", type(exc).__name__)
        await asyncio.sleep(wait)
