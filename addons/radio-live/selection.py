"""A shelf of official, individually selectable videos. It never runs a playlist."""

from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import secrets
from urllib.parse import parse_qs, urlsplit

from microphone import spoken
from radio_plan import exact, plain

VIDEO = re.compile(r"[A-Za-z0-9_-]{11}")


def video_id(value):
    """Return only an ID. Never make a server request to a listener URL."""
    if not isinstance(value, str) or len(value) > 2048:
        return None
    if VIDEO.fullmatch(value):
        return value
    try:
        url = urlsplit(value)
    except ValueError:
        return None
    if url.scheme != "https":
        return None
    host = url.netloc.lower()
    if host == "youtu.be":
        video = url.path[1:]
    elif host in ("www.youtube.com", "music.youtube.com", "youtube.com", "m.youtube.com") and url.path == "/watch":
        values = parse_qs(url.query, keep_blank_values=True).get("v", [])
        if len(values) != 1:
            return None
        video = values[0]
    else:
        return None
    return video if VIDEO.fullmatch(video) else None


# Match common Korean forms without changing what the presenter announces.
ARTISTS = (
    ("아이유", "IU"), ("뉴진스", "NewJeans"), ("싸이", "PSY"),
    ("데이식스", "DAY6"), ("악뮤", "악동뮤지션", "AKMU"), ("트와이스", "TWICE"),
    ("방탄소년단", "BTS"), ("빅뱅", "BIGBANG"),
    ("십센치", "10CM", "십센티"), ("잔나비", "Jannabi"), ("검정치마", "The Black Skirts"),
    ("자우림", "Jaurim"), ("볼빨간사춘기", "BOL4"), ("새소년", "Se So Neon"),
    ("혁오", "Hyukoh"), ("멜로망스", "MeloMance"), ("비비", "BIBI"),
    ("치즈", "Cheeze"), ("스텔라장", "Stella Jang"), ("슬로우다이브", "Slowdive"),
    ("멘 아이 트러스트", "Men I Trust"), ("시가렛 애프터 섹스", "Cigarettes After Sex"),
    ("본 이베어", "Bon Iver", "본 이버"), ("쇼팽", "Chopin"), ("드뷔시", "Debussy"),
    ("이하이", "Lee Hi"), ("오혁", "Oh Hyuk"),
)
# A translated title identifies a song only for its own artist.
TITLES = (
    ("아이유", ("밤편지", "Through the Night")), ("아이유", ("좋은 날", "Good Day")),
    ("아이유", ("금요일에 만나요", "Friday")), ("아이유", ("블루밍", "Blueming")),
    ("아이유", ("러브 포엠", "Love Poem")), ("뉴진스", ("디토", "Ditto")),
    ("싸이", ("강남스타일", "Gangnam Style")), ("방탄소년단", ("다이너마이트", "Dynamite")),
    ("비비", ("밤양갱", "Bam Yang Gang")), ("Cigarettes After Sex", ("아포칼립스", "Apocalypse")),
    ("Bon Iver", ("홀로신", "Holocene")), ("Kassia", ("드뷔시 달빛", "Clair de Lune")),
    ("Rousseau", ("쇼팽 녹턴 작품 9의 2번", "Chopin Nocturne Op. 9 No. 2")),
)
SEARCH_ONLY = (
    ("녹턴", "Nocturne"), ("제이팝", "Jpop"), ("재즈", "jazz"), ("어쿠스틱", "acoustic"),
    ("클래식", "classical"), ("인디", "indie"), ("드림팝", "dream pop"),
)


def normalize(text):
    return "".join(c for c in text.casefold() if c.isalnum())


NAMES = ARTISTS + tuple(names for _, names in TITLES) + SEARCH_ONLY
ALIASES = {normalize(n): tuple(normalize(a) for a in names) for names in NAMES for n in names}
ARTIST_KEYS = {normalize(name): normalize(group[0]) for group in ARTISTS for name in group}


def artist_key(artist):
    name = normalize(artist)
    return ARTIST_KEYS.get(name, name)


TITLE_KEYS = {(artist_key(artist), normalize(name)): normalize(group[0])
              for artist, group in TITLES for name in group}


def song_key(artist, title):
    name, track = artist_key(artist), normalize(title)
    return name, TITLE_KEYS.get((name, track), track)


