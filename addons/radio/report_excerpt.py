"""A producer's reading of a timed passage. No downloads or music catalog writes."""

from __future__ import annotations

import asyncio
from datetime import date
import json
from pathlib import Path
from urllib.parse import urlsplit

from inputs import Refusal, fields, require_bool, require_int, require_str
from models import VIDEO_RE, plain, read_private_file
from search import youtube_metadata
from studio_editor import MAX_WIRE_INT

# Notes are the producer's paraphrase of the transcript, never raw captions.
TEXT = {"type": "string", "maxLength": 600}
LINK = {"type": "string", "maxLength": 2048}
TIME = {"type": "integer", "minimum": 0, "maximum": MAX_WIRE_INT}
PROPERTIES = {
    "video_id": {"type": "string", "maxLength": 11},
    "transcript_url": LINK, "corroboration_url": LINK,
    "published_on": {"type": "string", "maxLength": 10},
    "before": TEXT, "passage": TEXT, "after": TEXT,
    "start_ms": TIME, "end_ms": TIME, "duration_ms": TIME,
}
SCHEMA = {
    "type": "object", "additionalProperties": False,
    "properties": PROPERTIES, "required": list(PROPERTIES),
    "description": "Read the publisher's transcript and corroborating source first. Summarize before, passage "
                   "and after in your own words. Verify the cut and full duration on the official player in "
                   "milliseconds. Use the report publication date (YYYY-MM-DD). Omit on an untimed report.",
}


def policy(home: Path | None) -> tuple[dict, bool]:
    """The station pairs each permitted transcript origin with an exact YouTube channel."""
    if home is None:
        return {}, False
    try:
        spec = fields(json.loads(read_private_file(home / "report-sources.json")),
                      ("publishers",), ("listener_playback",))
        publishers = spec["publishers"]
        if not isinstance(publishers, dict):
            return {}, False
        for host, item in publishers.items():
            fields(item, ("channel_url", "credit"))
            channel = urlsplit(plain(item["channel_url"], 2048))
            if (not host or host != urlsplit("https://" + host).hostname
                    or channel.scheme != "https" or channel.netloc != "www.youtube.com"
                    or not channel.path or channel.query or channel.fragment):
                return {}, False
            plain(item["credit"], 120)
        return publishers, require_bool(spec.get("listener_playback", False), "listener_playback")
    except (OSError, TypeError, ValueError):
        return {}, False


def _reference(value, field):
    url = plain(require_str(value, field), LINK["maxLength"])
    if url != value:
        raise Refusal("invalid_reference", "Use a canonical article URL")
    parts = urlsplit(url)
    if (parts.scheme != "https" or not parts.hostname or parts.netloc != parts.hostname
            or not parts.path.strip("/") or "\\" in url or any(c.isspace() for c in url)):
        raise Refusal("invalid_reference", "Use a public HTTPS article URL")
    return parts.hostname


def available(home, excerpt):
    host = _reference(excerpt["transcript_url"], "transcript_url")
    publishers, public = policy(home)
    return (publishers.get(host) == excerpt["publisher"]
            and (not excerpt["listener_playback"] or public))


async def verify(home, value, today: date) -> dict:
    value = fields(value, PROPERTIES)
    video = require_str(value["video_id"], "video_id")
    if not VIDEO_RE.fullmatch(video):
        raise Refusal("invalid_input", "Use the exact YouTube video ID")
    start, end, duration = (require_int(value[k], k, minimum=0, maximum=MAX_WIRE_INT)
                            for k in ("start_ms", "end_ms", "duration_ms"))
    if not (start < end <= duration and end - start < duration):
        raise Refusal("invalid_excerpt", "Select a passage within the recording, not the whole video")
    published = require_str(value["published_on"], "published_on")
    day = date.fromisoformat(published)
    if day.isoformat() != published or day > today:
        raise Refusal("invalid_excerpt", "Use a published report date in YYYY-MM-DD")
    for key in ("before", "passage", "after"):
        plain(value[key], TEXT["maxLength"])
    host = _reference(value["transcript_url"], "transcript_url")
    if host == _reference(value["corroboration_url"], "corroboration_url"):
        raise Refusal("invalid_reference", "Check an independent source as well as the transcript")
    publishers, public = policy(home)
    publisher = publishers.get(host)
    if not publisher:
        raise Refusal("unknown_publisher", "Check the station's permitted transcript publishers")
    # Only the ID goes to YouTube. Never fetch URLs or execute HTML from a brief.
    metadata = await asyncio.to_thread(youtube_metadata, video)
    if not metadata or metadata.get("author_url") != publisher["channel_url"]:
        raise Refusal("unconfirmed_channel", "Could not confirm the station-approved upload channel")
    return {**value, "publisher": publisher, "listener_playback": public}
