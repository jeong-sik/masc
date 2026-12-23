"""The table's screen as the worker serves it (addons/trpg-table/watch.py): the
page, the frames a replay reads, the stream that follows the table, and what
a request from elsewhere gets."""
from __future__ import annotations

from collections.abc import Callable
import http.client
import json
from pathlib import Path
import shutil
import socket
import sys
import tempfile
import time
from typing import Any
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from campaign_folders import Campaigns  # noqa: E402
from designs import ProposalId, Proposed  # noqa: E402
from endings import Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from rules import Range, Tracks  # noqa: E402
from rulesets import DEFAULT, Difficulty  # noqa: E402
from frames import Frames, Missing, Page, Unreadable  # noqa: E402
from pictures import GRID_HEIGHT, GRID_WIDTH  # noqa: E402

from screen import EMPTY, FULL, RULE, WIDTH, lines, wide_letters  # noqa: E402
from themes import FILE  # noqa: E402
import trpg_table_scenes as scenes  # noqa: E402
from watch import (  # noqa: E402
    LANE, NAME_SLOT, PAGE_LIMIT, PAGES, POLICY, SITE, Serving, Site, Unavailable, Watch, Why, read_site, sentence,
)

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
OPENING = scenes.written("축축한 지하 감옥.", "녹슨 자물쇠.")
SECOND = scenes.written("문이 열린다.", "발소리.")
# A test that waits on the server gives up after this long.
DEADLINE_SECONDS = 10


class Racing(Frames):
    """Frames whose log is replaced between a stream's wait and its read of a
    page, as when the worker's thread refreshes between the two."""

    def __init__(self, state: Path, reader: str, replace: Callable[[], None]):
        super().__init__(Campaigns(state), reader)
        self.replace: Callable[[], None] | None = replace

    def page(self, after: int, limit: int) -> Page | Unreadable:
        replace, self.replace = self.replace, None
        if replace is not None:
            replace()
            self.refresh()
        return super().page(after, limit)


def answered(output: object) -> dict[str, object]:
    return {"status": "answered", "output": output, "slot": SLOT}


