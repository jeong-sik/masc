"""The station reads seeded weather observations, traffic and channel settings.

Each source draws measurements and faults before sending its page. Check both
programs against those facts without reading back the HTML or JSON.
"""

from __future__ import annotations

from collections import Counter, deque
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from email.utils import format_datetime
import html
from itertools import batched
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import tomllib
import unittest
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_store_in_ocaml as records  # noqa: E402
import traffic  # noqa: E402
import weather_desk  # noqa: E402
from fed_program import run_fed  # noqa: E402

RADIO = Path(__file__).resolve().parents[1] / "radio"
KST = ZoneInfo("Asia/Seoul")
with (RADIO / "weather-points.toml").open("rb") as source:
    POINTS = {int(code): (point["name"], point.get("latitude"), point.get("longitude"))
              for code, point in tomllib.load(source).items()}
with (RADIO / "weather-bulletin.toml").open("rb") as source:
    BULLETIN = tomllib.load(source)
with (RADIO / "traffic-bulletin.toml").open("rb") as source:
    TRAFFIC = tomllib.load(source)
AHEAD, BEHIND = TRAFFIC["ahead_seconds"], TRAFFIC["behind_seconds"]
MAX_AGE = min(999, BEHIND)  # The HTTP field in this feed has at most three digits.
URL = BULLETIN["source"]
DIRECTORY, _, TABLE = urlsplit(URL).path.rpartition("/")
LINK_BASES = ("", DIRECTORY + "/", urlsplit(URL)._replace(path="/", query="", fragment="").geturl())
VALID_FOR = BULLETIN["valid_seconds"]
AREAS = tuple(tuple(area) for area in BULLETIN["areas"])

PAGES = 300
ANSWERS = 300
SETTINGS = 200
LIMITS = ("max_page_kib", "max_html_errors", "max_parse_cpu_seconds", "max_parse_allocated_mib")
PAGE_BYTES = BULLETIN["max_page_kib"] * 1024
TRAFFIC_BYTES = 16 * 1024
PRIVATE_NOTE = "비공개-traffic-note"
COLUMNS = ("이름", "현재 일기", "시정 km", "운량 1/10", "현재 기온", "이슬점 온도", "습도 %", "풍속")
# Each draw supplies both the published field and what the listener can hear.
SKIES = (("맑음", "맑음"), ("구름조금", "구름 조금"), ("구름많음", "구름 많음"), ("흐림", "흐림"),
         ("비", "비"), ("눈 끝", "눈 끝"), ("박무", "옅은 안개"), ("황사", "황사"), ("", ""),
         ("10", ""), ("우박", ""), ("약한 비", "약한 비"), ("강한 눈 연속적", "강한 눈"),
         ("보통 진눈깨비 단속적", "보통 진눈깨비"), ("약한 안개", ""), ("강한  비", ""), ("약한 소나기 가끔", ""))
WARMTHS = (("-12.4", -12.4, "영하 십이 점 사 도"), ("-0.3", -0.3, "영하 영 점 삼 도"),
           ("-0.0", 0.0, "영 도"), ("0.0", 0.0, "영 도"), ("0.7", 0.7, "영 점 칠 도"),
           ("7", 7.0, "칠 도"), ("10.0", 10.0, "십 도"), ("19.5", 19.5, "십구 점 오 도"),
           ("20.1", 20.1, "이십 점 일 도"), ("31.8", 31.8, "삼십일 점 팔 도"), ("-7", -7.0, "영하 칠 도"))
NO_WARMTH = tuple((raw, None, "") for raw in ("", "-", "100.0", "1.25", "+3.0", "3,1", "영하"))
NUMBERS = ("영", *(tens + unit for tens in ("", "십", "이십", "삼십", "사십", "오십", "육십", "칠십", "팔십", "구십")
                  for unit in ("", "일", "이", "삼", "사", "오", "육", "칠", "팔", "구") if tens or unit), "백")
HOURS = ("자정", "오전 한 시", "오전 두 시", "오전 세 시", "오전 네 시", "오전 다섯 시", "오전 여섯 시",
         "오전 일곱 시", "오전 여덟 시", "오전 아홉 시", "오전 열 시", "오전 열한 시",
         "정오", "오후 한 시", "오후 두 시", "오후 세 시", "오후 네 시", "오후 다섯 시", "오후 여섯 시",
         "오후 일곱 시", "오후 여덟 시", "오후 아홉 시", "오후 열 시", "오후 열한 시")
CONDITIONS = (("1", "원활"), ("2", "서행"), ("3", "정체"))

type Request = records.Request