def aliases(text):
    key = normalize(text)
    return ALIASES.get(key, (key,))


@dataclass(frozen=True)
class Song:
    video: str
    artist: str
    title: str
    seconds: int
    tags: tuple[str, ...]
    source: str
    channel: str

    @classmethod
    def read(cls, row):
        exact(row, cls.__annotations__)
        if (not isinstance(row["video"], str) or not VIDEO.fullmatch(row["video"])
                or type(row["seconds"]) is not int or not 0 < row["seconds"] < 7200
                or not isinstance(row["tags"], list) or not 0 < len(row["tags"]) <= 8):
            raise ValueError("Invalid or unmeasured music video")
        artist, title = spoken(row["artist"], 86), spoken(row["title"], 96)
        if not normalize(artist) or not normalize(title) or any(c in artist + title for c in "{}"):
            raise ValueError("Use a public artist and song title")
        channel = plain(row["channel"], 100)
        if row["source"] != "external-youtube" or not normalize(channel):
            raise ValueError("Only curated external music is enabled")
        return cls(row["video"], artist, title, row["seconds"], tuple(spoken(t, 24) for t in row["tags"]),
                   row["source"], channel)

    def public(self):
        return {**asdict(self), "url": "https://www.youtube.com/watch?v=" + self.video}

    def candidate(self, requests):
        return {"id": self.video, "artist": self.artist, "title": self.title, "tags": list(self.tags),
                "seconds": self.seconds, "requests": requests}


class Library:
    def __init__(self, source=None):
        path = source or Path(__file__).with_name("library.json")
        rows = json.loads(path.read_bytes())
        if not isinstance(rows, list) or not rows:
            raise ValueError("Add at least one verified official music video")
        self.songs = {}
        self.by_song = {}
        for row in rows:
            track = Song.read(row)
            key = song_key(track.artist, track.title)
            if track.video in self.songs or key in self.by_song:
                raise ValueError("Duplicate title or video")
            self.songs[track.video] = track
            self.by_song[key] = track

    def find(self, query, limit=12):
        query = plain(query, 160)
        if (key := video_id(query)) in self.songs:
            return [self.songs[key].public()]
        terms = [normalize(q) for q in query.split() if normalize(q)]
        if not terms:
            return []
        matches = []
        for song in self.songs.values():
            names = [a + t for a in aliases(song.artist) for t in aliases(song.title)]
            terms_for_song = [*names, *aliases(song.artist), *aliases(song.title), normalize(song.channel)]
            terms_for_song += [v for tag in song.tags for v in aliases(tag)]
            if all(any(q in word for word in terms_for_song) for q in terms):
                matches.append((normalize(query) not in names, normalize(query) not in aliases(song.title), song))
        matches.sort(key=lambda entry: entry[:2])
        return [row.public() for _, _, row in matches[:limit]]

    def exact_match(self, artist, title):
        return self.by_song.get(song_key(artist, title))

    def choices(self, *, previous, requests, blocked, remaining, sound='', randomizer=None, prior_programme=()):
        """Offer current requests and a fresh sample. Only the booked DJ selects a record."""
        previous = list(previous)
        played = set(previous)
        available = [track for track in self.songs.values()
                     if track.video not in played and track.video not in blocked
                     and track.seconds <= remaining]
        # A request can bring back a song from the previous show. Near the
        # boundary a short encore is preferable to an empty list of options.
        earlier = set(prior_programme)
        available = [t for t in available if requests.get(t.video) or t.video not in earlier] or available
        rng = randomizer or secrets.SystemRandom()
        rng.shuffle(available)
        # Keep the programme's sound represented without reserving a song or preselecting a queue.
        styles = {normalize(style) for style in sound.split("·")} - {""}

        def rank(track):
            requested = requests.get(track.video, 0)
            matches = any(normalize(tag).endswith(style) for tag in track.tags for style in styles)
            return requested, matches if not requested else False

        available.sort(key=rank, reverse=True)
        # A specific request can justify an encore. Keep other offers broad
        # when the same artist has just been on, even with a different song.
        recent = {artist_key(self.songs[key].artist) for key in previous[:4] if key in self.songs}
        fresh = [track for track in available if requests.get(track.video) or artist_key(track.artist) not in recent]
        pool = (fresh or available)[:24]
        return [song.candidate(requests.get(song.video, 0)) for song in pool]
