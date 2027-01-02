"""Turn a dated KMA observation, never a forecast or a station ID, into speech."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from html.parser import HTMLParser
from pathlib import Path
import re
import tomllib
from urllib.parse import parse_qs, urlsplit
from zoneinfo import ZoneInfo

URL = "https://www.weather.go.kr/w/weather/land/city-obs.do"
KST = ZoneInfo("Asia/Seoul")
# Hourly observations. Allow the next table time to publish, but never carry
# yesterday's last fetch through a prolonged interruption.
VALID_FOR = 75 * 60
_DIGITS = "영일이삼사오육칠팔구"
_HOURS = ("열두", "한", "두", "세", "네", "다섯", "여섯", "일곱", "여덟", "아홉", "열", "열한")


def _points() -> dict[int, tuple[str, float | None, float | None]]:
    # This catalogue ships beside the module, including in a shared checkout.
    with Path(__file__).resolve().with_name("weather-points.toml").open("rb") as source:
        stations = tomllib.load(source)
    if not stations:
        raise ValueError("No KMA observation points")
    points = {}
    for code, row in stations.items():
        if not re.fullmatch("[1-9][0-9]{1,2}", code) or not isinstance(row, dict):
            raise ValueError(f"Invalid KMA observation point {code}")
        name = row.get("name")
        if not isinstance(name, str) or not name.strip():
            raise ValueError(f"Station {code} has no name")
        if row.keys() == {"name"}:
            points[int(code)] = (name, None, None)
            continue
        lat, lon = row.get("latitude"), row.get("longitude")
        if (row.keys() != {"name", "latitude", "longitude"}
                or type(lat) not in (int, float) or not -90 <= lat <= 90
                or type(lon) not in (int, float) or not -180 <= lon <= 180):
            raise ValueError(f"Invalid coordinates for station {code}")
        points[int(code)] = (name, float(lat), float(lon))
    return points


POINTS = _points()


def number(n: int) -> str:
    if n < 10:
        return _DIGITS[n]
    if n == 100:
        return "백"
    tens, units = divmod(n, 10)
    return (number(tens) if tens > 1 else "") + "십" + (number(units) if units else "")


def temperature(tenths: int) -> str:
    whole, decimal = divmod(abs(tenths), 10)
    return ("영하 " if tenths < 0 else "") + number(whole) + (" 점 " + number(decimal) if decimal else "") + " 도"


def clock_word(stamp: int) -> str:
    hour = datetime.fromtimestamp(stamp, KST).hour
    if hour in (0, 12):
        return "자정" if not hour else "정오"
    return ("오전 " if hour < 12 else "오후 ") + _HOURS[hour % 12] + " 시"


@dataclass(frozen=True)
class Reading:
    station: int
    tenths: int
    humidity: int | None
    sky: str

    @property
    def name(self) -> str:
        return POINTS[self.station][0]

    def public(self) -> dict:
        _, lat, lon = POINTS[self.station]
        return dict(id=self.station, name=self.name, lat=lat, lon=lon, celsius=self.tenths / 10,
                    humidity=self.humidity, sky=self.sky)

    def local(self) -> str:
        extra = " " + self.sky + "," if self.sky else ""
        detail = "" if self.humidity is None else ", 습도 " + number(self.humidity) + " 퍼센트"
        return f"{self.name} 관측소입니다.{extra} 기온 {temperature(self.tenths)}{detail}입니다."


# Require observations from the capital region, Gangwon, central inland,
# Honam, Yeongnam and Jeju before calling this a national bulletin.
AREAS = ((108, 112, 119), (105, 101, 114), (133, 131, 239), (156, 146, 165),
         (159, 143, 152), (184, 189, 188))


@dataclass(frozen=True)
class Report:
    observed: int
    readings: dict[int, Reading]

    @property
    def expires(self) -> int:
        return self.observed + VALID_FOR

    def national(self) -> str:
        cities = [next(self.readings[n] for n in region if n in self.readings) for region in AREAS]
        def pair(a, b):
            return f"{a.name} {temperature(a.tenths)}, {b.name} {temperature(b.tenths)}입니다."
        a, b, c, d, e, f = cities
        return (f"전국 날씨입니다. 기상청 {clock_word(self.observed)} 관측입니다. "
                f"{pair(a, b)} {pair(c, d)} {pair(e, f)}")

    def closing(self) -> str:
        # Give listeners without a selected location two more observations.
        extra = [r for k, r in self.readings.items() if all(k not in area for area in AREAS)]
        if len(extra) >= 2:
            ordered = sorted(extra, key=lambda r: (r.tenths, r.station))
            a, b = ordered[0], ordered[-1]
            return f"이어서 {a.name} {temperature(a.tenths)}, {b.name} {temperature(b.tenths)}입니다."
        return "기상청 관측 지점에 따라 같은 도시 안에서도 기온은 다를 수 있습니다."


# Accept known observation codes only. Text and scripts on the remote
# page are never scripts for the presenter.
_SKY = {
    "맑음": "맑음", "구름조금": "구름 조금", "구름많음": "구름 많음", "흐림": "흐림",
    "비": "비", "눈": "눈", "안개": "안개", "박무": "옅은 안개", "연무": "연무",
    "소나기": "소나기", "눈 끝": "눈 끝", "비 끝": "비 끝", "황사": "황사",
}


def _condition(value: str) -> str:
    if value in _SKY:
        return _SKY[value]
    match = re.fullmatch(r"(약한|보통|강한) (비|눈|진눈깨비|소나기)(?: (?:연속적|단속적))?", value)
    return " ".join(match.groups()) if match else ""


class _CityTable(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_table = False
        self.complete = False
        self.cell = ""
        self.columns = []
        self.header = False
        self.rows = []
        self.fields = []
        self.link = ""
        self.stamp = None
        self.top = False
        self.seen = ""

    def handle_starttag(self, tag, attrs):
        attr = dict(attrs)
        if tag == "div" and "cmp-table-topinfo" in (attr.get("class") or "").split():
            self.top = True
            self.seen = ""
        if tag == "table" and attr.get("id") == "weather_table":
            if self.in_table or self.complete:
                raise ValueError("Ambiguous city observation table")
            self.in_table = True
        if not self.in_table:
            return
        if tag == "tr":
            self.fields = []
            self.link = ""
            self.header = attr.get("id") == "table_header2"
        if tag in ("td", "th"):
            self.cell = tag
            self.fields.append("")
        if tag == "a" and len(self.fields) == 1:
            self.link = attr.get("href") or ""

    def handle_data(self, data):
        if self.top:
            self.seen += data
        if self.cell and self.in_table:
            self.fields[-1] += data

    def handle_endtag(self, tag):
        if self.top and tag == "div":
            self.top = False
            match = re.fullmatch(r"기상실황표(\d{4}\.\d{2}\.\d{2}\.\d{2}:00)", "".join(self.seen.split()))
            if match:
                if self.stamp is not None:
                    raise ValueError("Ambiguous issue time")
                self.stamp = match[1]
        if not self.in_table:
            return
        if tag in ("td", "th"):
            self.cell = ""
        if tag == "tr":
            if self.header:
                self.columns = ["".join(c.split()) for c in self.fields]
            elif self.link:
                self.rows.append((self.link, [c.strip() for c in self.fields]))
        if tag == "table":
            self.in_table, self.complete = False, True


def _same_observation(times: list[str], observed: datetime) -> bool:
    # KMA pads the header but can drop the leading zero from any of the
    # month, day and hour in a row link. Never import a neighbouring hour.
    if len(times) != 1:
        return False
    match = re.fullmatch(r"([0-9]{4})\.([0-9]{1,2})\.([0-9]{1,2})\.([0-9]{1,2}):00", times[0])
    return match is not None and tuple(map(int, match.groups())) == (
        observed.year, observed.month, observed.day, observed.hour)


def parse_observations(raw: bytes, now: float) -> Report:
    table = _CityTable()
    table.feed(raw.decode("utf-8-sig"))
    table.close()
    if not table.complete or not table.stamp:
        raise ValueError("Missing official city observations")
    observed = datetime.strptime(table.stamp, "%Y.%m.%d.%H:%M").replace(tzinfo=KST)
    stamp = int(observed.timestamp())
    if not stamp <= now < stamp + VALID_FOR:
        raise ValueError("Observations are stale or from the future")
    labels = ("이름", "현재기온", "습도%", "현재일기")
    if any(table.columns.count(label) != 1 for label in labels):
        raise ValueError("Unrecognized observation columns")
    name, temp, humidity, sky = (table.columns.index(label) for label in labels)
    readings = {}
    for link, row in table.rows:
        location = urlsplit(link)
        query = parse_qs(location.query, keep_blank_values=True)
        if (not location.path.endswith("city-obs.do") or not _same_observation(query.get("tm", []), observed)
                or len(query.get("stn", [])) != 1 or len(row) != len(table.columns)):
            continue
        code = query["stn"][0]
        if not re.fullmatch("[0-9]{2,3}", code):
            continue
        station = int(code)
        if station not in POINTS or POINTS[station][0] != row[name]:
            continue
        if station in readings:
            raise ValueError("Repeated station observation")
        if not re.fullmatch(r"-?[0-9]{1,2}(?:\.[0-9])?", row[temp]):
            continue
        value = round(float(row[temp]) * 10)
        rh = int(row[humidity]) if re.fullmatch(r"(?:[0-9]{1,2}|100)", row[humidity]) else None
        readings[station] = Reading(station, value, rh, _condition(row[sky]))
    if not all(any(n in readings for n in area) for area in AREAS):
        raise ValueError("Insufficient regional coverage")
    return Report(stamp, readings)


async def fetch_observations() -> bytes:
    import aiohttp

    async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=15), trust_env=False) as client:
        async with client.get(URL, allow_redirects=False) as response:
            if response.status != 200:
                raise ValueError("Observation source unavailable")
            body = bytearray()
            async for chunk in response.content.iter_chunked(16384):
                body.extend(chunk)
                if len(body) > 1_048_576:
                    raise ValueError("Observation source response is too large")
            return bytes(body)
