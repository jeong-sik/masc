"""What MusicBrainz, Wikidata, Wikipedia and YouTube know about a song, by exact numbers.

A recording is found by its ISRC and never by its title, because many songs share one.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
from html import unescape
from http.client import HTTPException
import re
import time
import urllib.error
from urllib.parse import urlencode, urlsplit
import urllib.request

from search import _NO_REDIRECT_OPENER, USER_AGENT, _http_get_json_sync

CATALOGUE = "https://musicbrainz.org"
MUSICBRAINZ = f"{CATALOGUE}/ws/2"
WIKIDATA = "https://www.wikidata.org/w/api.php"
PICTURE_HOSTS = frozenset({"i.ytimg.com", "upload.wikimedia.org", "thumb.wikimedia.org"})
PICTURE_KINDS = ((b"\xff\xd8\xff", "image/jpeg"), (b"\x89PNG\r\n\x1a\n", "image/png"),
                 (b"GIF87a", "image/gif"), (b"GIF89a", "image/gif"))
MAX_PICTURE_BYTES = 400 * 1024
PHOTO_WIDTH = 330
# MusicBrainz declines every request from an address that sends more than one a second.
MUSICBRAINZ_GAP_SECONDS = 1.1
# It also declines about one request in three when everyone else keeps it busy.
MUSICBRAINZ_TRIES = 4
MUSICBRAINZ_PAGE = 100
MAX_ALBUM_PAGES = 5
ABOUT_LETTERS = 420
SECTION_LETTERS = 1200
ARTICLE_LETTERS = 7000
WIKI_LICENCE = "CC BY-SA 4.0"
MUSICBRAINZ_ID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
ENTITY_URL = re.compile(r"https?://www\.wikidata\.org/wiki/(Q[1-9][0-9]*)")
HEADING = re.compile(r"^(={2,6}) (.+?) \1$", re.MULTILINE)
SENTENCE_END = re.compile(r"[.!?。](?=\s|$)")

type Fetch = Callable[[str], dict | list | None]
type FetchPicture = Callable[[str], "Picture | None"]


class Unanswered(Exception):
    """An outside service did not answer. Its silence says nothing about the song."""


@dataclass(frozen=True, slots=True)
class Picture:
    kind: str
    body: bytes


def fetch_json(url: str) -> dict | list | None:
    return _http_get_json_sync(url, timeout=8.0, no_page=(404,))


def fetch_picture(url: str) -> Picture | None:
    """None when the service has no such picture."""
    where = urlsplit(url)
    if where.scheme != "https" or where.hostname not in PICTURE_HOSTS:
        return None
    try:
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with _NO_REDIRECT_OPENER.open(request, timeout=8.0) as resp:
            body = resp.read(MAX_PICTURE_BYTES + 1)
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise Unanswered(where.hostname) from exc
    except (OSError, HTTPException) as exc:
        raise Unanswered(where.hostname) from exc
    return picture_from_bytes(body)


def picture_from_bytes(body: bytes) -> Picture | None:
    """Use the same media types and size limit when collecting and serving a picture."""
    kind = next((name for start, name in PICTURE_KINDS if body.startswith(start)), None)
    if body[:4] == b"RIFF" and body[8:12] == b"WEBP":
        kind = "image/webp"
    return Picture(kind, body) if kind and len(body) <= MAX_PICTURE_BYTES else None


def _ask(fetch: Fetch, url: str, **query: str | int) -> dict:
    found = fetch(f"{url}?{urlencode(query)}")
    if not isinstance(found, dict):
        raise Unanswered(urlsplit(url).hostname)
    return found


def _only(ids: set[str]) -> str | None:
    """The one id that every copy of a recording agrees on."""
    only = next(iter(ids)) if len(ids) == 1 else ""
    return only if MUSICBRAINZ_ID.fullmatch(only) else None


def _entity(relations: list[dict]) -> str | None:
    found = [ENTITY_URL.fullmatch(one["url"]["resource"]) for one in relations
             if one["type"] == "wikidata" and not one["ended"]]
    return found[0][1] if len(found) == 1 and found[0] else None


def people(relations: list[dict]) -> list[dict]:
    """Who worked on it and how, in the catalogue's own words."""
    parts: dict[str, dict[str, None]] = {}
    for one in relations:
        if who := one.get("artist"):
            detail = ", ".join(one.get("attributes") or ())
            parts.setdefault(who["name"], {})[f"{one['type']} ({detail})" if detail else one["type"]] = None
    return [{"name": name, "parts": list(done)} for name, done in parts.items()]