@dataclass(slots=True)
class Observation:
    code: int
    celsius: float | None = None
    degrees: str = ""
    humidity: int | None = None
    sky: str = ""

    def public(self) -> dict[str, object]:
        name, lat, lon = POINTS[self.code]
        return dict(id=self.code, name=name, lat=lat, lon=lon, celsius=self.celsius, humidity=self.humidity, sky=self.sky)

    def local(self) -> str:
        parts = [self.sky] if self.sky else []
        parts.append(f"기온 {self.degrees}")
        if self.humidity is not None:
            parts.append(f"습도 {NUMBERS[self.humidity]} 퍼센트")
        return f"{POINTS[self.code][0]} 관측소입니다. {', '.join(parts)}입니다."


class Page:
    """A page of the weather service, for the hour of `at`."""

    def __init__(self, rng: random.Random, at: datetime):
        self.rng = rng
        self.at = at
        self.columns = list(COLUMNS)
        self.headings = [f"<strong>기상실황표</strong>{at:%Y.%m.%d.%H}:00"]
        self.stations = rng.sample(sorted(POINTS), rng.choice((60, 90, len(POINTS), len(POINTS))))
        self.tables = 1
        self.header = "table_header2"
        self.first_cell = lambda station: self.name(station, POINTS[station][0])
        self.excluded: set[int] = set()
        self.repeated: int | None = None
        self.rejected = False

    def name(self, station: int, name: str, *, time: str | None = None, page: str = TABLE, again: str = "") -> str:
        at = self.at
        stamp = self.rng.choice((f"{at:%Y.%m.%d.%H}:00", f"{at.year}.{at.month}.{at.day}.{at.hour}:00"))
        query = f"tm={time or stamp}&type=t99&mode=0&reg=100&auto_man=m&stn={station}{again}"
        link = f"{self.rng.choice(LINK_BASES)}{page}?{query}"
        return f'<a href="{html.escape(link) if self.rng.random() < 0.5 else link}">{name}</a>'

    def cell(self, column: str, seed: Observation) -> str:
        rng = self.rng
        match column:
            case "현재 기온":
                choice = rng.choice(WARMTHS if rng.random() < 0.95 else NO_WARMTH)
                # A repeated observation has two usable measurements.
                raw, seed.celsius, seed.degrees = WARMTHS[0] if seed.code == self.repeated else choice
                return raw
            case "습도 %":
                if rng.random() < 0.95:
                    seed.humidity = rng.randint(0, 100)
                    return str(seed.humidity)
                return rng.choice(("", "101", "4.5", "-"))
            case "현재 일기":
                raw, seed.sky = rng.choice(SKIES)
                return raw
            case "풍속":
                return "<script>writeWindSpeed('3.0', false, '', '', 1);</script>"
            case _:
                return rng.choice(("", "10.5", "3"))

    def row(self, seed: Observation) -> str:
        pad = self.rng.choice(("", " ", "\n\t\t", "&nbsp;"))
        cells = [self.first_cell(seed.code), *(self.cell(column, seed) for column in self.columns[1:])]
        return "<tr>" + "".join(f"<td>{pad}{cell}{pad}</td>" for cell in cells) + "</tr>\n"

    def draw(self) -> tuple[str, dict[int, Observation]]:
        seeds = [Observation(code) for code in self.stations]
        head = "".join(f'<th scope="col">\n\t{name}\n</th>' for name in self.columns)
        rows = "".join(self.row(seed) for seed in seeds)
        headings = "".join(f'<div class="wide cmp-table-topinfo">{heading}</div>\n' for heading in self.headings)
        table = (f'<table class="table-col" id="weather_table">\n<caption>도시별 기상실황표</caption>\n<thead>'
                 f'<tr id="table_header1"><th colspan="{len(self.columns)}">날씨</th></tr>'
                 f'<tr id="{self.header}">{head}</tr></thead>\n<tbody>{rows}</tbody></table>\n')
        other = f'<table id="weather_table2"><tr><td><a href="{TABLE}">지난 표</a></td></tr></table>'
        text = (f"<!DOCTYPE html>\n<html lang=\"ko\"><head><title>도시별 관측</title></head><body>{headings}"
                f"{table * self.tables}{other}<script>$('#weather_table').tablesorter();</script></body></html>")
        return text, {s.code: s for s in seeds if s.code not in self.excluded and s.celsius is not None}

    def text(self) -> str:
        return self.draw()[0]