class Served(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        opened = self.flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, theme="dungeon")
        assert not isinstance(opened, Refused), opened
        self.flow.write(opened)
        assert self.flow.deliver(str(self.flow.listing()[0]["request_id"]), answered(OPENING), 2.0)
        self.declare("trpg-brin", 3.0)
        self.frames = Frames(Campaigns(self.state), "w")
        self.frames.refresh()
        self.watch = Watch(self.frames, 0, lambda: 100.0)
        self.watch.start()
        self.addCleanup(self.watch.stop)
        screen = self.watch.screen()
        assert isinstance(screen, Serving), screen
        self.port = int(screen.url.rsplit(":", 1)[1].rstrip("/"))

    def declare(self, seat: str, at: float) -> None:
        outcome = self.flow.declare(seat, 1, "문을 찬다", at)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)

    def request(self, path: str, headers: dict[str, str] | None = None, method: str = "GET",
                host: str | None = None) -> http.client.HTTPResponse:
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=DEADLINE_SECONDS)
        self.addCleanup(connection.close)
        connection.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        connection.putheader("Host", host if host is not None else f"127.0.0.1:{self.port}")
        for name, value in (headers or {}).items():
            connection.putheader(name, value)
        connection.endheaders()
        return connection.getresponse()

    def json(self, path: str, headers: dict[str, str] | None = None) -> tuple[int, dict[str, Any]]:
        response = self.request(path, headers)
        return response.status, json.loads(response.read())

    def written(self) -> int:
        return len(Campaigns(self.state).log(1).lines())

    @staticmethod
    def events(response: http.client.HTTPResponse, count: int) -> list[dict[str, str]]:
        out: list[dict[str, str]] = []
        event: dict[str, str] = {}
        while len(out) < count:
            line = response.fp.readline().decode("utf-8")
            if not line:
                break
            line = line.rstrip("\n")
            if not line:
                if event:
                    out.append(event)
                    event = {}
            elif not line.startswith(":"):
                field, _, value = line.partition(": ")
                event[field] = value
        return out

    def test_the_page_and_its_modules_are_served_under_the_package_policy(self):
        site = read_site()
        assert isinstance(site, Site), site
        for path, (name, mime) in PAGES.items():
            with self.subTest(path=path):
                response = self.request(path)
                shipped = (SITE / name).read_bytes()
                # The page carries its name; the rest is served as the package ships it.
                served = shipped.replace(NAME_SLOT, f'data-page="{site.name}"'.encode()) if path == "/" else shipped
                self.assertEqual((response.status, response.read()), (200, served))
                self.assertEqual({header: response.getheader(header) for header in (
                    "Content-Type", "Content-Security-Policy", "X-Content-Type-Options",
                    "Cross-Origin-Resource-Policy", "Referrer-Policy", "Cache-Control")},
                    {"Content-Type": mime, "Content-Security-Policy": POLICY, "X-Content-Type-Options": "nosniff",
                     "Cross-Origin-Resource-Policy": "same-origin", "Referrer-Policy": "no-referrer",
                     "Cache-Control": "no-store"})
        # The page draws by the file the worker reads the themes' names from.
        self.assertEqual(SITE / PAGES["/themes.json"][0], FILE)
        # The page cannot be framed by another site, and runs only the scripts it is served with.
        self.assertIn("frame-ancestors 'none'", POLICY)
        self.assertIn("script-src 'self';", POLICY)

    def test_the_frames_are_read_page_by_page(self):
        status, body = self.json("/api/frames?after=0&limit=2")
        self.assertEqual(status, 200)
        written = self.written()
        frames = body["frames"]
        self.assertEqual((body["edition"], body["total"], [frame["seq"] for frame in frames]),
                         ("w.0", written, [1, 2]))
        self.assertEqual(body["unopened"], lines(None))
        self.assertEqual({frame["theme"] for frame in frames}, {"dungeon"})
        status, rest = self.json(f"/api/frames?after={written - 1}&limit=100")
        self.assertEqual((status, [frame["seq"] for frame in rest["frames"]]), (200, [written]))
        self.assertEqual([die["seat"] for die in rest["frames"][0]["dice"]], ["trpg-brin"])

    def next_campaign(self) -> None:
        """Ends campaign 1 and opens campaign 2."""
        for make in (lambda: self.flow.end(4.0),
                     lambda: self.flow.open("request-2", "세 도적", GOAL, Then.STOP, "ko", (), 5.0)):
            outcome = make()
            assert not isinstance(outcome, Refused), outcome
            self.flow.write(outcome)
        self.frames.refresh()

    def test_the_campaigns_are_listed_the_last_first_and_named_in_their_language(self):
        self.next_campaign()
        status, body = self.json("/api/campaigns?limit=10")
        self.assertEqual(status, 200)
        self.assertEqual((body["total"], body["current"]), (2, 2))
        # Each campaign as the picker shows it: the tallies themselves are trpg_table's.
        self.assertEqual(body["campaigns"], [{"number": 2, "label": "2 · 진행 중", "opened": None},
                                             {"number": 1, "label": "1 · 운영자가 끝냄 · 점수 25", "opened": None}])
        status, first = self.json("/api/campaigns?limit=1")
        self.assertEqual((status, [campaign["number"] for campaign in first["campaigns"]]), (200, [2]))
        # A campaign that opens between two pages moves none from one page to the next.
        for make in (lambda: self.flow.end(6.0),
                     lambda: self.flow.open("request-3", "네 도적", GOAL, Then.STOP, "ko", (), 7.0)):
            outcome = make()
            assert not isinstance(outcome, Refused), outcome
            self.flow.write(outcome)
        self.frames.refresh()
        status, rest = self.json("/api/campaigns?before=2&limit=10")
        self.assertEqual((status, rest["total"], [campaign["number"] for campaign in rest["campaigns"]]), (200, 3, [1]))
        self.assertEqual(self.json("/api/campaigns?before=1&limit=10")[1]["campaigns"], [])
        for query in ("limit=0", "before=1", "before=0&limit=1", "before=01&limit=1", "limit=010",
                      "after=0&limit=1", "before=-1&limit=1",
                      "before=1&limit=1&campaign=1"):
            with self.subTest(query=query):
                self.assertEqual(self.json(f"/api/campaigns?{query}")[0], 400)

    def proposed(self, at: float, danger: int) -> Proposed:
        made = self.flow.propose("trpg-designer", at, "안개 낀 항구", "등대를 다시 켠다", DEFAULT.name,
                                 Difficulty(Tracks(6, danger, 1), Range(10, 15), DEFAULT.option, Range(-4, -1)),
                                 f"위험 칸 {danger}")
        assert not isinstance(made, Refused), made
        self.flow.write_design(made)
        self.frames.refresh()
        return made

    def test_the_list_holds_the_next_campaign_s_designs_and_why_a_campaign_opened_from_one(self):
        for make in (lambda: self.flow.set_then(Then.DESIGN, 4.0), lambda: self.flow.end(4.5)):
            outcome = make()
            assert not isinstance(outcome, Refused), outcome
            self.flow.write(outcome)
        self.frames.refresh()
        # The lines are in the last campaign's language, as the package words them.
        self.assertEqual(self.json("/api/campaigns?limit=10")[1]["designs"], ["다음 캠페인 2 · 설계를 기다리는 중"])
        self.proposed(5.0, 5)
        self.assertEqual(self.json("/api/campaigns?limit=10")[1]["designs"],
                         ["다음 캠페인 2", "제안 2-1 · 목표 6 위험 5 · 난이도 10~15 · 위험 칸 5"])
        opened = self.flow.open_designed("request-2", ProposalId(2, 1), Then.STOP, "ko", (), 6.0)
        assert not isinstance(opened, Refused), opened
        self.flow.write(opened)
        self.frames.refresh()
        listed = self.json("/api/campaigns?limit=10")[1]
        self.assertEqual([(c["number"], c["label"], c["opened"]) for c in listed["campaigns"]],
                         [(2, "2 (제안 2-1) · 진행 중", "제안 2-1 · 위험 칸 5"), (1, "1 · 운영자가 끝냄 · 점수 25", None)])
        # Campaign 3 opens next, directly, and nothing is proposed for it.
        self.assertEqual(listed["designs"], [])

    def test_a_proposal_is_said_on_the_stream_and_a_design_log_that_cannot_be_read_stops_only_the_designs(self):
        stream = self.request("/api/live?after=0")
        table, _ = self.events(stream, 2)
        # The campaign opened before the stream: the list changed once.
        self.assertEqual((table["event"], json.loads(table["data"])["listed"]), ("table", 1))
        # The campaign ends asking for a design: the slot says it waits, and no line of the design log changed.
        for make in (lambda: self.flow.set_then(Then.DESIGN, 4.0), lambda: self.flow.end(4.5)):
            outcome = make()
            assert not isinstance(outcome, Refused), outcome
            self.flow.write(outcome)
        self.frames.refresh()
        said = [event for event in self.events(stream, 3) if event["event"] != "frame"]
        self.assertEqual([(event["event"], json.loads(event["data"])) for event in said], [("list", {"listed": 2})])
        listed = self.json("/api/campaigns?limit=10")[1]
        # The list says which count it is of, as the stream counts it.
        self.assertEqual((listed["designs"], listed["listed"]), (["다음 캠페인 2 · 설계를 기다리는 중"], 2))
        self.proposed(5.0, 5)
        said, = self.events(stream, 1)
        self.assertEqual((said["event"], "id" in said, json.loads(said["data"])), ("list", False, {"listed": 3}))
        # A stream that starts again names the count with the edition, so a page away meanwhile reads the list.
        again = self.request("/api/live?after=0")
        self.assertEqual(json.loads(self.events(again, 1)[0]["data"])["listed"], 3)
        (self.state / "trpg-table" / "designs" / "log.jsonl").write_text('{"kind": "design_rejected"}\n',
                                                                      encoding="utf-8")
        self.frames.refresh()
        self.assertEqual(self.events(stream, 1)[0]["event"], "list")
        status, listed = self.json("/api/campaigns?limit=10")
        self.assertEqual((status, listed["total"], listed["designs"][0]), (200, 1, "다음 캠페인 2 · 설계를 기다리는 중"))
        self.assertIn("design_rejected", listed["designs"][1])
        self.assertEqual(len(listed["designs"]), 2)
        self.assertEqual(self.json("/api/frames?after=0&limit=1")[0], 200)

    def test_a_campaign_that_ends_is_said_on_the_stream_so_the_list_names_how(self):
        stream = self.request("/api/live?after=0")
        self.events(stream, 2)
        outcome = self.flow.end(4.0)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)
        self.frames.refresh()
        said = [event for event in self.events(stream, 2) if event["event"] != "frame"]
        self.assertEqual([(event["event"], json.loads(event["data"])) for event in said], [("list", {"listed": 2})])
        self.assertEqual(self.json("/api/campaigns?limit=10")[1]["campaigns"][0]["label"], "1 · 운영자가 끝냄 · 점수 25")

    def test_an_ended_campaign_is_read_from_its_own_log_when_the_last_one_cannot_be_read(self):
        self.next_campaign()
        with (self.state / "trpg-table" / "campaigns" / "2" / "log.jsonl").open("a", encoding="utf-8") as log:
            log.write('{"events": [{"kind": "retired"}]}\n')
        self.frames.refresh()
        self.assertEqual(self.json("/api/frames?after=0&limit=10")[0], 500)
        self.assertEqual(self.json("/api/frames?after=0&limit=10&campaign=2")[0], 500)
        status, ended = self.json("/api/frames?after=0&limit=10&campaign=1")
        self.assertEqual((status, ended["edition"]), (200, "w.c1"))
        # A worker started again over the broken log has seen no campaign end: it says why, not
        # that campaign 1 is missing.
        again = Frames(Campaigns(self.state), "w2")
        again.refresh()
        for campaign in (1, 2, 3):
            with self.subTest(campaign=campaign):
                self.assertIsInstance(again.of(campaign, 0, 5), Unreadable)

    def test_an_ended_campaign_is_served_by_its_number_and_the_last_one_by_default(self):
        written = self.written()
        self.next_campaign()
        status, ended = self.json("/api/frames?after=0&limit=100&campaign=1")
        self.assertEqual((status, ended["edition"], ended["total"]), (200, "w.c1", written + 1))
        # The last frame of an ended campaign tallies it under its ending.
        self.assertIn("  다음 캠페인은 열지 않음", [line["text"] for line in ended["frames"][-1]["lines"]])
        last = self.json("/api/frames?after=0&limit=100")
        self.assertEqual(self.json("/api/frames?after=0&limit=100&campaign=2"), last)
        self.assertEqual(last[1]["total"], len(Campaigns(self.state).log(2).lines()))
        self.assertEqual(self.json("/api/frames?after=0&limit=100&campaign=3"),
                         (404, {"problem": "no campaign 3 ended before the last one opened"}))
        for query in ("campaign=0", "campaign=01", "after=00"):
            with self.subTest(query=query):
                named = query if query.startswith("campaign") else "campaign=1"
                after = "00" if query == "after=00" else "0"
                self.assertEqual(self.json(f"/api/frames?after={after}&limit=100&{named}")[0], 400)

    def test_a_campaign_named_as_the_one_opened_is_read_under_one_lock_with_it(self):
        written = self.written()
        self.next_campaign()
        # Asked for as the campaign the worker holds, it is that campaign's edition, whatever opened before.
        self.assertEqual(self.frames.of(2, 0, 100), self.frames.page(0, 100))
        # Campaign 1 is now an ended one: an edition of its own, read from its folder.
        ended = self.frames.of(1, 0, 100)
        assert not isinstance(ended, (Unreadable, Missing))
        self.assertEqual((ended.edition, ended.total), ("w.c1", written + 1))

    def test_an_ended_campaign_whose_log_is_gone_is_an_error_and_not_an_empty_campaign(self):
        self.next_campaign()
        (Campaigns(self.state).root / "1" / "log.jsonl").unlink()
        status, body = self.json("/api/frames?after=0&limit=100&campaign=1")
        self.assertEqual((status, body["problem"].endswith("holds no line")), (500, True))

    def test_the_page_of_a_campaign_is_the_page(self):
        page = self.request("/").read()
        self.assertEqual((self.request("/?campaign=1").status, self.request("/?campaign=1").read()), (200, page))
        for query in ("campaign=0", "campaign=01", "campaign=x", "campaign=1&campaign=2", "other=1"):
            with self.subTest(query=query):
                self.assertEqual(self.request(f"/?{query}").status, 404)

    def test_the_page_is_told_how_the_package_lays_its_lines_out(self):
        status, body = self.json("/api/layout")
        self.assertEqual((status, body), (200, {
            "columns": WIDTH, "wide": [list(run) for run in wide_letters()], "rule": RULE, "full": FULL, "empty": EMPTY,
            "picture": {"width": GRID_WIDTH, "height": GRID_HEIGHT}, "limit": PAGE_LIMIT}))
        # Hangul syllables are wide, and a box-drawing rule is not.
        self.assertTrue(any(first <= ord("가") <= last for first, last in body["wide"]))
        self.assertFalse(any(first <= ord(RULE) <= last for first, last in body["wide"]))
        self.assertEqual(self.request("/api/layout?x=1").status, 404)
        # The most frames it names is the most one read gives.
        self.assertEqual([self.request(f"/api/frames?after=0&limit={limit}").status
                          for limit in (body["limit"], body["limit"] + 1)], [200, 400])

    def test_a_page_is_named_by_what_it_is_made_of(self):
        def name(site: Path = SITE, limit: int = PAGE_LIMIT) -> object:
            """The name the worker of a package with [site] and [limit] gives its page."""
            read = read_site(site, limit)
            assert isinstance(read, Site), read
            return read.name

        copy = self.state / "site"
        shutil.copytree(SITE, copy)
        self.assertEqual(name(copy), name())
        self.assertNotEqual(name(limit=PAGE_LIMIT + 1), name())
        script = copy / "play.mjs"
        script.write_bytes(script.read_bytes() + b"// changed\n")
        self.assertNotEqual(name(copy), name())

    def test_a_query_that_is_not_two_counts_is_refused(self):
        for query in ("", "after=0", "after=0&limit=0", "after=0&limit=101", "after=-1&limit=1", "after=x&limit=1",
                      "after=0&limit=1&more=1", "after=0&after=1&limit=1", "after=%EF%BC%91&limit=1",
                      "after=10000000000&limit=1", "after=0&limit=1&", f"after={'1' * 5000}&limit=1"):
            with self.subTest(query=query):
                self.assertEqual(self.request(f"/api/frames?{query}").status, 400)

    def test_a_request_from_elsewhere_gets_nothing(self):
        frames = "/api/frames?after=0&limit=1"
        for headers, host in (({}, "evil.example"), ({}, f"evil.example:{self.port}"),
                              ({"Origin": "http://evil.example"}, None),
                              ({"Sec-Fetch-Site": "cross-site"}, None), ({"Sec-Fetch-Site": "same-site"}, None)):
            with self.subTest(headers=headers, host=host):
                self.assertEqual(self.request(frames, headers, host=host).status, 403)
        # The same page names its own origin, by either name of this machine.
        self.assertEqual(self.request(frames, {"Origin": f"http://localhost:{self.port}", "Sec-Fetch-Site": "same-origin"},
                                      host=f"localhost:{self.port}").status, 200)
        # A person who opens the page from a link elsewhere gets the page, and nothing more.
        opened = {"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document",
                  "Sec-Fetch-User": "?1"}
        self.assertEqual(self.request("/", opened).status, 200)
        self.assertEqual(self.request(frames, opened).status, 403)
        self.assertEqual(self.request("/", {**opened, "Sec-Fetch-User": "?0"}).status, 403)

    def test_the_screen_only_reads(self):
        for method in ("POST", "PUT", "PATCH", "DELETE", "OPTIONS"):
            with self.subTest(method=method):
                self.assertEqual(self.request("/api/frames?after=0&limit=1", method=method).status, 405)

    def test_only_the_page_and_its_modules_are_files(self):
        for path in ("/lane.toml", "/screen.py", "/../lane.toml", "/screen/index.html", "/screen.css?x=1", "/api"):
            with self.subTest(path=path):
                self.assertEqual(self.request(path).status, 404)

    def named(self, event: dict[str, str]) -> dict[str, Any]:
        """The edition and the count a `table` event names, beside the page
        served and how many times the list changed. It carries no id: the browser goes on naming the last
        frame it had."""
        self.assertEqual((event["event"], "id" in event), ("table", False))
        names = json.loads(event["data"])
        self.assertIn(f'data-page="{names.pop("page")}"'.encode(), self.request("/").read())
        # How many times the list changed is said on its own: the tests of the list count it.
        self.assertIsInstance(names.pop("listed"), int)
        return names

    def test_the_stream_names_the_edition_then_sends_the_newest_frame_then_each_new_one(self):
        written = self.written()
        stream = self.request("/api/live?after=0")
        self.assertEqual((stream.status, stream.getheader("Content-Type")),
                         (200, "text/event-stream; charset=utf-8"))
        table, first = self.events(stream, 2)
        self.assertEqual(self.named(table), {"edition": "w.0", "total": written})
        # A stream that starts behind gets the newest frame only.
        self.assertEqual((first["event"], first["id"], json.loads(first["data"])["seq"]),
                         ("frame", str(written), written))
        self.declare("trpg-kiri", 4.0)
        self.frames.refresh()
        second, = self.events(stream, 1)
        self.assertEqual((second["id"], [die["seat"] for die in json.loads(second["data"])["dice"]]),
                         (str(written + 1), ["trpg-brin", "trpg-kiri"]))

    def test_a_stream_that_comes_back_carries_on_from_the_last_frame_it_had(self):
        written = self.written()
        # The browser had the newest frame: nothing more comes until the log gains a line.
        stream = self.request("/api/live?after=0", {"Last-Event-ID": str(written)})
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.0", "total": written})
        self.declare("trpg-kiri", 4.0)
        self.frames.refresh()
        resumed, = self.events(stream, 1)
        self.assertEqual((resumed["event"], resumed["id"]), ("frame", str(written + 1)))
        # One frame behind, it gets the frame it missed.
        behind = self.request("/api/live?after=0", {"Last-Event-ID": str(written)})
        _, missed = self.events(behind, 2)
        self.assertEqual((missed["event"], missed["id"]), ("frame", str(written + 1)))
        for bad in ("x", "-1", "", "1" * 5000):
            with self.subTest(last_event_id=bad[:8]):
                self.assertEqual(self.request("/api/live?after=0", {"Last-Event-ID": bad}).status, 400)

    def test_lines_written_at_once_reach_a_following_stream_one_frame_each(self):
        written = self.written()
        stream = self.request(f"/api/live?after={written}")
        self.events(stream, 1)
        self.declare("trpg-kiri", 4.0)
        resolved = self.flow.resolve(5.0)
        assert not isinstance(resolved, Refused), resolved
        self.flow.write(resolved)
        assert self.flow.deliver(str(self.flow.listing()[0]["request_id"]), answered(SECOND), 6.0)
        self.frames.refresh()
        now = self.written()
        self.assertGreaterEqual(now - written, 3)
        self.assertEqual([(event["event"], event["id"]) for event in self.events(stream, now - written)],
                         [("frame", str(seq)) for seq in range(written + 1, now + 1)])

    def test_a_stream_that_names_more_frames_than_the_log_holds_hears_the_next_one(self):
        # A page that followed another log names a frame this log does not have yet.
        written = self.written()
        stream = self.request("/api/live?after=0", {"Last-Event-ID": str(written + 40)})
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.0", "total": written})
        self.declare("trpg-kiri", 4.0)
        self.frames.refresh()
        heard, = self.events(stream, 1)
        self.assertEqual((heard["event"], heard["id"]), ("frame", str(written + 1)))

    def test_a_log_replaced_under_a_stream_is_named_as_another_edition(self):
        written = self.written()
        stream = self.request(f"/api/live?after={written}")
        self.events(stream, 1)
        (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").unlink()
        self.frames.refresh()
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.1", "total": 0})
        opened = self.flow.open("request-2", "새 원정", GOAL, Then.STOP, "ko", (), 10.0, theme="space")
        assert not isinstance(opened, Refused), opened
        self.flow.write(opened)
        self.frames.refresh()
        # The new campaign is named as another edition; the page reads its frames.
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.2", "total": 1})
        status, body = self.json("/api/frames?after=0&limit=10")
        self.assertEqual((status, body["edition"], [frame["theme"] for frame in body["frames"]]),
                         (200, "w.2", ["space"]))

    def test_a_longer_log_put_in_under_a_stream_sends_only_the_frames_after_it(self):
        written = self.written()
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        stream = self.request(f"/api/live?after={written}")
        self.events(stream, 1)
        kept = path.read_bytes()
        # The page drops what it held and reads the frames it shows; the stream does not send them.
        self.assertEqual(kept.count(b'"premise":"'), 1)
        path.write_bytes(kept.replace(b'"premise":"', b'"premise":"x', 1))
        self.declare("trpg-kiri", 4.0)
        self.frames.refresh()
        longer = self.written()
        self.assertGreater(longer, written)
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.1", "total": longer})
        resolved = self.flow.resolve(5.0)
        assert not isinstance(resolved, Refused), resolved
        self.flow.write(resolved)
        self.frames.refresh()
        after, = self.events(stream, 1)
        self.assertEqual((after["event"], after["id"]), ("frame", str(longer + 1)))

    def test_a_log_that_can_be_read_again_is_named_on_the_stream(self):
        written = self.written()
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        stream = self.request(f"/api/live?after={written}")
        self.events(stream, 1)
        kept = path.read_bytes()
        path.write_bytes(kept.replace(b'"kind"', b'"kinds"', 1))
        self.frames.refresh()
        self.assertEqual(self.events(stream, 1)[0]["event"], "problem")
        path.write_bytes(kept)
        self.frames.refresh()
        # The same lines are the same edition: the page keeps its frames, and the problem goes.
        self.assertEqual(self.named(self.events(stream, 1)[0]), {"edition": "w.0", "total": written})
        # It is said once: the next line comes as a frame.
        self.declare("trpg-kiri", 4.0)
        self.frames.refresh()
        after, = self.events(stream, 1)
        self.assertEqual((after["event"], after["id"]), ("frame", str(written + 1)))

    def test_frames_read_as_the_log_is_replaced_wait_for_the_stream_to_name_their_edition(self):
        written = self.written()
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"

        def replace() -> None:
            path.write_bytes(path.read_bytes().replace(b'"premise":"', b'"premise":"x', 1))

        racing = Racing(self.state, "r", replace)
        racing.refresh()
        watch = Watch(racing, 0, lambda: 100.0)
        watch.start()
        self.addCleanup(watch.stop)
        screen = watch.screen()
        assert isinstance(screen, Serving), screen
        # This test asks the racing server; the one setUp started stays idle.
        self.port = int(screen.url.rsplit(":", 1)[1].rstrip("/"))
        stream = self.request(f"/api/live?after={written - 1}")
        first, second = self.events(stream, 2)
        self.assertEqual(self.named(first), {"edition": "r.0", "total": written})
        # The frame read in between is of the next edition: it is not sent under the first.
        self.assertEqual(self.named(second), {"edition": "r.1", "total": written})
        self.declare("trpg-kiri", 4.0)
        racing.refresh()
        after, = self.events(stream, 1)
        self.assertEqual((after["event"], after["id"]), ("frame", str(written + 1)))

    def test_an_unreadable_log_is_said_on_the_page_and_on_the_stream(self):
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        path.write_text(path.read_text(encoding="utf-8").replace('"kind"', '"kinds"', 1), encoding="utf-8")
        self.frames.refresh()
        status, body = self.json("/api/frames?after=0&limit=1")
        self.assertEqual(status, 500)
        self.assertIn("line 1", str(body["problem"]))
        problem, = self.events(self.request("/api/live?after=0"), 1)
        self.assertEqual((problem["event"], json.loads(problem["data"])), ("problem", body))


class Port(unittest.TestCase):
    def test_a_port_in_use_is_said_in_the_row_and_taken_once_it_is_free(self):
        with tempfile.TemporaryDirectory() as state:
            frames = Frames(Campaigns(Path(state)), "p")
            frames.refresh()
            holder = socket.socket()
            holder.bind(("127.0.0.1", 0))
            holder.listen()
            port = holder.getsockname()[1]
            watch = Watch(frames, port, time.monotonic, retry_seconds=0.05)
            self.addCleanup(watch.stop)
            watch.start()
            screen = watch.screen()
            assert isinstance(screen, Unavailable), screen
            self.assertEqual(screen.why, Why.PORT_TAKEN)
            row = watch.observed()
            self.assertEqual((row["lane_id"], row["subject_id"], row["fields"]),
                             (LANE, "screen", {"state": "unavailable", "text": sentence(Why.PORT_TAKEN, port)}))
            fields = row["fields"]
            assert isinstance(fields, dict)
            self.assertIn(str(port), fields["text"])
            holder.close()
            deadline = time.monotonic() + DEADLINE_SECONDS
            while isinstance(watch.screen(), Unavailable) and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(watch.screen(), Serving(f"http://127.0.0.1:{port}/"))
            self.assertEqual(watch.observed()["fields"], {"state": "serving", "text": f"http://127.0.0.1:{port}/"})


if __name__ == "__main__":
    unittest.main()
