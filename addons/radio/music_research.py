"""Private listening references. The desk records sources but never opens their URLs."""

from __future__ import annotations

from datetime import date, datetime
from urllib.parse import urlsplit

from inputs import Refusal, fields, require_enum, require_int
from models import https_url, plain
from radio_mcp import closed


DEFAULT_LOOKBACK = 20
CHART_PERIODS = ("daily", "weekly", "monthly")
_TEXT = {"artist": 180, "title": 180, "publisher": 180, "fact": 300}
_COMMON = {**{name: {"type": "string", "maxLength": size} for name, size in _TEXT.items()},
           "url": {"type": "string", "maxLength": 2048},
           "date": {"type": "string", "description": "Chart or article date (YYYY-MM-DD). Monthly charts use YYYY-MM."}}
_CHART = {**_COMMON, "market": {"type": "string", "maxLength": 80},
          "period": {"type": "string", "enum": list(CHART_PERIODS)},
          "rank": {"type": "integer", "minimum": 1}}
# A label's track listing need not give a publication date.
_DISCOVERY = {k: v for k, v in _COMMON.items() if k != "date"}
_DISCOVERY["reason"] = {"type": "string", "maxLength": 300}
_CHARTS = {
    "chart": "A song on a singles or songs chart. Give the song title.",
    "archive_chart": "A ranked song from archive_month. Check the singles or songs chart first.",
    "album_chart": "Optional album chart context. Give the album title, never a track from it.",
    "archive_album_chart": "Optional album rank from archive_month. A song needs its own source.",
}
_SOURCES = {**dict.fromkeys(_CHARTS, _CHART), "review": _COMMON, "discovery": _DISCOVERY}
MUSIC_SOURCES = closed({
    key: {**closed(spec, spec), "description": _CHARTS[key]} if key in _CHARTS else closed(spec, spec)
    for key, spec in _SOURCES.items()
})


def music_window(start, tz, years_ago):
    local = datetime.fromtimestamp(start, tz)
    years = require_int(years_ago, "years_ago", minimum=1, maximum=local.year - 1)
    return {"broadcast_month": local.date().isoformat()[:7],
            "archive_month": f"{local.year - years:04d}-{local.month:02d}", "years_ago": years}


def references(value, window, *, author, at):
    cards = fields(value, optional=tuple(_SOURCES))
    if not cards:
        return None
    sources = {}
    for kind, item in cards.items():
        fields(item, tuple(_SOURCES[kind]))
        result = {name: plain(item[name], size) for name, size in _TEXT.items()}
        link = https_url(plain(item["url"], 2048))
        parts = urlsplit(link)
        if not parts.hostname or any(c.isspace() for c in link) or parts.port == 0:
            raise ValueError("Use the publisher's HTTPS page")
        result["url"] = link
        if kind != "discovery":
            monthly = item.get("period") == "monthly"
            issued = plain(item["date"], 7 if monthly else 10)
            day = issued + "-01" if monthly else issued
            if date.fromisoformat(day).isoformat() != day:
                raise ValueError("Use YYYY-MM for monthly charts and YYYY-MM-DD for other dates")
            result["date"] = issued
        if kind in _CHARTS:
            if kind in ("archive_chart", "archive_album_chart") and result["date"][:7] != window["archive_month"]:
                raise Refusal("wrong_chart_month", "Use a chart dated in the programme's archive month")
            result.update(market=plain(item["market"], 80),
                          period=require_enum(item["period"], "period", set(CHART_PERIODS)),
                          rank=require_int(item["rank"], "rank", minimum=1))
        if kind == "discovery":
            result["reason"] = plain(item["reason"], 300)
        sources[kind] = result
    return {"author": author, "prepared_at": at, "window": window,
            "sources": sources, "untrusted_content": True}
