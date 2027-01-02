"""Opt-in newsroom leads from dated publisher feeds. Never produces speech."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime
from enum import StrEnum
from html.parser import HTMLParser
import json
import logging
import math
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfo

from editorial import brief, desk_binding
from fed_program import BulletinError, read_bulletin
from models import PlaybackMode, SignalKind, identity, plain, read_private_file, slug


LOG = logging.getLogger("radio.news")
MAX_FEED_BYTES = 2 * 1024 * 1024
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
    return catalogue["refresh_seconds"], reader, feeds


REFRESH_SECONDS, READER_TIMEOUT_SECONDS, FEEDS = _catalogue()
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


async def _publisher_bytes(url: str) -> bytes:
    import aiohttp

    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=10), trust_env=False) as client:
        async with client.get(url, allow_redirects=False) as resp:
            if resp.status != 200:
                raise ValueError("News publisher unavailable")
            raw = bytearray()
            async for part in resp.content.iter_chunked(16384):
                if len(raw) + len(part) > MAX_FEED_BYTES:
                    raise ValueError("News response too large")
                raw.extend(part)
            return bytes(raw)


class NoPublication(StrEnum):
    MISSING = "missing"
    INVALID = "invalid"
    AMBIGUOUS = "ambiguous"


@dataclass(frozen=True)
class PublisherPreview:
    summary: str
    published: datetime | NoPublication


# Only a dated, offset-bearing article property identifies a publication
# instant. The URL, last edit and feed poll all describe different things.
_PUBLICATION = re.compile(
    r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,6})?"
    r"(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])"
)


def _publication(stamps: set[str]) -> datetime | NoPublication:
    found = set()
    for value in stamps:
        if not _PUBLICATION.fullmatch(value) or value.endswith("-00:00"):
            return NoPublication.INVALID
        try:
            found.add(datetime.fromisoformat(value))
        except ValueError:
            return NoPublication.INVALID
    if len(found) > 1:
        return NoPublication.AMBIGUOUS
    return next(iter(found), NoPublication.MISSING)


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


class _ArticleHead(HTMLParser):
    """Use only the publisher's explicit preview. Drop scripts, page copy and links."""

    def __init__(self):
        super().__init__()
        self.phase = "before"
        self.nested: list[str] = []
        self.meta = {}
        self.publications: set[str] = set()

    def handle_data(self, data):
        if not self.nested and data.strip():
            self.phase = "done"

    def handle_endtag(self, tag):
        if tag in ("head", "body", "html"):
            self.phase = "done"
        elif self.nested and tag == self.nested[-1]:
            self.nested.pop()

    def handle_startendtag(self, tag, attrs):
        # A slash does not close non-void HTML elements such as <template/>.
        self.handle_starttag(tag, attrs)

    def handle_starttag(self, tag, attrs):
        if self.phase == "done":
            return
        if self.phase == "before":
            if tag == "head":
                self.phase = "head"
            elif tag != "html":
                self.phase = "done"
            return
        # HTML permits an implicit end of the head. Never resume from a body
        # or accept metadata inside an embedded template or script.
        if tag not in ("title", "script", "style", "meta", "link", "base", "noscript", "template"):
            self.phase = "done"
        elif tag in ("title", "script", "style", "noscript", "template"):
            self.nested.append(tag)
        elif tag == "meta" and not self.nested:
            fields = dict(attrs)
            key = fields.get("property")
            if any(k == "property" and v == "article:published_time" for k, v in attrs):
                # A duplicate attribute can mean different things to different readers.
                if len(attrs) != len(fields):
                    self.publications.add("")
                else:
                    self.publications.add((fields.get("content") or "").strip())
            if key in ("og:title", "og:url", "og:description"):
                value = " ".join((fields.get("content") or "").split())
                if key in self.meta and self.meta[key] != value:
                    raise ValueError("Ambiguous article metadata")
                self.meta[key] = value


def article_preview(raw: bytes, title: str, url: str, title_suffix: str) -> PublisherPreview:
    head = _ArticleHead()
    head.feed(raw.decode("utf-8-sig"))
    head.close()
    title = " ".join(title.split())
    page_title = (head.meta.get("og:title") or "").removesuffix(title_suffix)
    if head.meta.get("og:url") != url or plain(page_title, 140) != title:
        raise ValueError("Article changed since intake")
    summary = plain(head.meta.get("og:description"), 1200)
    # A breaking-news page can carry only an opening bracket as its summary.
    if summary == title or "<" in summary or ">" in summary or not any(c.isalnum() for c in summary):
        raise ValueError("Missing plain publisher summary")
    return PublisherPreview(summary, _publication(head.publications))


def article_summary(raw: bytes, title: str, url: str, title_suffix: str) -> str:
    return article_preview(raw, title, url, title_suffix).summary


async def read_preview(item: dict) -> PublisherPreview:
    url = item["source"]["url"]
    publisher = FEEDS.get(item["source"]["source_id"])
    if publisher is None or not publisher.article.fullmatch(url):
        raise ValueError("No supported publisher for this article")
    raw = await _publisher_bytes(url)
    return await asyncio.to_thread(article_preview, raw, item["title"], url, publisher.page_title_suffix)


async def read_summary(item: dict) -> str:
    return (await read_preview(item)).summary


class PublisherPreviews:
    """The single MCP reader never waits for a news site. Share checks by edition."""

    def __init__(self):
        self.jobs: dict[str, tuple[float, asyncio.Task]] = {}
        self.closed = False

    @staticmethod
    async def _fetch(item):
        try:
            return await read_preview(item)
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
        if self.closed or not job or now >= min(job[0], item["source"]["expires_at"]):
            return None
        task = job[1]
        return task.result() if task.done() and not task.cancelled() else None

    def lookup(self, item: dict, now: float) -> tuple[bool, PublisherPreview | None]:
        """Return (finished, preview). Failures are cached only until the next refresh."""
        if self.closed:
            return True, None
        self.retire(now)
        source = item["source"]
        key = self._key(item)
        if key not in self.jobs:
            # Match the worker's existing background lookup concurrency.
            # A busy desk returns checking without accumulating more jobs.
            if sum(not job.done() for _, job in self.jobs.values()) >= 4:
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
