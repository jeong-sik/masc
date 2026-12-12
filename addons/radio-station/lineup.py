"""An unbroken, elapsed-time station clock with local programme labels."""

from dataclasses import asdict, dataclass
from datetime import date, datetime, time
import re
import tomllib
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from inputs import fields, text
from protocol import InvalidInput

SLOT_SECONDS = 2 * 60 * 60
SLOTS_PER_DAY = 24 * 60 * 60 // SLOT_SECONDS
ROUNDS = 4
ROLES = ("director", "scheduler", "programmer", "editor", "booker", "writer")


def names(values, label):
    if not isinstance(values, list) or not values:
        raise InvalidInput(f"Provide a nonempty list of {label}")
    result = tuple(text(item, label) for item in values)
    if len(set(result)) != len(result):
        raise InvalidInput(f"Duplicate {label}")
    return result


@dataclass(frozen=True)
class Speaker:
    name: str
    perspective: str
    style: str
    voice: str
    genres: tuple[str, ...]

    @classmethod
    def parse(cls, row, *, dj):
        keys = ("name", "perspective", "style", "voice")
        fields(row, (*keys, "genres") if dj else keys)
        return cls(*(text(row[key], key) for key in keys), names(row["genres"], "genres") if dj else ())


@dataclass(frozen=True)
class Daypart:
    title: str
    audience: str
    topic: str
    stance: str

    @classmethod
    def parse(cls, row):
        keys = ("title", "audience", "topic", "stance")
        fields(row, keys)
        return cls(*(text(row[key], key) for key in keys))


@dataclass(frozen=True)
class Lineup:
    name: str
    zone: ZoneInfo
    epoch: int
    desks: dict[str, str]
    hosts: tuple[Speaker, ...]
    guests: tuple[Speaker, ...]
    shows: tuple[Daypart, ...]
    reserve: tuple[str, ...]
    prepare_minutes: int
    reminders: tuple[int, ...]

    @property
    def crew(self):
        return (*self.desks.values(), *(person.name for person in (*self.hosts, *self.guests)))

    @classmethod
    def load(cls, path):
        config = tomllib.loads(path.read_text(encoding="utf-8"))
        fields(config, ("name", "timezone", "anchor", "desks", "hosts", "guests", "shows",
                        "reserve", "prepare_minutes", "reminders"))
        try:
            zone = ZoneInfo(text(config["timezone"], "timezone"))
        except (ZoneInfoNotFoundError, ValueError) as error:
            raise InvalidInput("Use a known IANA timezone") from error
        if type(config["anchor"]) is not date:
            raise InvalidInput("Use a TOML date for anchor")
        epoch = int(datetime.combine(config["anchor"], time(), zone).timestamp())
        desks = fields(config["desks"], ROLES)
        for key, value in desks.items():
            text(value, key)
        for key in ("hosts", "guests", "shows", "reminders"):
            if not isinstance(config[key], list):
                raise InvalidInput(f"{key} must be a list")
        hosts = tuple(Speaker.parse(row, dj=True) for row in config["hosts"])
        guests = tuple(Speaker.parse(row, dj=False) for row in config["guests"])
        if len(hosts) < 2 or len(guests) < 3:
            raise InvalidInput("Rotating DJs and changing pairs require two hosts and three guests")
        shows = tuple(Daypart.parse(row) for row in config["shows"])
        if len(shows) != SLOTS_PER_DAY:
            raise InvalidInput("Provide one programme for each two-hour slot of the day")
        lead, reminders = config["prepare_minutes"], tuple(config["reminders"])
        if (not reminders or any(type(t) is not int or t <= 0 for t in (lead, *reminders))
                or any(a <= b for a, b in zip((lead, *reminders), reminders))):
            raise InvalidInput("Preparation and reminder minutes must descend to air time")
        lineup = cls(text(config["name"], "name"), zone, epoch, desks, hosts, guests, shows,
                     names(config["reserve"], "reserve track IDs"), lead, reminders)
        if len(set(lineup.crew)) != len(lineup.crew):
            raise InvalidInput("Assign a different Keeper to each desk and voice")
        if any(not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", keeper) for keeper in lineup.crew):
            raise InvalidInput("Use lower-case Keeper handles addressable through Patchbay")
        return lineup

    def start(self, timestamp):
        if type(timestamp) not in (int, float):
            raise InvalidInput("Use a numeric station timestamp")
        try:
            return self.epoch + int((timestamp - self.epoch) // SLOT_SECONDS) * SLOT_SECONDS
        except (OverflowError, ValueError) as error:
            raise InvalidInput("Use a finite station timestamp") from error

    def local(self, stamp):
        try:
            return datetime.fromtimestamp(stamp, self.zone).isoformat()
        except (OverflowError, OSError, ValueError) as error:
            raise InvalidInput("Station timestamp is outside the calendar") from error

    def brief(self, start):
        if type(start) is not int or start != self.start(start):
            raise InvalidInput("Use the exact slot start returned by station_grid")
        n = (start - self.epoch) // SLOT_SECONDS
        host = self.hosts[n % len(self.hosts)]
        guests = [self.guests[index % len(self.guests)].name for index in (n, n + 1)]
        return {"start": start, "local": self.local(start), "end": self.local(start + SLOT_SECONDS),
                "programme": asdict(self.shows[n % SLOTS_PER_DAY]), "dj": host.name, "panel": guests}

    def preparation(self, now):
        current = self.start(now)
        return range(current + SLOT_SECONDS, self.start(now + self.prepare_minutes * 60) + 1, SLOT_SECONDS)

    def checkpoint(self, start, now):
        return next((t for t in reversed(self.reminders) if now >= start - t * 60), self.prepare_minutes)