def recording(fetch: Fetch, isrc: str) -> dict:
    """The artist credited first on this recording number, the song it is a recording of, and
    its players. A number that MusicBrainz gives to different artists or songs names neither."""
    copies = _ask(fetch, f"{MUSICBRAINZ}/isrc/{isrc}", inc="artist-credits+artist-rels+work-rels",
                  fmt="json").get("recordings", [])
    relations = [one for copy in copies for one in copy.get("relations", ())]
    artist = _only({copy["artist-credit"][0]["artist"]["id"] for copy in copies if copy.get("artist-credit")})
    return {"artist": artist, "work": _only({one["work"]["id"] for one in relations if one.get("work")}) if artist else None,
            "people": people(relations) if artist else []}


def albums(fetch: Fetch, artist: str) -> list[dict[str, str | int]]:
    """Show the dated studio albums only after accounting for every release group."""
    total: int | None = None
    seen: set[str] = set()
    studio: list[tuple[str, str]] = []
    for _ in range(MAX_ALBUM_PAGES):
        offset = len(seen)
        page = _ask(fetch, f"{MUSICBRAINZ}/release-group", artist=artist, type="album",
                    limit=MUSICBRAINZ_PAGE, offset=offset, fmt="json")
        count = page.get("release-group-count")
        start = page.get("release-group-offset")
        rows = page.get("release-groups")
        if type(count) is not int or (start is not None and type(start) is not int) or not isinstance(rows, list):
            raise ValueError("Invalid release group page")
        if not all(isinstance(row, dict) for row in rows):
            raise ValueError("Invalid release group")
        if (start is not None and start != offset) or len(rows) > MUSICBRAINZ_PAGE or offset + len(rows) > count:
            return []
        if total is not None and count != total:
            return []
        total = count
        # The server counts live and undated releases too. Check their identities
        # before filtering so an overlap cannot stand in for a missing album.
        for row in rows:
            match row:
                case {"id": str(group)} if MUSICBRAINZ_ID.fullmatch(group) and group not in seen:
                    seen.add(group)
                case _:
                    return []
            if row.get("primary-type") != "Album" or row.get("secondary-types"):
                continue
            date = row.get("first-release-date")
            if isinstance(date, str) and re.match(r"[0-9]{4}", date):
                title = row.get("title")
                if not isinstance(title, str):
                    raise ValueError("Missing album title")
                studio.append((date, title))
        if len(seen) == total:
            return [{"title": title, "year": int(date[:4])}
                    for date, title in sorted(studio, key=lambda pair: pair[0])]
        if not rows:
            return []
    return []


def _cut(text: str, limit: int) -> str:
    """At most `limit` letters, ending with a whole sentence where there is one."""
    if limit <= 0:
        return ""
    line = " ".join(text.split())
    if len(line) <= limit:
        return line
    ends = [found.end() for found in SENTENCE_END.finditer(line) if found.end() <= limit]
    if ends:
        return line[:ends[-1]]
    boundary = line.rfind(" ", 0, limit)
    return line[:boundary if boundary > 0 else limit - 1] + "…"


def opening(text: str, limit: int = ABOUT_LETTERS) -> str:
    """The first paragraph, cut after a whole sentence."""
    return _cut(text.strip().split("\n", 1)[0], limit)


def sections(text: str) -> dict:
    """The start of each section under its full heading. `left_out` names the sections
    that did not fit, so nobody takes these for the whole page."""
    lead, *rest = HEADING.split(text)
    trail: list[str] = []
    found = [("", lead)]
    for marks, name, body in zip(rest[::3], rest[1::3], rest[2::3]):
        trail[len(marks) - 2:] = [name]
        found.append((" / ".join(trail), body))
    kept, left_out, room = [], [], ARTICLE_LETTERS
    for heading, body in found:
        if not body.strip():
            continue
        words = _cut(body, SECTION_LETTERS)
        if len(words) > room:
            left_out.append(heading)
            continue
        room -= len(words)
        kept.append({"heading": heading, "text": words, "whole": words == " ".join(body.split())})
    return {"sections": kept, "left_out": left_out}