def january(time: str, *, ending: str = "</table>") -> tuple[float, str]:
    # All stations report in this edition. Only the link time varies.
    stamp = datetime(2027, 1, 2, 9, tzinfo=KST).timestamp()
    header = '<div class="cmp-table-topinfo">기상실황표 2027.01.02.09:00</div>'
    columns = '<table id="weather_table"><tr id="table_header2"><th>이름</th><th>현재기온</th><th>습도%</th><th>현재일기</th></tr>'
    rows = "".join(f'<tr><td><a href="{TABLE}?tm={time}&amp;stn={code}">{name}</a></td>'
                   '<td>-0.3</td><td>51</td><td>흐림</td></tr>' for code, (name, _, _) in POINTS.items())
    return stamp, header + columns + rows + ending


def without_an_area(page: Page) -> None:
    gone = page.rng.choice(AREAS)
    page.stations = [station for station in page.stations if station not in gone]


def few_elsewhere(page: Page) -> None:
    """The closing names two places outside the areas, when there are two."""
    areas = [station for area in AREAS for station in area]
    others = page.rng.sample([station for station in page.stations if station not in areas], page.rng.randint(0, 3))
    page.stations = areas + others


def other_names(page: Page, change: Callable[[int, str], str], *, usable: bool = False) -> None:
    odd = set(page.rng.sample(page.stations, 12))
    if not usable:
        page.excluded.update(odd)
    good = page.first_cell
    page.first_cell = lambda station: change(station, POINTS[station][0]) if station in odd else good(station)


def repeat_station(page: Page) -> None:
    page.repeated = page.rng.choice(page.stations)
    page.stations.append(page.repeated)


def reject(change: Callable[[Page], None]) -> Callable[[Page], None]:
    """This fault invalidates the entire bulletin, even if all areas remain."""
    def apply(page: Page) -> None:
        page.rejected = True
        change(page)
    return apply


SPOILED: tuple[Callable[[Page], None], ...] = (
    without_an_area,
    few_elsewhere,
    few_elsewhere,
    reject(lambda page: page.columns.remove(page.rng.choice(("이름", "현재 일기", "현재 기온", "습도 %")))),
    reject(lambda page: page.columns.append(page.rng.choice(("현재 일기", "현재 기온", "습도 %")))),
    reject(lambda page: page.headings.append(page.headings[0])),
    reject(lambda page: page.headings.clear()),
    lambda page: page.headings.insert(0, "최근 자료"),
    reject(lambda page: page.headings.__setitem__(0, page.headings[0].replace(":00", page.rng.choice((":30", "", ":00 발표"))))),
    reject(lambda page: page.headings.__setitem__(0, "기상실황표2026.02.30.09:00")),
    reject(lambda page: setattr(page, "tables", page.rng.choice((0, 2)))),
    reject(lambda page: setattr(page, "header", "table_header3")),
    reject(repeat_station),
    lambda page: other_names(page, lambda station, name: page.name(station, name + "시")),
    lambda page: other_names(page, lambda station, name: page.name(1000 + station, name)),
    lambda page: other_names(page, lambda station, name: page.name(7, name)),
    lambda page: other_names(page, lambda station, name: page.name(station, name, time="2025.01.01.09:00")),
    lambda page: other_names(page, lambda station, name: page.name(station, name, page="city-obs.php")),
    lambda page: other_names(page, lambda station, name: page.name(station, name, again="&stn=108")),
    lambda page: other_names(page, lambda station, name: name),
    lambda page: other_names(page, lambda station, name: '<a href="#top"></a>' + page.name(station, name), usable=True),
    lambda page: other_names(page, lambda station, name: page.name(station, name) + '<a href="#top"></a>'),
    lambda page: other_names(page, lambda station, name: page.name(station, name) + "</td><td>"),
)


