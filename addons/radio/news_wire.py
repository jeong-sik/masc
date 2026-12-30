"""Opt-in newsroom leads from dated publisher feeds. Never produces speech."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime
from email.utils import parsedate_to_datetime
from enum import StrEnum
from html.parser import HTMLParser
import json
import logging
from pathlib import Path
import re
from xml.etree import ElementTree
from zoneinfo import ZoneInfo

from editorial import brief, desk_binding
from models import PlaybackMode, SignalKind, identity, plain, read_private_file, slug


LOG = logging.getLogger("radio.news")
MAX_FEED_BYTES = 2 * 1024 * 1024
REFRESH_SECONDS = 15 * 60


@dataclass(frozen=True)
class Feed:
    url: str
    label: str
    lifetime: int
    # Only links of this shape become leads, and only these pages are read.
    article: re.Pattern[str]
    # The publisher's name after the headline in the page's og:title.
    page_title_suffix: str
    section: str
    # One publisher adds its section's campaign to the RSS link only.
    rss_suffix: str = ""
    date_field: str = "pubDate"


SEOUL_ARTICLE = re.compile(r"https://mediahub\.seoul\.go\.kr/archives/[0-9]+")
YONHAP_ARTICLE = re.compile(r"https://www\.yna\.co\.kr/view/AKR[0-9]{17}")
KHAN_ARTICLE = re.compile(r"https://www\.khan\.co\.kr/article/[0-9]{15}")
DONGA_ARTICLE = re.compile(r"https://www\.donga\.com/news/[A-Za-z]{1,24}/article/all/[0-9]{8}/[0-9]{8,10}/[1-9][0-9]?")
DC_DATE = "{http://purl.org/dc/elements/1.1/}date"
# The operator selects publishers, never a URL supplied by a listener or Keeper.
FEEDS = {
    "seoul": Feed("https://mediahub.seoul.go.kr/news/rss/", "내 손안에 서울", 24 * 3600, SEOUL_ARTICLE, "", "local"),
    "seoul-culture": Feed("https://mediahub.seoul.go.kr/news/rss/06", "내 손안에 서울 문화", 72 * 3600,
                          SEOUL_ARTICLE, "", "culture"),
    **{f"yonhap-{section}": Feed(f"https://www.yna.co.kr/rss/{name}.xml", "연합뉴스", 24 * 3600,
                                YONHAP_ARTICLE, " | 연합뉴스", section)
       for section, name in (("politics", "politics"), ("world", "international"), ("society", "society"),
                             ("culture", "culture"), ("entertainment", "entertainment"))},
    **{f"khan-{section}": Feed(f"https://www.khan.co.kr/rss/rssdata/{name}.xml", "경향신문", 24 * 3600,
                              KHAN_ARTICLE, "", section,
                              rss_suffix=f"/?utm_source=khan_rss&utm_medium=rss&utm_campaign={name}",
                              date_field=DC_DATE)
       for section, name in (("politics", "politic_news"), ("world", "kh_world"),
                             ("society", "society_news"), ("culture", "culture_news"))},
    **{f"donga-{section}": Feed(f"https://rss.donga.com/{name}.xml", "동아일보", 24 * 3600,
                               DONGA_ARTICLE, "", section)
       for section, name in (("politics", "politics"), ("world", "international"),
                             ("society", "national"), ("culture", "culture"))},
}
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


def parse_feed(key: str, raw: bytes, now: float, *, include_inactive=False) -> list[dict]:
    """Discard bodies, images, markup and invalid timestamps at intake."""
    if len(raw) > MAX_FEED_BYTES:
        raise ValueError("News response too large")
    xml = raw.decode("utf-8-sig")
    if "\0" in xml or "<!DOCTYPE" in xml or "<!ENTITY" in xml:
        raise ValueError("Not a plain RSS feed")
    root = ElementTree.fromstring(xml)
    if root.tag != "rss" or root.find("channel") is None:
        raise ValueError("Missing RSS channel")
    publisher = FEEDS[key]
    latest = {}
    for item in root.iterfind("./channel/item"):
        url = (item.findtext("link") or "").strip().removesuffix(publisher.rss_suffix)
        if not publisher.article.fullmatch(url):
            continue
        try:
            date = (item.findtext(publisher.date_field) or "").strip()
            at = datetime.fromisoformat(date) if publisher.date_field == DC_DATE else parsedate_to_datetime(date)
            if at.tzinfo is None:
                continue
            published = at.timestamp()
            expires = published + publisher.lifetime
            if not include_inactive and not published <= now < expires:
                continue
            title = plain(item.findtext("title") or "", 140)
        except (ValueError, TypeError, OverflowError, OSError):
            continue
        if not title or any(c in title for c in "<>"):
            continue
        # Preserve contradictory editions for the desk even within one feed.
        latest.setdefault((url, published, " ".join(title.split())), {
            "source_id": key, "publisher": publisher.label, "url": url, "published_at": published,
            "expires_at": expires, "title": title,
        })
    return sorted(latest.values(), key=lambda v: v["published_at"], reverse=True)


async def fetch_feed(key: str) -> bytes:
    return await _publisher_bytes(FEEDS[key].url)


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


async def refresh_news(air, home, fetch=fetch_feed):
    """The mic only receives new editions. An assigned desk also sees outages."""
    air.news_refresh_generation += 1
    generation = air.news_refresh_generation
    sources = sync_feeds(air, home)
    requested = sorted({key for keys in sources.values() for key in keys})
    if not requested or air.store.mode() != PlaybackMode.LIVE:
        return
    results = await asyncio.gather(*(fetch(k) for k in requested), return_exceptions=True)
    if generation != air.news_refresh_generation:
        return
    if sync_feeds(air, home) != sources or air.store.mode() != PlaybackMode.LIVE:
        return
    now = float(air.clock())
    by_source = {}
    for key, raw in zip(requested, results):
        try:
            if isinstance(raw, BaseException):
                raise ValueError("News source unavailable")
            # A changed date can invalidate a reading even if the new date
            # makes the replacement ineligible for the live queue.
            by_source[key] = await asyncio.to_thread(parse_feed, key, raw, now, include_inactive=True)
        except (ElementTree.ParseError, ValueError, RecursionError):
            LOG.warning("No usable RSS edition from %s", key)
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


async def news_loop(air, home):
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
                await refresh_news(air, home)
                last_selection = selection
            wait = max(1, min(15, due - now))
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            LOG.warning("News desk refresh failed (%s)", type(exc).__name__)
        await asyncio.sleep(wait)