def _photo(fetch: Fetch, wiki: str, name: str) -> dict | None:
    """Only show a picture when we can credit its maker and name its licence."""
    page = _ask(fetch, wiki, action="query", prop="imageinfo", iiprop="url|extmetadata", iiurlwidth=PHOTO_WIDTH,
                iiextmetadatafilter="Artist|LicenseShortName|NonFree", titles=f"File:{name}",
                format="json", formatversion=2)["query"]["pages"][0]
    if not page.get("imageinfo"):
        return None
    info = page["imageinfo"][0]
    metadata = info.get("extmetadata")
    if not isinstance(metadata, dict):
        return None
    non_free = metadata.get("NonFree", {})
    if not isinstance(non_free, dict) or non_free.get("value"):
        return None
    said = {key: " ".join(unescape(re.sub(r"<[^>]*>", " ", value)).split())
            for key, item in metadata.items()
            if isinstance(item, dict) and isinstance(value := item.get("value"), str)}
    if not said.get("Artist") or not said.get("LicenseShortName"):
        return None
    return {"url": info["thumburl"], "source": info["descriptionurl"],
            "credit": f"{said['Artist'][:120]} · {said['LicenseShortName']}"}


def _titles(fetch: Fetch, entity: str, languages: tuple[str, ...]) -> dict[str, str]:
    """The title of its Wikipedia page in each of the languages that has one."""
    links = _ask(fetch, WIKIDATA, action="wbgetentities", ids=entity, props="sitelinks",
                 sitefilter="|".join(f"{one}wiki" for one in languages),
                 format="json")["entities"][entity].get("sitelinks", {})
    return {one: links[f"{one}wiki"]["title"] for one in languages if f"{one}wiki" in links}


def _wiki(language: str) -> str:
    return f"https://{language}.wikipedia.org/w/api.php"


def about(fetch: Fetch, titles: dict[str, str]) -> dict | None:
    """The opening of the artist's Wikipedia page in the first language that has one."""
    if not titles:
        return None
    language, title = next(iter(titles.items()))
    page = _ask(fetch, _wiki(language), action="query", prop="extracts|pageimages|info", exintro=1, explaintext=1,
                piprop="name", pilicense="free", inprop="url", titles=title,
                format="json", formatversion=2)["query"]["pages"][0]
    if not (page.get("extract") or "").strip():
        return None
    return {"text": opening(page["extract"]), "source": page["fullurl"], "licence": WIKI_LICENCE,
            "photo": _photo(fetch, _wiki(language), page["pageimage"]) if page.get("pageimage") else None}


def article(fetch: Fetch, titles: dict[str, str]) -> dict | None:
    """The longest of its pages. A page in the station's language is often a few lines
    where another one tells the whole story."""
    pages = {}
    for language, title in titles.items():
        page = _ask(fetch, _wiki(language), action="query", prop="extracts|info", explaintext=1,
                    exsectionformat="wiki", inprop="url", titles=title,
                    format="json", formatversion=2)["query"]["pages"][0]
        if (page.get("extract") or "").strip():
            pages[language] = page
    if not pages:
        return None
    language, page = max(pages.items(), key=lambda one: len(one[1]["extract"]))
    return {"title": page["title"], "language": language, "source": page["fullurl"], "licence": WIKI_LICENCE,
            **sections(page["extract"])}


def song_story(fetch: Fetch, work: str, languages: tuple[str, ...]) -> dict:
    """Who wrote a song, and its own article."""
    relations = _ask(fetch, f"{MUSICBRAINZ}/work/{work}", inc="artist-rels+url-rels", fmt="json").get("relations", [])
    entity = _entity(relations)
    return {"people": people(relations), "article": article(fetch, _titles(fetch, entity, languages)) if entity else None}


def artist_notes(fetch: Fetch, artist: str, languages: tuple[str, ...]) -> dict:
    who = _ask(fetch, f"{MUSICBRAINZ}/artist/{artist}", inc="url-rels", fmt="json")
    entity = _entity(who.get("relations", []))
    titles = _titles(fetch, entity, languages) if entity else {}
    return {"name": who["name"], "about": about(fetch, titles), "article": article(fetch, titles),
            "albums": albums(fetch, artist)}


def cover_url(video: str) -> str:
    # The one size without black bars that every video has.
    return f"https://i.ytimg.com/vi/{video}/mqdefault.jpg"


def paced(fetch: Fetch, *, sleep: Callable[[float], None] = time.sleep,
          clock: Callable[[], float] = time.monotonic) -> Fetch:
    """Keeps MusicBrainz requests a gap apart, and asks again when it is busy. Only one
    thread calls it at a time."""
    last = float("-inf")

    def ask(url: str) -> dict | list | None:
        nonlocal last
        if not url.startswith(MUSICBRAINZ):
            return fetch(url)
        for _ in range(MUSICBRAINZ_TRIES):
            sleep(max(0.0, last + MUSICBRAINZ_GAP_SECONDS - clock()))
            last = clock()
            if (found := fetch(url)) is not None:
                return found
        return None

    return ask
