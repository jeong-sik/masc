"""The OCaml station reads the weather and the traffic as the Python station does.

Each page of the weather service and each answer of the traffic centre is made
from a seed, in the shape in which they are published, and many are spoiled in
one place. radio-store-driver and the modules of addons/radio must both take it
or both refuse it, and for one that they take say the same words.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Callable
from datetime import UTC, datetime
from email.utils import format_datetime
import html
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_store_in_ocaml as records  # noqa: E402
import traffic  # noqa: E402
import weather_audio  # noqa: E402
import weather_desk  # noqa: E402
import weather_kma  # noqa: E402
from weather_points import POINTS  # noqa: E402

PAGES = 300
ANSWERS = 300
SETTINGS = 200
COLUMNS = ("이름", "현재 일기", "시정 km", "운량 1/10", "현재 기온", "이슬점 온도", "습도 %", "풍속")
SKIES = ("맑음", "구름조금", "구름많음", "흐림", "비", "눈 끝", "박무", "황사", "", "10", "우박", "약한 비", "강한 눈 연속적",
         "보통 진눈깨비 단속적", "약한 안개", "강한  비", "약한 소나기 가끔")
WARMTHS = ("-12.4", "-0.3", "-0.0", "0.0", "0.7", "7", "10.0", "19.5", "20.1", "31.8", "-7")
NO_WARMTH = ("", "-", "100.0", "1.25", "+3.0", "3,1", "영하")
CONDITIONS = tuple(traffic.CONDITIONS)

type Request = records.Request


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

    def name(self, station: int, name: str, *, time: str | None = None, page: str = "city-obs.do", again: str = "") -> str:
        hour = self.rng.choice((f"{self.at:%H}", str(self.at.hour)))
        query = f"tm={time or f'{self.at:%Y.%m.%d}.{hour}:00'}&type=t99&mode=0&reg=100&auto_man=m&stn={station}{again}"
        link = f"{self.rng.choice(('', '/w/weather/land/', 'https://www.weather.go.kr/w/'))}{page}?{query}"
        return f'<a href="{html.escape(link) if self.rng.random() < 0.5 else link}">{name}</a>'

    def cell(self, column: str) -> str:
        rng = self.rng
        match column.replace(" ", ""):
            case "현재기온":
                return rng.choice(WARMTHS if rng.random() < 0.95 else NO_WARMTH)
            case "습도%":
                return str(rng.randint(0, 100)) if rng.random() < 0.95 else rng.choice(("", "101", "4.5", "-"))
            case "현재일기":
                return rng.choice(SKIES)
            case "풍속":
                return "<script>writeWindSpeed('3.0', false, '', '', 1);</script>"
            case _:
                return rng.choice(("", "10.5", "3"))

    def row(self, station: int) -> str:
        pad = self.rng.choice(("", " ", "\n\t\t", "&nbsp;"))
        cells = [self.first_cell(station), *(self.cell(column) for column in self.columns[1:])]
        return "<tr>" + "".join(f"<td>{pad}{cell}{pad}</td>" for cell in cells) + "</tr>\n"

    def text(self) -> str:
        head = "".join(f'<th scope="col">\n\t{name}\n</th>' for name in self.columns)
        rows = "".join(self.row(station) for station in self.stations)
        headings = "".join(f'<div class="wide cmp-table-topinfo">{heading}</div>\n' for heading in self.headings)
        table = (f'<table class="table-col" id="weather_table">\n<caption>도시별 기상실황표</caption>\n<thead>'
                 f'<tr id="table_header1"><th colspan="{len(self.columns)}">날씨</th></tr>'
                 f'<tr id="{self.header}">{head}</tr></thead>\n<tbody>{rows}</tbody></table>\n')
        other = '<table id="weather_table2"><tr><td><a href="city-obs.do">지난 표</a></td></tr></table>'
        return (f"<!DOCTYPE html>\n<html lang=\"ko\"><head><title>도시별 관측</title></head><body>{headings}"
                f"{table * self.tables}{other}<script>$('#weather_table').tablesorter();</script></body></html>")


def without_an_area(page: Page) -> None:
    gone = page.rng.choice(weather_kma.AREAS)
    page.stations = [station for station in page.stations if station not in gone]


def few_elsewhere(page: Page) -> None:
    """The closing names two places outside the areas, when there are two."""
    areas = [station for area in weather_kma.AREAS for station in area]
    others = page.rng.sample([station for station in page.stations if station not in areas], page.rng.randint(0, 3))
    page.stations = areas + others


def other_names(page: Page, change: Callable[[int, str], str]) -> None:
    """Some rows are not of a place at this hour."""
    odd = set(page.rng.sample(page.stations, 12))
    good = page.first_cell
    page.first_cell = lambda station: change(station, POINTS[station][0]) if station in odd else good(station)


SPOILED: tuple[Callable[[Page], None], ...] = (
    without_an_area,
    few_elsewhere,
    few_elsewhere,
    lambda page: page.columns.remove(page.rng.choice(("이름", "현재 일기", "현재 기온", "습도 %"))),
    lambda page: page.columns.append(page.rng.choice(("현재 일기", "현재 기온", "습도 %"))),
    lambda page: page.headings.append(page.headings[0]),
    lambda page: page.headings.clear(),
    lambda page: page.headings.insert(0, "최근 자료"),
    lambda page: page.headings.__setitem__(0, page.headings[0].replace(":00", page.rng.choice((":30", "", ":00 발표")))),
    lambda page: page.headings.__setitem__(0, "기상실황표2026.02.30.09:00"),
    lambda page: setattr(page, "tables", page.rng.choice((0, 2))),
    lambda page: setattr(page, "header", "table_header3"),
    lambda page: page.stations.append(page.rng.choice(page.stations)),
    lambda page: other_names(page, lambda station, name: page.name(station, name + "시")),
    lambda page: other_names(page, lambda station, name: page.name(1000 + station, name)),
    lambda page: other_names(page, lambda station, name: page.name(7, name)),
    lambda page: other_names(page, lambda station, name: page.name(station, name, time="2026.01.01.09:00")),
    lambda page: other_names(page, lambda station, name: page.name(station, name, page="city-obs.php")),
    lambda page: other_names(page, lambda station, name: page.name(station, name, again="&stn=108")),
    lambda page: other_names(page, lambda station, name: name),
    lambda page: other_names(page, lambda station, name: '<a href="#top"></a>' + page.name(station, name)),
    lambda page: other_names(page, lambda station, name: page.name(station, name) + '<a href="#top"></a>'),
    lambda page: other_names(page, lambda station, name: page.name(station, name) + "</td><td>"),
)


def weather(rng: random.Random) -> Request:
    at = datetime(2026, rng.randint(1, 12), rng.randint(1, 28), rng.randint(0, 23), tzinfo=weather_kma.KST)
    page = Page(rng, at)
    if rng.random() < 0.5:
        rng.choice(SPOILED)(page)
    measured = int(at.timestamp())
    late = rng.choice((0.0, 1200.25, 3000.5, 4499.75)) if rng.random() < 0.9 else rng.choice((-0.25, -3600.0, 4500.0, 90000.0))
    instants = [measured + second for second in (-1, 0, 4499, 4500, rng.randint(-5000, 9000))]
    return ["weather", page.text(), measured + late, instants]


def speed(rng: random.Random, number: int) -> dict[str, object]:
    shown = rng.choice((f"{rng.randint(1, 99)}.{rng.randint(0, 9)}", str(rng.randint(1, 99))))
    return {f"val{number}": shown, f"trfClsCd{number}": rng.choice(CONDITIONS)}


def roads(rng: random.Random) -> Request:
    now = datetime(2026, 12, rng.randint(1, 31), rng.choice((0, 9, 12, rng.randint(0, 23))),
                   rng.choice((0, rng.randint(0, 59))), rng.randint(0, 59), tzinfo=weather_kma.KST).timestamp()
    now += rng.choice((0.0, 0.25, 0.75))
    off = rng.choice((0, 5, 59)) if rng.random() < 0.8 else rng.choice((-12, -11, -10, 60, 60, 61, 4000))
    date = format_datetime(datetime.fromtimestamp(int(now) - off, tz=UTC), usegmt=True)
    row = speed(rng, 1) | speed(rng, 2)
    answer: object = {"rows": [row], "note": None}
    age = rng.choice(("0", "0", "7", "60"))
    if rng.random() < 0.4:
        match rng.randrange(8):
            case 0:
                row.update(rng.choice(({"val1": "0.0"}, {"val2": "0"}, {"val2": "100"}, {"val1": 25.3}, {"val2": ""}, {"val1": "2.55"},
                                       {"trfClsCd1": "4"}, {"trfClsCd2": 1}, {"val2": "-3.0"})))
            case 1:
                del row[rng.choice(sorted(row))]
            case 2:
                answer = rng.choice(({"rows": []}, {"rows": [row, row]}, {"rows": row}, [row], {"row": [row]}, None))
            case 3:
                age = rng.choice(("61", "", "-1", "1.5", "0060", "060"))
            case 4:
                date = rng.choice(("", "yesterday", date.replace("GMT", "KST"), "Fri, 32 Dec 2026 00:31:23 GMT", "Fri, 25 Dez 2026 00:31:23 GMT"))
            case 5:
                return ["traffic", '{"rows": [], ' + json.dumps(answer)[1:], date, age, now]
            case 6:
                return ["traffic", json.dumps(answer)[:-rng.randint(1, 9)], date, age, now]
            case _:
                row["measured"] = {"at": "09:30"}
    return ["traffic", json.dumps(answer, ensure_ascii=False), date, age, now]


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
            case ["weather", str() as page, float() as now, list() as instants]:
                report = weather_kma.parse_observations(page.encode(), now)
                local = [[code, words] for code, words in weather_audio._jobs(report).items() if code]
                return {"ok": {"observed": report.observed, "expires": report.expires,
                               "holds": [report.observed <= at < report.expires for at in instants],
                               "readings": [reading.public() for reading in report.readings.values()],
                               "national": report.national(), "closing": report.closing(), "local": local}}
            case ["traffic", str() as body, str() as date, str() as age, float() as now]:
                report = traffic.parse(body.encode(), date, age, now)
                return {"ok": {"checked": report.checked, "city": report.city.tenths, "centre": report.centre.tenths,
                               "words": report.words()}}
            case ["weather channels", str() as path]:
                return {"ok": sorted(weather_desk.enabled_channels(Path(path).parent))}
            case ["traffic plan", str() as path]:
                plan = traffic.read_plan(Path(path).parent)
                return {"ok": [sorted(plan.channels), plan.interval] if plan else None}
            case _:
                raise AssertionError(f"not a request: {request}")
    except (ValueError, TypeError) as error:
        return {"refused": str(error)}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ReportsInOcaml(unittest.TestCase):
    def test_the_same_pages_become_the_same_words(self) -> None:
        rng = random.Random(64_000)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder).resolve()
            requests = [weather(rng) for _ in range(PAGES)] + [roads(rng) for _ in range(ANSWERS)]
            for index in range(SETTINGS):
                requests += settings(rng, home, index)
            for request, said in zip(requests, records.ask(home, requests), strict=True):
                wanted = answer(request)
                done[f"{request[0]}: {'refused' if 'refused' in wanted else 'taken'}"] += 1
                with self.subTest(request=request, wanted=wanted):
                    self.assertEqual(records.comparable(said), records.comparable(wanted))
        self.assertGreater(min(done.values()), 40, done)


if __name__ == "__main__":
    unittest.main()
