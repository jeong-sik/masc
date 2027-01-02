"""The OCaml station reads the weather and the traffic as the Python station does.

Each page of the weather service and each answer of the traffic centre is made
from a seed, in the shape in which they are published, and many are spoiled in
one place. The store driver and the weather worker must agree with the Python
station on which pages to accept and what to say about them.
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
from fed_program import run_fed  # noqa: E402
from weather_kma import POINTS  # noqa: E402

PAGES = 300
ANSWERS = 300
SETTINGS = 200
PAGE_BYTES = 1_048_576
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
        at = self.at
        stamp = self.rng.choice((f"{at:%Y.%m.%d.%H}:00", f"{at.year}.{at.month}.{at.day}.{at.hour}:00"))
        query = f"tm={time or stamp}&type=t99&mode=0&reg=100&auto_man=m&stn={station}{again}"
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


def january(time: str, *, ending: str = "</table>") -> tuple[float, str]:
    # All stations report in this edition. Only the link time varies.
    stamp = datetime(2027, 1, 2, 9, tzinfo=weather_kma.KST).timestamp()
    header = '<div class="cmp-table-topinfo">기상실황표 2027.01.02.09:00</div>'
    columns = '<table id="weather_table"><tr id="table_header2"><th>이름</th><th>현재기온</th><th>습도%</th><th>현재일기</th></tr>'
    rows = "".join(f'<tr><td><a href="city-obs.do?tm={time}&amp;stn={code}">{name}</a></td>'
                   '<td>-0.3</td><td>51</td><td>흐림</td></tr>' for code, (name, _, _) in POINTS.items())
    return stamp, header + columns + rows + ending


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


def frame(*fields: object) -> bytes:
    return json.dumps(fields, ensure_ascii=False, allow_nan=False).encode("utf-8")


def worker_answer(expected: dict[str, object]) -> dict[str, object]:
    """The worker reads one observation. Only the store checks later instants."""
    match expected:
        case {"refused": _}:
            return {"refused": True}
        case {"ok": {"observed": int() as stamp, "holds": _, **report}}:
            return {"ok": {**report, "observed": stamp, "source": weather_kma.URL,
                           "hour": weather_kma.clock_word(stamp), "batch_size": len(weather_kma.AREAS)}}
        case _:
            raise AssertionError("Missing Python observation")


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ReportsInOcaml(unittest.TestCase):
    def worker(self, frames: list[bytes], *, private: str | None = None) -> list[dict]:
        result = run_fed(["masc-addon-worker", "radio-weather"], b"\n".join(frames) + b"\n",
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
                    for key in ("observed", "expires", "batch_size"):
                        self.assertIs(type(report[key]), int, key)
                case {"refused": str() as reason} if len(reply) == 1 and reason.strip():
                    pass
                case _:
                    self.fail(f"Invalid radio-weather reply at line {index + 1}")
            replies.append(reply)
        return replies

    def test_the_same_pages_become_the_same_words(self) -> None:
        rng = random.Random(64_000)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder).resolve()
            pages = [weather(rng) for _ in range(PAGES)]
            requests = pages + [roads(rng) for _ in range(ANSWERS)]
            for index in range(SETTINGS):
                requests += settings(rng, home, index)
            bulletins = iter(self.worker([frame("observe", now, page) for _, page, now, _ in pages]))
            for index, (request, said) in enumerate(zip(requests, records.ask(home, requests), strict=True)):
                wanted = answer(request)
                done[f"{request[0]}: {'refused' if 'refused' in wanted else 'taken'}"] += 1
                with self.subTest(program=records.PROGRAM, operation=request[0], index=index):
                    self.assertEqual(records.comparable(said), records.comparable(wanted))
                if request[0] == "weather":
                    with self.subTest(program="radio-weather", index=index):
                        self.assertEqual(records.comparable(next(bulletins)), worker_answer(wanted))
        self.assertGreater(min(done.values()), 40, done)

    def test_row_dates_identify_the_heading_and_only_the_selected_table_must_close(self) -> None:
        cases = [january(f"2027.{month}.{day}.{hour}:00")
                 for month in ("1", "01") for day in ("2", "02") for hour in ("9", "09")]
        cases.append(january("2027.1.2.9:00", ending='</table><table id="another">'))
        bad = [january(value) for value in ("2027.001.2.9:00", "2027.1.002.9:00", "2027.1.2.009:00",
                                           "2027.1.2.9:01", "2027.1.3.9:00", "2027.2.2.9:00", "2026.1.2.9:00")]
        bad.extend(january("2027.1.2.9:00", ending=tail)
                   for tail in ("", "<!-- </table> -->", '<script>const end = "</table>";</script>'))
        replies = self.worker([frame("observe", stamp, text) for stamp, text in cases + bad])
        for index, ((stamp, text), result) in enumerate(zip(cases + bad, replies, strict=True)):
            with self.subTest(case=index):
                expected = worker_answer(answer(["weather", text, stamp, []]))
                self.assertEqual(records.comparable(result), expected)
                if index < len(cases):
                    self.assertEqual({row["id"] for row in result["ok"]["readings"]}, set(POINTS))
                else:
                    self.assertEqual(set(result), {"refused"})

    def test_bad_frames_are_private_and_do_not_consume_the_next_observation(self) -> None:
        at = datetime(2026, 12, 15, 12, tzinfo=weather_kma.KST)
        stamp = int(at.timestamp())
        page = Page(random.Random(64_001), at)
        cells = {"현재 기온": "-0.3", "습도 %": "51", "현재 일기": "구름조금"}
        page.columns = ["이름", *cells]
        page.stations = [251, 184, 159, 156, 133, 105, 108]
        page.cell = cells.__getitem__
        private = "resident-note-must-stay-private"
        prefix = page.text() + "<!--" + private
        valid = prefix + "-->"
        # Count UTF-8 bytes of the page, independently of the JSON framing.
        count, tail = divmod(PAGE_BYTES - len(valid.encode()), len("가".encode()))
        padded = prefix + "가" * count + "." * tail
        good = frame("observe", stamp, valid)
        page.first_cell = lambda code: page.name(code, POINTS[code][0], page="other-city-obs.do")
        bad = {
            "excess nesting": frame("observe", stamp, valid + "<div>" * 200_000),
            "different page with matching suffix": frame("observe", stamp, page.text()),
            "truncated": good[:-1],
            "unexpected field": frame("observe", stamp, valid, True),
            "boolean clock": frame("observe", True, valid),
            "negative clock": frame("observe", -1, valid),
            "infinite clock": b'["observe",1e999,' + json.dumps(valid).encode() + b']',
            "invalid UTF-8": good.replace(private.encode(), b"\xff" + private.encode()),
            "missing table": frame("observe", stamp, f"<p>{private}</p>"),
            "one byte over": frame("observe", stamp, padded + "x-->"),
        }
        exact = frame("observe", stamp + 0.25, padded + "-->")
        *refusals, full, recovered = self.worker([*bad.values(), exact, good], private=private)
        for name, refusal in zip(bad, refusals, strict=True):
            with self.subTest(frame=name):
                self.assertEqual(set(refusal), {"refused"})
        self.assertIn("ok", full)
        self.assertEqual(full, recovered)
        report = recovered["ok"]
        self.assertEqual((report["observed"], report["expires"], report["hour"]), (stamp, stamp + 4500, "정오"))
        self.assertEqual(report["readings"][0], {"id": 251, "name": "고창군", "lat": None, "lon": None,
                                                "celsius": -0.3, "humidity": 51, "sky": "구름 조금"})
        self.assertEqual([code for code, _ in report["local"]], [108, 105, 133, 156, 159, 184, 251])
        self.assertEqual(report["local"][-1], [251, "고창군 관측소입니다. 구름 조금, 기온 영하 영 점 삼 도, 습도 오십일 퍼센트입니다."])

    def test_bulletin_coverage_keeps_area_and_station_preference_order(self) -> None:
        shipped = Path(__file__).resolve().parents[1] / "radio" / "weather-bulletin.toml"
        source = weather_kma.URL
        areas = [list(area) for area in weather_kma.AREAS]

        def document(groups, *, url=source, seconds=4500):
            return f'source = "{url}"\nvalid_seconds = {seconds}\nareas = {json.dumps(groups)}\n'

        changed = [[189, 184], [119, 108, 112], [251]]
        other = "https://example.org/observations"
        valid = [(shipped.read_text(encoding="utf-8"), [source, 4500, areas]),
                 (document(changed, url=other, seconds=900), [other, 900, changed])]
        invalid = {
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