def bulletin(at: datetime, readings: dict[int, Observation], instants: list[int]) -> dict[str, object]:
    """Rank the seeded measurements by round and area, independently of row order."""
    slots = sorted((rank, region, code) for region, area in enumerate(AREAS)
                   for rank, code in enumerate(n for n in area if n in readings))
    representatives = [code for rank, _, code in slots if rank == 0]
    if len(representatives) != len(AREAS):
        return {"refused": True}

    def sentence(codes: tuple[int, ...]) -> str:
        return ", ".join(f"{POINTS[n][0]} {readings[n].degrees}" for n in codes) + "입니다."

    stamp = int(at.timestamp())
    national = [f"전국 날씨입니다. 기상청 {HOURS[at.hour]} 관측입니다."]
    national.extend(sentence(pair) for pair in batched(representatives, 2))
    local = [code for _, _, code in slots]
    elsewhere = deque(sorted(readings.keys() - set(local)))
    elsewhere.rotate(-(stamp // 3600))
    local.extend(elsewhere)
    closing = "기상청 관측 지점에 따라 같은 도시 안에서도 기온은 다를 수 있습니다."
    if len(elsewhere) >= 2:
        temperatures = [(readings[code].celsius, code) for code in elsewhere]
        closing = "이어서 " + sentence((min(temperatures)[1], max(temperatures)[1]))
    return {"ok": {"observed": stamp, "expires": stamp + VALID_FOR,
                   "holds": [0 <= when - stamp < VALID_FOR for when in instants],
                   "readings": [seed.public() for seed in readings.values()],
                   "national": " ".join(national), "closing": closing,
                   "local": [[code, readings[code].local()] for code in local]}}


def weather(rng: random.Random) -> tuple[Request, dict[str, object]]:
    at = datetime(2026, rng.randint(1, 12), rng.randint(1, 28), rng.randint(0, 23), tzinfo=KST)
    page = Page(rng, at)
    if rng.random() < 0.5:
        rng.choice(SPOILED)(page)
    measured = int(at.timestamp())
    current = (0.0, 1200.25, 3000.5, VALID_FOR - 0.25)
    outside = (-0.25, -3600.0, float(VALID_FOR), 90000.0)
    late = rng.choice(current if rng.random() < 0.9 else outside)
    instants = [measured + second for second in (-1, 0, VALID_FOR - 1, VALID_FOR, rng.randint(-5000, 9000))]
    text, readings = page.draw()
    expected = {"refused": True} if page.rejected or not 0 <= late < VALID_FOR else bulletin(at, readings, instants)
    return ["weather", text, measured + late, instants], expected


def measure(rng: random.Random, number: int) -> tuple[dict[str, str], int, str, str]:
    decimal, digit, integer = rng.randint(1, 99), rng.randint(0, 9), rng.randint(1, 99)
    shown, whole, tenth = rng.choice(((f"{decimal}.{digit}", decimal, digit), (str(integer), integer, 0)))
    code, condition = rng.choice(CONDITIONS)
    speed = NUMBERS[whole] + (f" 점 {NUMBERS[tenth]}" if tenth else "")
    fields = {f"val{number}": shown, f"trfClsCd{number}": code}
    return fields, whole * 10 + tenth, f"시속 {speed} 킬로미터", condition


def speed(rng: random.Random, number: int) -> dict[str, str]:
    return measure(rng, number)[0]


@dataclass(frozen=True)
class Roads:
    body: str
    date: str
    age: str
    now: float
    report: dict[str, object] | None
    age_ok: bool = True  # The HTTP server can also omit Age, which means zero.

    def case(self) -> tuple[Request, dict[str, object]]:
        expected = {"ok": self.report} if self.report is not None and self.age_ok else {"refused": True}
        return ["traffic", self.body, self.date, self.age, self.now], expected


def roads(rng: random.Random) -> Roads:
    at = datetime(2026, 12, rng.randint(1, 31), rng.choice((0, 9, 12, rng.randint(0, 23))),
                  rng.choice((0, rng.randint(0, 59))), rng.randint(0, 59), tzinfo=KST)
    now = at.timestamp() + rng.choice((0.0, 0.25, 0.75))
    edges = (-AHEAD - 2, -AHEAD - 1, -AHEAD, BEHIND, BEHIND, BEHIND + 1, 4000)
    sent = at.timestamp() - rng.choice((0, 5, BEHIND - 1) if rng.random() < 0.8 else edges)
    date = format_datetime(datetime.fromtimestamp(sent, tz=UTC), usegmt=True)
    first, city, across, city_flow = measure(rng, 1)
    second, centre, inside, centre_flow = measure(rng, 2)
    hour = HOURS[at.hour]
    if at.minute:
        hour = {0: "밤 열두 시", 12: "낮 열두 시"}.get(at.hour, hour) + f" {NUMBERS[at.minute]} 분"
    intro = f"{hour}에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다."
    speeds = (f"서울 전체는 {across}, 도심은 {inside}입니다. 두 곳 모두 {city_flow}입니다." if city_flow == centre_flow
              else f"서울 전체는 {across}로 {city_flow}입니다. 도심 구간은 {inside}로 {centre_flow}입니다.")
    report = {"checked": now, "city": city, "centre": centre, "words": f"{intro} {speeds}"}
    if not -AHEAD <= now - sent <= BEHIND:
        report = None
    row: dict[str, object] = first | second
    answer: object = {"rows": [row], "note": None}
    age, age_ok = rng.choice((("0", True), ("0", True), ("7", MAX_AGE >= 7), (str(MAX_AGE), True)))
    if rng.random() < 0.4:
        match rng.randrange(8):
            case 0:
                report = None
                row.update(rng.choice(({"val1": "0.0"}, {"val2": "0"}, {"val2": "100"}, {"val1": 25.3}, {"val2": ""}, {"val1": "2.55"},
                                       {"trfClsCd1": "4"}, {"trfClsCd2": 1}, {"val2": "-3.0"})))
            case 1:
                report = None
                del row[rng.choice(sorted(row))]
            case 2:
                report = None
                answer = rng.choice(({"rows": []}, {"rows": [row, row]}, {"rows": row}, [row], {"row": [row]}, None))
            case 3:
                age, age_ok = rng.choice(((str(MAX_AGE + 1), False), ("", False), ("-1", False), ("1.5", False),
                                          (f"{MAX_AGE:04}", False), (f"{MAX_AGE:03}", True)))
            case 4:
                report = None
                date = rng.choice(("", "yesterday", date.replace("GMT", "KST"), "Fri, 32 Dec 2026 00:31:23 GMT", "Fri, 25 Dez 2026 00:31:23 GMT"))
            case 5:
                return Roads('{"rows": [], ' + json.dumps(answer)[1:], date, age, now, None)
            case 6:
                return Roads(json.dumps(answer)[:-rng.randint(1, 9)], date, age, now, None)
            case _:
                row["measured"] = {"at": "09:30"}
    return Roads(json.dumps(answer), date, age, now, report, age_ok)


def road_limits() -> list[Roads]:
    """Vary one property at a time, including fractions on both sides of the HTTP second."""
    stamp = datetime(2026, 12, 15, 9, 7, 30, tzinfo=KST).timestamp()
    row = {"val1": "9.5", "val2": "32.0", "trfClsCd1": "3", "trfClsCd2": "1"}
    text = json.dumps({"rows": [row], "note": PRIVATE_NOTE}, ensure_ascii=False)
    full = text + " " * (TRAFFIC_BYTES - len(text.encode()))
    words = ("오전 아홉 시 칠 분에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다. "
             "서울 전체는 시속 구 점 오 킬로미터로 정체입니다. 도심 구간은 시속 삼십이 킬로미터로 원활입니다.")
    cases = []
    for offset, delta, age, body, accepted in (
        (-AHEAD, -0.25, "0", text, False), (-AHEAD, 0, "0", text, True), (-AHEAD, 0.25, "0", text, True),
        (BEHIND, -0.25, "0", text, True), (BEHIND, 0, "0", text, True), (BEHIND, 0.25, "0", text, False),
        (0, 0, str(MAX_AGE + 1), text, False), (0, 0, f"{MAX_AGE:04}", text, False),
        (0, 0, "0", full + " ", False), (0, 0, f"{MAX_AGE:03}", full, True),
    ):
        date = format_datetime(datetime.fromtimestamp(stamp - offset, tz=UTC), usegmt=True)
        report = {"checked": stamp + delta, "city": 95, "centre": 320, "words": words}
        cases.append(Roads(body, date, age, stamp + delta, report if accepted else None))
    return cases


def channels(rng: random.Random) -> list[object]:
    names: list[object] = rng.choices(("main", "pop-1", "night-2", "reading"), k=rng.randint(0, 5))
    if rng.random() < 0.15:
        names.append(rng.choice(("No Slug", "", "a--b", None, 7, "x" * 65)))
    return names


def settings(rng: random.Random, folder: Path, index: int) -> list[Request]:
    weather_file: dict[str, object] = {"version": 1, "channels": channels(rng)}
    traffic_file: dict[str, object] = {"version": 1, "source": "seoul_topis", "channels": channels(rng),
                                       "interval_minutes": rng.choice((5, 30, 1440))}
    asked: list[Request] = []
    for name, document in (("weather", weather_file), ("traffic", traffic_file)):
        home = folder / f"{index}-{name}"
        home.mkdir(mode=0o700)
        path = home / f"{name}.json"
        if rng.random() < 0.4:
            document.update(rng.choice(({"version": 2}, {"version": True}, {"version": 1.0}, {"channels": "main"},
                                        {"note": ""}, {"source": "topis"}, {"interval_minutes": 4},
                                        {"interval_minutes": 1441}, {"interval_minutes": 30.0})))
        if rng.random() < 0.1:
            del document[rng.choice(sorted(document))]
        if rng.random() < 0.95:
            path.write_text(json.dumps(document) if rng.random() < 0.95 else json.dumps([document]), encoding="utf-8")
            path.chmod(0o600 if rng.random() < 0.95 else 0o666)
        asked.append(["weather channels" if name == "weather" else "traffic plan", str(path)])
    return asked


def answer(request: Request) -> dict[str, object]:
    """What the Python station makes of it."""
    try:
        match request:
            case ["weather channels", str() as path]:
                return {"ok": sorted(weather_desk.enabled_channels(Path(path).parent))}
            case ["traffic plan", str() as path]:
                plan = traffic.read_plan(Path(path).parent)
                return {"ok": [sorted(plan.channels), plan.interval] if plan else None}
            case _:
                raise AssertionError(f"not a request: {request}")
    except (ValueError, TypeError) as error:
        return {"refused": str(error)}


def frame(*fields: object) -> bytes:
    return json.dumps(fields, ensure_ascii=False, allow_nan=False).encode("utf-8")


def worker_answer(expected: dict[str, object]) -> dict[str, object]:
    """The worker reads one observation. Only the store checks later instants."""
    match expected:
        case {"refused": _}:
            return {"refused": True}
        case {"ok": {"observed": int() as stamp, "holds": _, **report}}:
            return {"ok": {**report, "observed": stamp, "source": URL,
                           "hour": HOURS[datetime.fromtimestamp(stamp, KST).hour], "batch_size": len(AREAS)}}
        case {"ok": {"checked": float() as checked} as report}:
            local = datetime.fromtimestamp(checked, KST)
            return {"ok": {**report, "source": TRAFFIC["source"], "expires": checked + TRAFFIC["valid_seconds"],
                           "title": f"서울 교통 · 서울시 교통정보센터 {local:%H:%M} 확인"}}
        case _:
            raise AssertionError("Missing seeded observation")


def january_answer() -> dict[str, object]:
    readings = {code: Observation(code, -0.3, "영하 영 점 삼 도", 51, "흐림") for code in POINTS}
    return worker_answer(bulletin(datetime(2027, 1, 2, 9, tzinfo=KST), readings, []))


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ReportsInOcaml(unittest.TestCase):
    def worker(self, frames: list[bytes], *, program: str = "radio-weather", private: str | None = None) -> list[dict]:
        result = run_fed(["masc-addon-worker", program], b"\n".join(frames) + b"\n",
                         timeout=records.ANSWER_SECONDS)
        self.assertEqual(result.returncode, 0)
        if private is not None:
            self.assertFalse(any(private.encode() in data for data in (result.stdout, result.stderr)),
                             "The worker echoed private source text")
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), len(frames))
        replies = []
        for index, line in enumerate(lines):
            reply = json.loads(line.decode("utf-8"))
            if private is not None:
                self.assertFalse(private in json.dumps(reply, ensure_ascii=False), "A reply exposed source text")
            match reply:
                case {"ok": dict() as report} if len(reply) == 1:
                    for key in (("city", "centre") if program == "radio-traffic" else ("observed", "expires", "batch_size")):
                        self.assertIs(type(report[key]), int, key)
                    if program == "radio-traffic":
                        for key in ("checked", "expires"):
                            self.assertIs(type(report[key]), float, key)
                case {"refused": str() as reason} if len(reply) == 1 and reason.strip():
                    pass
                case _:
                    self.fail(f"Invalid {program} reply at line {index + 1}")
            replies.append(reply)
        return replies

    def test_the_same_pages_become_the_same_words(self) -> None:
        rng = random.Random(64_000)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder).resolve()
            pages = [weather(rng) for _ in range(PAGES)]
            limits = road_limits()
            traffic_cases = [roads(rng).case() for _ in range(ANSWERS)] + [sample.case() for sample in limits]
            cases = pages + traffic_cases + [(q, answer(q)) for i in range(SETTINGS) for q in settings(rng, home, i)]
            requests = [request for request, _ in cases]
            weather_frames = [(frame("observe", now, page), wanted) for (_, page, now, _), wanted in pages]
            traffic_frames = [(frame("observe", now, body, date, age), wanted)
                              for (_, body, date, age, now), wanted in traffic_cases]
            # A malformed line must neither reveal the note nor consume the next valid request.
            sample = next(item for item in limits if item.report is not None)
            fields = (sample.body, sample.date, sample.age)
            good = frame("observe", sample.now, *fields)
            bad = (good[:-1], frame("observe", True, *fields), frame("observe", sample.now, *fields, PRIVATE_NOTE),
                   good.replace(PRIVATE_NOTE.encode(), b"\xff" + PRIVATE_NOTE.encode()))
            traffic_frames.extend((line, {"refused": True}) for line in bad)
            traffic_frames.append((good, {"ok": sample.report}))
            for program, frames in (("radio-weather", weather_frames), ("radio-traffic", traffic_frames)):
                replies = self.worker([line for line, _ in frames], program=program,
                                      private=PRIVATE_NOTE if program == "radio-traffic" else None)
                for index, ((_, wanted), actual) in enumerate(zip(frames, replies, strict=True)):
                    with self.subTest(program=program, index=index):
                        self.assertEqual(records.comparable(actual), worker_answer(wanted))
            for index, ((request, wanted), said) in enumerate(zip(cases, records.ask(home, requests), strict=True)):
                done[f"{request[0]}: {'refused' if 'refused' in wanted else 'taken'}"] += 1
                with self.subTest(program=records.PROGRAM, operation=request[0], index=index):
                    self.assertEqual(records.comparable(said), records.comparable(wanted))
        for operation in ("weather", "traffic", "weather channels", "traffic plan"):
            for outcome in ("taken", "refused"):
                self.assertGreater(done[f"{operation}: {outcome}"], 40, done)

    def test_row_dates_identify_the_heading_and_only_the_selected_table_must_close(self) -> None:
        cases = [january(f"2027.{month}.{day}.{hour}:00")
                 for month in ("1", "01") for day in ("2", "02") for hour in ("9", "09")]
        cases.append(january("2027.1.2.9:00", ending='</table><table id="another">'))
        bad = [january(value) for value in ("2027.001.2.9:00", "2027.1.002.9:00", "2027.1.2.009:00",
                                           "2027.1.2.9:01", "2027.1.3.9:00", "2027.2.2.9:00", "2026.1.2.9:00")]
        bad.extend(january("2027.1.2.9:00", ending=tail)
                   for tail in ("", "<!-- </table> -->", '<script>const end = "</table>";</script>'))
        replies = self.worker([frame("observe", stamp, text) for stamp, text in cases + bad])
        expected = january_answer()
        for index, result in enumerate(replies):
            with self.subTest(case=index):
                if index < len(cases):
                    self.assertEqual(result, expected)
                    self.assertEqual({row["id"] for row in result["ok"]["readings"]}, set(POINTS))
                else:
                    self.assertEqual(set(result), {"refused"})

    def test_bad_frames_are_private_and_do_not_consume_the_next_observation(self) -> None:
        at = datetime(2026, 12, 15, 12, tzinfo=KST)
        stamp = int(at.timestamp())
        page = Page(random.Random(64_001), at)
        cells = {"현재 기온": "-0.3", "습도 %": "51", "현재 일기": "구름조금"}
        page.columns = ["이름", *cells]
        page.stations = [251, 184, 159, 156, 133, 105, 108]
        page.cell = lambda column, seed: cells[column]
        private = "resident-note-must-stay-private"
        prefix = page.text() + "<!--" + private
        valid = prefix + "-->"
        # Count UTF-8 bytes of the page, independently of the JSON framing.
        count, tail = divmod(PAGE_BYTES - len(valid.encode()), len("가".encode()))
        padded = prefix + "가" * count + "." * tail
        good = frame("observe", stamp, valid)
        gap = PAGE_BYTES - len(valid.encode())
        left = "\r\n\t\f "
        spaced = left + valid + " " * (gap - len(left))
        self.assertEqual(len(spaced.encode()), PAGE_BYTES)
        page.first_cell = lambda code: page.name(code, POINTS[code][0], page="other-" + TABLE)
        bad = {
            "excess nesting": frame("observe", stamp, valid + "<div>" * 200_000),
            "formatting recovery": frame("observe", stamp, valid + "<p><b></p>" * 400),
            # A formatting element makes the parser buffer the subtree.
            # This input cannot rely on an early start-element signal.
            "buffered subtree": frame("observe", stamp, valid + "<b>note</b>" + "<div>" * 16_000),
            "different page with matching suffix": frame("observe", stamp, page.text()),
            "truncated": good[:-1],
            "unexpected field": frame("observe", stamp, valid, True),
            "boolean clock": frame("observe", True, valid),
            "negative clock": frame("observe", -1, valid),
            "infinite clock": b'["observe",1e999,' + json.dumps(valid).encode() + b']',
            "invalid UTF-8": good.replace(private.encode(), b"\xff" + private.encode()),
            "missing table": frame("observe", stamp, f"<p>{private}</p>"),
            "one byte over": frame("observe", stamp, padded + "x-->"),
            "one space over": frame("observe", stamp, spaced + " "),
            "second table past whitespace": frame("observe", stamp, valid + " " * 4096 +
                                                  '<table id="weather_table"></table>'),
        }
        exact = frame("observe", stamp + 0.25, padded + "-->")
        # Exercise normal tag and text parsing all the way to a different
        # observation at the end of the page, before returning to the noon feed.
        morning, table = january("2027.01.02.09:00")
        start = '<!DOCTYPE html><html lang="ko"><head><title>도시별 관측</title></head><body>'
        end = table + "</body></html>"
        paragraph = "<p class=a>text</p>"
        count, extra = divmod(PAGE_BYTES - len((start + end).encode()), len(paragraph.encode()))
        dense = start + paragraph * count + "x" * extra + end
        self.assertEqual(len(dense.encode()), 1024 * 1024)
        *refusals, full, boundary, tagged, over, recovered = self.worker(
            [*bad.values(), exact, frame("observe", stamp, spaced), frame("observe", morning, dense),
             frame("observe", morning, dense + " "), good], private=private)
        for name, refusal in zip(bad, refusals, strict=True):
            with self.subTest(frame=name):
                self.assertEqual(set(refusal), {"refused"})
        self.assertIn("ok", full)
        self.assertEqual(full, recovered)
        self.assertEqual(boundary, recovered)
        self.assertEqual(tagged, january_answer())
        self.assertEqual(set(over), {"refused"})
        # The limit counts parser diagnostics. Literal text in a comment
        # cannot use up that allowance or introduce a second table.
        harmless = valid + "<!--" + "<p><b></p>" * 400 + "-->"
        self.assertEqual(self.worker([frame("observe", stamp, harmless)]), [recovered])
        report = recovered["ok"]
        self.assertEqual((report["observed"], report["expires"], report["hour"]), (stamp, stamp + VALID_FOR, "정오"))
        self.assertEqual(report["readings"][0], {"id": 251, "name": "고창군", "lat": None, "lon": None,
                                                "celsius": -0.3, "humidity": 51, "sky": "구름 조금"})
        self.assertEqual([code for code, _ in report["local"]], [108, 105, 133, 156, 159, 184, 251])
        self.assertEqual(report["local"][-1], [251, "고창군 관측소입니다. 구름 조금, 기온 영하 영 점 삼 도, 습도 오십일 퍼센트입니다."])

    def test_bulletin_coverage_keeps_area_and_station_preference_order(self) -> None:
        shipped = RADIO / "weather-bulletin.toml"
        areas = [list(area) for area in AREAS]

        def document(groups, *, url=URL, seconds=VALID_FOR, **limits):
            return (f'source = "{url}"\nvalid_seconds = {seconds}\nareas = {json.dumps(groups)}\n'
                    + "".join(f"{key} = {limits.get(key, BULLETIN[key])}\n" for key in LIMITS))

        changed = [[189, 184], [119, 108, 112], [251]]
        other = "https://example.org/observations"
        valid = [(shipped.read_text(encoding="utf-8"), [URL, VALID_FOR, areas, 1024, 200, 3, 2048]),
                 (document(changed, url=other, seconds=900, max_page_kib=512, max_html_errors=0,
                           max_parse_cpu_seconds=2, max_parse_allocated_mib=128),
                  [other, 900, changed, 512, 0, 2, 128])]
        invalid = {
            "empty page budget": document(areas, max_page_kib=0),
            "negative error budget": document(areas, max_html_errors=-1),
            "missing CPU budget": document(areas, max_parse_cpu_seconds=0),
            "invalid allocation budget": document(areas, max_parse_allocated_mib="true"),
            "duplicate within area": document([[108, 108]]),
            "duplicate across areas": document([[108, 112], [119, 108]]),
            "no areas": document([]),
            "empty area": document([[108], []]),
            "unknown station": document([[999]]),
            "text station": document([["108"]]),
            "cleartext source": document(areas, url="http://example.org/observations"),
            "no observation page": document(areas, url="https://example.org/"),
            "zero lifetime": document(areas, seconds=0),
            "unknown key": document(areas) + "extra = true\n",
        }
        documents = [text for text, _ in valid] + list(invalid.values())
        with tempfile.TemporaryDirectory() as folder:
            replies = records.ask(Path(folder), [["weather coverage", text] for text in documents])
        for (_, wanted), reply in zip(valid, replies[:len(valid)], strict=True):
            self.assertEqual(reply, {"ok": wanted})
        for name, reply in zip(invalid, replies[len(valid):], strict=True):
            with self.subTest(document=name):
                self.assertEqual(set(reply), {"refused"})
                self.assertIsInstance(reply["refused"], str)
                self.assertTrue(reply["refused"].strip())


if __name__ == "__main__":
    unittest.main()
