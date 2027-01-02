"""Daily desk smoke tests use a real station database, a fake clock and no network."""
import asyncio
import csv
from datetime import datetime
from email.utils import formatdate
from html.parser import HTMLParser
from io import BytesIO, StringIO
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import unittest
from unittest.mock import patch
from xml.etree.ElementTree import TreeBuilder
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
import daily_studio
from daily_page import DailyCommandFailed, DailyEditionRefused, DailyRenderTimeout, _render, source
from models import AskState, Delivery, SegmentKind, SegmentStatus, TrackSource
from radio_fixture import seed_request, refresh_news
from script_desk import Verdict
from station_breaks import Rotation, StationBreaks, StationClip


class DeskDocument(HTMLParser):
    """Read the published cards under the tabs and channels used by the desk's controls."""

    void = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link",
            "meta", "param", "source", "track", "wbr"}

    def __init__(self, html):
        super().__init__()
        self.tree = TreeBuilder()
        self.feed(html)
        self.close()
        self.root = self.tree.close()
        self.stats = [(n.tail, int(n.text)) for n in self.root.findall(".//section[@class='stats']/div/strong")]
        self.tabs = {b.attrib["data-view"]: [] for b in self.root.findall(".//nav/button[@data-view]")}
        for card in self.root.findall(".//details[@data-card]"):
            self.tabs[card.attrib["data-card"]].append(card)

    def handle_starttag(self, tag, attrs):
        self.tree.start(tag, {name: "" if value is None else value for name, value in attrs})
        if tag in self.void:
            self.tree.end(tag)

    def handle_endtag(self, tag):
        if tag not in self.void:
            self.tree.end(tag)

    def handle_data(self, data):
        self.tree.data(data)

    def headings(self, tab):
        return [(card.attrib["data-ch"], card.findtext("summary/span[@class='info']/b"))
                for card in self.tabs[tab]]


class EditionTests(unittest.TestCase):
    def edition(self):
        line = {"content": "<p>출연</p>", "caption": "생방송", "opened": True, "channel": "one",
                "heading": None, "audio": "station-../outside.mp3", "tag": "21:00"}
        page = {"day": "2028-02-29", "station": '봄 <FM>', "timezone": "Asia/Seoul", "motto": "&",
                "timestamp": "02.29 21:00:00", "stats": [["<기록>", 1]],
                "tabs": {"lines": {"cards": [line], "help": "한글", "title": "일지"}}}
        return {"kind": "edition", "page": page, "edition_at": 1835438401, "previous": ["2028-02-28"],
                "sheets": {"lines.csv": [["이름", "값"], [["\u3000＝계산", -2], ['말, "인용"\r\n', None],
                                                     [True, 3.5], ["@계정", "-23"]]]}}

    def test_one_binary_transfer_keeps_csv_types_and_escapes_and_supports_large_pages(self):
        request = self.edition()
        body = "실제 방송 " * 50000
        line, = request["page"]["tabs"]["lines"]["cards"]
        line["content"] = f"<p>{body}</p>"
        result = _render("masc-addon-worker", request)
        self.assertGreater(len(result.html), 512 * 1024)
        with ZipFile(BytesIO(result.archive)) as book:
            self.assertIsNone(book.testzip())
            self.assertCountEqual(book.namelist(), ["index.html", "lines.csv"])
            # 12:00:01 UTC is 21:00:01 on the station clock. ZIP stores even seconds.
            self.assertEqual({entry.date_time for entry in book.infolist()}, {(2028, 2, 29, 21, 0, 0)})
            data = book.read("lines.csv")
            self.assertTrue(data.startswith(b"\xef\xbb\xbf"))
            rows = list(csv.reader(StringIO(data.decode("utf-8-sig"), newline="")))
            self.assertEqual(rows, [["이름", "값"], ["'\u3000＝계산", "-2"], ['말, "인용"\r\n', ""],
                                    ["True", "3.5"], ["'@계정", "'-23"]])
            for raw in (result.html, book.read("index.html")):
                document = DeskDocument(raw.decode())
                self.assertEqual(document.stats, [("<기록>", 1)])
                self.assertIsNone(document.root.find(".//audio"))
                self.assertEqual(document.root.findtext(".//nav/button[@data-view='lines']"), "일지")
                self.assertEqual(document.root.findtext(".//div[@data-pane='lines']"), "한글")
                self.assertEqual(document.headings("lines"), [("one", "")])
                published, = document.tabs["lines"]
                self.assertIn("open", published.attrib)
                self.assertEqual(published.findtext("summary/span/time"), "21:00")
                self.assertEqual(published.findtext("summary/span/small"), "생방송")
                self.assertEqual(published.findtext("div/p"), body)

    def test_each_member_uses_the_station_clock_at_publication(self):
        for zone, instant, wall in (
            ("UTC", "2028-02-29T12:00:01+00:00", (2028, 2, 29, 12, 0, 0)),
            ("Asia/Seoul", "2028-02-29T15:00:01+00:00", (2028, 3, 1, 0, 0, 0)),
            ("America/New_York", "2028-03-12T06:59:59+00:00", (2028, 3, 12, 1, 59, 58)),
            ("America/New_York", "2028-03-12T07:00:00+00:00", (2028, 3, 12, 3, 0, 0)),
            ("Asia/Seoul", "1979-12-31T15:00:00+00:00", (1980, 1, 1, 0, 0, 0)),
            ("America/New_York", "2108-01-01T04:59:59+00:00", (2107, 12, 31, 23, 59, 58)),
        ):
            with self.subTest(zone=zone, instant=instant):
                request = self.edition()
                request["page"]["timezone"] = zone
                request["edition_at"] = int(datetime.fromisoformat(instant).timestamp())
                result = _render("masc-addon-worker", request)
                with ZipFile(BytesIO(result.archive)) as book:
                    self.assertEqual({entry.date_time for entry in book.infolist()}, {wall})

    def test_no_archive_for_unknown_or_unrepresentable_local_time(self):
        for zone, instant in (("No/Such_Station", "2028-03-12T07:00:00+00:00"),
                              ("America/New_York", "1980-01-01T04:59:59+00:00"),
                              ("Asia/Seoul", "2107-12-31T15:00:00+00:00")):
            with self.subTest(zone=zone, instant=instant):
                request = self.edition()
                request["page"]["timezone"] = zone
                request["edition_at"] = int(datetime.fromisoformat(instant).timestamp())
                self.assert_refused(request)

    def assert_refused(self, request):
        # The streaming encoder visits items() even when a fixture repeats a name.
        data = "".join(json.JSONEncoder(ensure_ascii=False).iterencode(request)).encode()
        result = subprocess.run(["masc-addon-worker", "radio-daily"], input=data, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, os.EX_DATAERR)
        self.assertEqual(result.stdout, b"")
        self.assertNotIn("출연".encode(), result.stderr)

    def test_invalid_input_publishes_no_partial_output_and_no_private_body(self):
        request = self.edition()
        for invalid in ({"kind": "preview"}, {"kind": "unknown"}, {"previous": ["../2028-02-01"]},
                        {"page": {**request["page"], "day": "2027-02-29"}},
                        {"edition_at": 0}, {"edition_at": True}, {"edition_at": 4354819200},
                        {"sheets": {"../lines.csv": [["title"], []]}},
                        {"sheets": {"rows.csv": [["title"], [["one", "excess"]]]}},
                        {"sheets": {"rows.csv": [["title"], [[{}]]]}}):
            with self.subTest(invalid=invalid):
                self.assert_refused({**request, **invalid})

    def test_tabs_and_cards_require_each_named_field_once(self):
        # Emit a duplicate JSON member even when the two values agree.
        class Repeated(dict):
            def __init__(self, fields, name):
                super().__init__(fields)
                self.name = name

            def items(self):
                yield from super().items()
                yield self.name, self[self.name]

        request = self.edition()
        tabs = request["page"]["tabs"]
        tab = tabs["lines"]
        line, = tab["cards"]

        def with_card(value):
            return {**tab, "cards": [value]}

        with self.subTest(problem="duplicate tab name"):
            page = {**request["page"], "tabs": Repeated(tabs, "lines")}
            self.assert_refused({**request, "page": page})
        for problem, invalid in (
            ("missing tab help", {"title": tab["title"], "cards": tab["cards"]}),
            ("unknown tab field", {**tab, "hint": tab["help"]}),
            ("duplicate tab title", Repeated(tab, "title")),
            ("positional tab", [tab["title"], tab["help"], tab["cards"]]),
            ("missing card heading", with_card({k: v for k, v in line.items() if k != "heading"})),
            ("missing card audio", with_card({k: v for k, v in line.items() if k != "audio"})),
            ("unknown card field", with_card({**line, "title": "다른 제목"})),
            ("invalid opened flag", with_card({**line, "opened": 1})),
            ("duplicate card caption", with_card(Repeated(line, "caption"))),
            ("positional card", with_card(["one", "21:00", None, "생방송", "<p>출연</p>", True, None])),
        ):
            with self.subTest(problem=problem):
                tabs["lines"] = invalid
                self.assert_refused(request)

    def test_a_misdirected_or_incomplete_reply_cannot_replace_an_edition(self):
        for header in (["preview", 4, 0], ["edition", True, 3], ["edition", 4, 0],
                       ["edition", 3, 2], ["edition", 1, 2]):
            raw = json.dumps(header).encode() + b"\nbody"
            with (self.subTest(header=header),
                  patch("daily_page.run_fed", return_value=subprocess.CompletedProcess([], 0, raw)),
                  self.assertRaises(ValueError)):
                _render("masc-addon-worker", self.edition())

    def test_command_failure_and_refused_data_have_separate_private_diagnostics(self):
        private = "private-unrecognized-field"
        with self.assertRaises(DailyEditionRefused) as rejected:
            _render("masc-addon-worker", {**self.edition(), private: "withdrawn"})
        self.assertNotIn(private, str(rejected.exception))
        with (patch("daily_page.run_fed", return_value=subprocess.CompletedProcess([], 2, b"", private.encode())),
              self.assertRaises(DailyCommandFailed) as missing):
            _render("old-program", self.edition())
        self.assertNotIn(private, str(missing.exception))

    def test_renderer_deadline_is_independent_of_the_refresh_interval(self):
        with (patch("daily_page.run_fed", side_effect=subprocess.TimeoutExpired(["radio-daily"], 1)) as run,
              self.assertRaises(DailyRenderTimeout)):
            _render("the-installed-program", self.edition())
        self.assertEqual(run.call_args.args[0], ["the-installed-program", "radio-daily"])
        self.assertEqual(run.call_args.kwargs["timeout"], daily_studio.timing().render_timeout_seconds)


class DailyTests(NewsDeskCase):
    def setUp(self):
        super().setUp()
        self.config = self.root / daily_studio.CONFIG
        self.output = self.root / daily_studio.OUTPUT
        self.day = "2026-12-13"
        self.slot = {"channel": "main", "slot_start": int(self.clock()) - 600}

    def enable(self):
        self.config.write_text('{"version":1,"enabled":true}')
        self.config.chmod(0o600)

    async def refresh(self):
        return await daily_studio.update(self.air, self.root, program="masc-addon-worker")

    def csv(self, name, day=None):
        with ZipFile(self.output / ((day or self.day) + ".zip")) as f:
            return list(csv.reader(StringIO(f.read(name + ".csv").decode("utf-8-sig"))))

    def aired_news(self, day=None):
        return [r for r in self.csv("news", day)[1:] if r[1].startswith("뉴스 송출")]

    async def test_renderer_timeout_preserves_the_previous_complete_edition(self):
        self.enable()
        await self.refresh()
        paths = [self.output / name for name in ("index.html", self.day + ".html", self.day + ".zip")]
        original = [(path.stat().st_ino, path.read_bytes()) for path in paths]
        self.clock.advance(4)
        with (patch("daily_page.run_fed", side_effect=subprocess.TimeoutExpired(["radio-daily"], 1)),
              self.assertRaises(DailyRenderTimeout)):
            await self.refresh()
        self.assertEqual([(path.stat().st_ino, path.read_bytes()) for path in paths], original)

    async def test_news_credits_a_complete_read_of_the_approved_edition_after_expiry(self):
        self.enable()
        line = "오늘 저녁 공연은 일곱 시부터입니다."
        item = self.store.get_newsroom_item(self.item)
        draft = await self.air.air_newsroom_item(item=item, verified_source=True, actor="host-a", consent=True,
                                                 spoken_text=line, delivery=Delivery.SCRIPTED)
        await self.refresh()
        self.assertFalse(self.aired_news())
        desk = self.air.scripts
        grant = desk._get(draft["script_id"])["review_event_id"]
        await desk.review("news-ed", draft["script_id"], 1, Verdict.APPROVE, "원문 대조", None, grant,
                          lambda: None, verified_source=True)
        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual(current["text"], line)
        await self.refresh()
        self.assertFalse(self.aired_news())
        self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(600)
        self.feeds.unlink()
        await self.refresh()
        wire, = self.aired_news()
        date = datetime.fromtimestamp(self.published, self.cfg.station.tz())
        self.assertEqual(wire, ["main", "뉴스 송출", "18:10:00", "Seoul", date.strftime("%Y-%m-%d %H:%M:%S"),
                                item["title"], item["source"]["url"]])
        self.assertIn(line, [r[5] for r in self.csv("spoken")[1:]])
        with ZipFile(self.output / (self.day + ".zip")) as archive:
            self.assertIn(item["source"]["url"], archive.read("index.html").decode())
            self.assertNotIn(self.item.encode(), archive.read("index.html"))

    async def test_a_different_feed_title_after_midnight_reopens_only_the_broadcast_date(self):
        await self.check_late_headline(revert=False)

    async def test_a_return_to_a_superseded_headline_also_marks_the_broadcast_once(self):
        await self.check_late_headline(revert=True)

    async def check_late_headline(self, *, revert):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        end = self.cfg.station.broadcast_day(self.clock())[1]
        self.clock.advance(end - self.clock() - 40)
        self.item = self.add_lead(2)
        changed_title = "Concert postponed"
        if revert:
            first = self.store.get_newsroom_item(self.item)
            changed_title = first["title"]
            self.item = self.store.accept_lead("main", {**first["source"], "title": "New venue"}, self.clock())
            self.assertIsNotNone(self.item)
            self.assertNotEqual(first["id"], self.item)
            # A lagged observation cannot replace a newer lead at the desk.
            self.assertEqual(self.store.accept_news_copies(
                "main", [{**first["source"], "title": changed_title}], self.clock()), (None, True))
        self.recommend["item_id"] = self.item
        item = self.store.get_newsroom_item(self.item)
        self.assertNotEqual(item["title"], changed_title)
        queued = await self.queue_behind_presenter()
        await self.refresh()
        self.assertFalse(self.aired_news())
        for _ in range(2):
            self.clock.advance(8)
            await self.air.tick()
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "finished")
        self.clock.advance(end - self.clock())
        tomorrow = await self.refresh()
        aired, = self.aired_news()
        self.assertEqual(aired[1:3], ["뉴스 송출", "23:59:28"])
        # The original and the newly observed RSS copy have both expired.
        self.clock.advance(86400 - 45)
        observed = self.clock()
        self.assertGreater(observed, item["source"]["expires_at"])
        self.assertGreater(observed, item["source"]["published_at"] + 86400)
        date = formatdate(item["source"]["published_at"], usegmt=True)

        async def changed(feed):
            self.assertEqual(feed, "seoul")
            return (f'<rss><channel><item><link>{item["source"]["url"]}</link>'
                    f'<title>{changed_title}</title><pubDate>{date}</pubDate></item></channel></rss>').encode()

        await refresh_news(self.air, self.root, changed)
        with patch.object(daily_studio, "publish", wraps=daily_studio.publish) as publish:
            await self.refresh()
            self.assertEqual([c.args[2].day for c in publish.call_args_list if not c.kwargs["current"]], [self.day])
        updated, = self.aired_news()
        self.assertEqual(updated, [aired[0], "뉴스 송출 · 변경 감지", *aired[2:]])
        self.assertEqual(updated[-2:], [item["title"], item["source"]["url"]])
        self.assertFalse(self.aired_news(tomorrow.day))
        frozen = self.store.get_newsroom_item(self.item)
        self.assertEqual((frozen["status"], frozen["spoken_text"]), ("aired", queued["text"]))
        self.clock.advance(1)
        await refresh_news(self.air, self.root, changed)
        self.assertEqual(self.store.get_newsroom_item(self.item), frozen)
        self.assertFalse(self.store.unreported_leads("main", self.clock()))
        correction, = self.store.db.execute("SELECT corrected_at FROM news_air_corrections").fetchall()
        self.assertEqual(correction[0], observed)
        with patch.object(daily_studio, "publish", wraps=daily_studio.publish) as publish:
            await self.refresh()
            self.assertEqual(publish.call_count, 1)
            self.assertTrue(publish.call_args.kwargs["current"])

    async def test_a_cut_or_an_unrelated_news_credit_cannot_document_a_broadcast(self):
        self.enable()
        queued = await self.queue_behind_presenter()
        self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(8)
        await self.air.tick()
        db = self.store.db
        await self.refresh()
        original, = self.aired_news()
        for sql, key in [
            ("UPDATE segments SET ends_at=started_at+duration-0.1 WHERE id=?", queued["id"]),
            ("UPDATE news_sources SET verified_at=NULL WHERE item_id=?", self.item),
            ("UPDATE news_sources SET channel='elsewhere' WHERE item_id=?", self.item),
            ("UPDATE newsroom_items SET spoken_text='Different words' WHERE id=?", self.item),
        ]:
            with self.subTest(sql=sql):
                before = self.store.get_segment(queued["id"])
                saved = self.store.get_newsroom_item(self.item)
                db.execute(sql, (key,))
                await self.refresh()
                self.assertFalse(self.aired_news())
                missing = [r for r in self.csv("news")[1:] if r[1] == "뉴스 출처 확인 필요"]
                self.assertEqual(missing, [] if key == queued["id"] else
                                 [["main", "뉴스 출처 확인 필요", original[2], "", "", "", ""]])
                db.execute("UPDATE segments SET ends_at=? WHERE id=?", (before["ends_at"], queued["id"]))
                db.execute("UPDATE news_sources SET verified_at=?, channel=? WHERE item_id=?",
                           (saved["source"]["verified_at"], saved["channel"], self.item))
                db.execute("UPDATE newsroom_items SET spoken_text=? WHERE id=?", (saved["spoken_text"], self.item))
        await self.refresh()
        self.assertEqual(self.aired_news(), [original])

    async def prepare(self, words, *, slot=None):
        args = self.slot if slot is None else slot
        brief = await self.call(args={"action": "brief", **args})
        revision = brief["structuredContent"]["brief_revision"]
        result = await self.call(args={"action": "prepare", **args, "brief_revision": revision, "body": words})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]

    def start(self, *, kind=SegmentKind.VOICE, speaker="host-a", seconds=8, **kw):
        now = self.clock()
        line = self.store.enqueue_segment(channel="main", kind=kind, duration=seconds, speaker=speaker,
                                          speaker_name=speaker, now=now, **kw)
        self.assertTrue(self.store.start_segment(line["id"], now))
        return line["id"]

    def finish(self, key, seconds=8):
        self.clock.advance(seconds)
        self.store.finish_segment(key, SegmentStatus.FINISHED, self.clock())

    async def test_opt_in_and_date_rollover_keep_occurrence_boundaries(self):
        self.assertIsNone(await self.refresh())
        self.assertFalse(self.output.exists())
        self.enable()
        await self.prepare("오늘 출연진의 질문")
        await self.prepare("내일만 보이는 메모", slot={**self.slot, "slot_start": self.slot["slot_start"] + 86400})
        first = await self.refresh()
        fixed = self.output / "index.html"
        today = self.output / (self.day + ".html")
        self.assertEqual(today.read_bytes(), fixed.read_bytes())
        self.assertIn("오늘 출연진의 질문", fixed.read_text())
        self.assertNotIn("내일만 보이는 메모", fixed.read_text())
        self.assertEqual(len(self.csv("programmes")), 3)
        self.assertTrue(self.csv("news")[1:])
        self.assertEqual(fixed.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o700)
        self.clock.advance(first.end - self.clock() - 12)
        self.finish(self.start(text="마지막 멘트"))
        self.clock.advance(first.end - self.clock())
        second = await self.refresh()
        self.assertEqual(second.day, "2026-12-14")
        self.assertEqual(second.start, first.end)
        self.assertIn("내일만 보이는 메모", fixed.read_text())
        self.assertNotIn("오늘 출연진의 질문", fixed.read_text())
        self.assertNotIn("마지막 멘트", fixed.read_text())
        self.assertIn("마지막 멘트", today.read_text())
        self.assertIn(self.day + ".html", fixed.read_text())
        saved = today.read_bytes()
        await self.refresh()  # Restart on the same date.
        self.assertEqual(saved, today.read_bytes())
        self.assertEqual(fixed.read_bytes(), (self.output / (second.day + ".html")).read_bytes())
        self.assertFalse(self.voice.calls)

    async def test_replacement_or_withdrawal_hides_previous_working_copy(self):
        self.enable()
        note = await self.prepare("다음 발언을 위한 비공개 메모")
        await self.refresh()
        await self.call(args={"action": "withdraw_brief", **self.slot, "brief_revision": note["brief_revision"]})
        await self.refresh()
        self.assertNotIn("비공개 메모", str(self.csv("programmes")))
        await self.prepare("교체 전 제목의 메모")
        self.station.write_text(self.schedule.replace("Evening Talk", "Other Show"))
        self.cfg.reload_strict()
        await self.refresh()
        self.assertNotIn("교체 전 제목", str(self.csv("programmes")))
        self.assertIn("Other Show", str(self.csv("programmes")))

    def recording(self, key, artist):
        return self.store.upsert_track(track_id=key, source=TrackSource.YOUTUBE, artist=artist,
                                        title="같은 제목", seconds=100)["id"]

    async def choose(self, *songs, slot=None):
        slot = slot or self.slot
        brief = await self.call(args={"action": "brief", **slot})
        current = brief["structuredContent"]["brief_revision"]
        result = await self.call(args={"action": "choose_songs", **slot, "brief_revision": current,
                                       "songs": [{"track_id": k, "reason": why} for k, why in songs]})
        self.assertFalse(result["isError"], result)

    async def test_order_matches_recordings_after_the_edit_in_the_same_show_only(self):
        self.enable()
        original = self.recording("abcdefghijk", "원곡 가수")
        cover = self.recording("ABCDEFGHIJK", "커버 가수")
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=cover))
        await self.choose((cover, "=다른 편곡"), (original, "첫 마디에 <b>기타</b>"))
        self.clock.advance(1)
        cut = self.start(kind=SegmentKind.TRACK, track_id=cover)
        self.store.finish_segment(cut, SegmentStatus.SKIPPED, self.clock())
        other = self.store.enqueue_segment(channel="lounge", kind=SegmentKind.TRACK, duration=8,
                                           track_id=cover, speaker="host-b", now=self.clock())
        self.assertTrue(self.store.start_segment(other["id"], self.clock()))
        self.finish(other["id"])
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=original))
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=original))
        self.clock.advance(self.slot["slot_start"] + 7200 - self.clock())
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=cover))
        await self.refresh()
        _, first, second = self.csv("choices")
        self.assertEqual((first[3:5], first[9:]), (["1", cover], ["'=다른 편곡", "0", ""]))
        self.assertEqual(second[3:8], ["2", original, "원곡 가수", "같은 제목", "News Editor"])
        self.assertEqual(second[10:], ["2", "2026-12-13 18:10:17 +0900"])
        page = (self.output / "index.html").read_text()
        self.assertIn("첫 마디에 &lt;b&gt;기타&lt;/b&gt;", page)
        self.assertNotIn("다른 편곡", str(self.csv("playlist")))

    def catalogue_pair(self, code="GB-ABC-07-00020"):
        selected = self.store.upsert_track(track_id="apple:1550001234", source=TrackSource.APPLE_MUSIC,
                                          artist="밴드와 연주자", title="같이 걷던 길", seconds=204, isrc=code)
        played = self.store.upsert_track(track_id="spotify:track:" + "x" * 22, source=TrackSource.SPOTIFY,
                                        artist="밴드", title="같이 걷던 길 (참여 연주자)", seconds=204,
                                        isrc="GBABC0700020")
        return selected["id"], played["id"]

    async def test_a_different_service_is_a_catalogue_reference_and_keeps_the_exact_count(self):
        self.enable()
        selected, played = self.catalogue_pair()
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=played))
        choice = (selected, "같이 듣고 싶은 연주")
        await self.choose(choice)
        before = self.start(kind=SegmentKind.TRACK, track_id=played)
        self.finish(before)  # At the edit, not after it.
        cut = self.start(kind=SegmentKind.TRACK, track_id=played)
        self.store.finish_segment(cut, SegmentStatus.SKIPPED, self.clock())
        other = self.store.enqueue_segment(channel="lounge", kind=SegmentKind.TRACK, duration=8,
                                           track_id=played, speaker="host-b", now=self.clock())
        self.assertTrue(self.store.start_segment(other["id"], self.clock()))
        self.finish(other["id"])
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=played))
        await self.refresh()
        self.assertEqual(self.csv("choices")[1][10:], ["0", ""])
        _, match = self.csv("choice-references")
        self.assertEqual(match[3:], ["1", "Apple Music", selected, "GBABC0700020", "Spotify", played,
                                     "2026-12-13 18:10:24 +0900"])
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=selected))
        await self.choose(choice)
        await self.refresh()
        exact = self.csv("choices")[1][10:]
        self.assertEqual(exact, ["1", "2026-12-13 18:10:32 +0900"])
        self.assertEqual(self.csv("choice-references")[1:], [match])
        # The reference follows catalogue corrections. The exact start and its airtime credit do not.
        self.catalogue_pair("GB-ABC-07-00021")
        await self.refresh()
        self.assertEqual(self.csv("choices")[1][10:], exact)
        self.assertFalse(self.csv("choice-references")[1:])

    async def test_the_catalogue_does_not_assign_a_start_to_two_candidates_or_match_titles(self):
        self.enable()
        selected, played = self.catalogue_pair()
        second = self.store.upsert_track(track_id="apple:1550001235", source=TrackSource.APPLE_MUSIC,
                                         artist="밴드", title="같이 걷던 길", seconds=204, isrc="GBABC0700020")
        await self.choose((selected, "먼저"), (second["id"], "다음"))
        self.clock.advance(1)
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=played))
        await self.refresh()
        self.assertFalse(self.csv("choice-references")[1:])
        missing = self.store.upsert_track(track_id="apple:1550001236", source=TrackSource.APPLE_MUSIC,
                                          artist="밴드", title="같이 걷던 길 (참여 연주자)", seconds=204)
        await self.choose((missing["id"], "제목으로는 결정할 수 없는 곡"))
        self.clock.advance(1)
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=played))
        await self.refresh()
        self.assertEqual(self.csv("choices")[1][10:], ["0", ""])
        self.assertFalse(self.csv("choice-references")[1:])

    async def test_upgrade_keeps_closed_dates_without_a_cross_service_row(self):
        self.enable()
        no_code = self.recording("abcdefghijk", "다른 후보")
        selected, played = self.catalogue_pair()
        await self.choose((no_code, "음반 소개"), (selected, "같이 들을 곡"))
        self.clock.advance(1)
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=selected))
        day = await self.refresh()
        self.clock.advance(day.end - self.clock() + 1)
        await self.refresh()
        # Recreate the prior published receipt with the original column list,
        # including a choice with a code and one that never had one.
        args = (self.store.db, day.day, day.start, day.end)
        with patch.object(daily_studio, "_choices", return_value=[]):
            previous = daily_studio._signature(*args)
        old = self.store.db.execute(
            """SELECT c.channel, c.slot_start, c.programme, c.track_id, c.chosen_at, c.chosen_by, c.reason,
                      t.artist, t.title
                 FROM show_songs c JOIN tracks t ON t.id=c.track_id
                WHERE c.slot_start=? ORDER BY c.position""", (self.slot["slot_start"],))
        previous[3] = daily_studio.identity(previous[3], [dict(r) for r in old])
        index = self.output / ".editions" / "closed.json"
        closed = json.loads(index.read_text())
        closed[day.day] = previous
        index.write_text(json.dumps(closed))
        # A catalogue correction to an unplayed service does not change an air log.
        self.store.upsert_track(track_id=played, source=TrackSource.SPOTIFY, title="교정", artist="밴드",
                                seconds=204, isrc="GBABC0700021")
        with patch.object(daily_studio, "publish", wraps=daily_studio.publish) as publish:
            await self.refresh()
        self.assertTrue(publish.called)
        self.assertTrue(all(call.kwargs["current"] for call in publish.call_args_list))

    async def test_correcting_only_the_played_service_reopens_the_closed_report(self):
        self.enable()
        selected, _ = self.catalogue_pair()

        def publish(code):
            return self.store.upsert_track(track_id="https://soundcloud.com/testband/example",
                                           source=TrackSource.SOUNDCLOUD, artist="밴드", title="합주",
                                           seconds=204, isrc=code)["id"]

        played = publish("GBABC0700020")
        await self.choose((selected, "피아노로 시작하는 판본"))
        self.clock.advance(1)
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=played))
        today = await self.refresh()
        self.clock.advance(today.end - self.clock() + 1)
        await self.refresh()
        _, match = self.csv("choice-references")
        self.assertEqual(match[4:9], ["Apple Music", selected, "GBABC0700020", "SoundCloud", played])
        exact = self.csv("choices")[1]
        self.assertEqual(exact[10:], ["0", ""])
        closed = self.output / (today.day + ".html")
        self.assertIn("GBABC0700020", closed.read_text())
        self.assertEqual(publish("GBABC0700021"), played)
        await self.refresh()
        self.assertEqual(self.csv("choices")[1], exact)
        self.assertFalse(self.csv("choice-references")[1:])
        self.assertNotIn("GBABC0700020", closed.read_text())
        self.assertEqual(publish("GBABC0700020"), played)
        await self.refresh()
        self.assertEqual(self.csv("choice-references")[1:], [match])

    async def test_selection_change_alone_reopens_a_closed_date(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        song = self.recording("abcdefghijk", "원곡 가수")
        await self.choose((song, "잠시 둘 후보"))
        day = await self.refresh()
        self.clock.advance(day.end - self.clock() + 1)
        await self.refresh()
        self.assertEqual(self.csv("choices")[1][4], song)
        self.clock.advance(-20)
        await self.choose()
        self.clock.advance(20)
        await self.refresh()
        self.assertFalse(self.csv("choices")[1:])
        self.assertNotIn("잠시 둘 후보", (self.output / (day.day + ".html")).read_text())

    async def test_opening_the_show_and_resaving_unchanged_candidates_keep_the_actual_start(self):
        self.enable()
        self.clock.advance(-601)
        track = self.recording("abcdefghijk", "원곡 가수")
        choice = (track, "도입부에 나오는 피아노")
        await self.choose(choice)

        async def evidence():
            await self.refresh()
            return self.csv("choices")[1][10:]

        self.assertEqual(await evidence(), ["", ""])
        self.clock.advance(1)
        self.assertEqual(await evidence(), ["0", ""])
        self.finish(self.start(kind=SegmentKind.TRACK, track_id=track))
        before = await evidence()
        self.assertEqual(before, ["1", "2026-12-13 18:00:00 +0900"])
        await self.choose(choice)
        self.assertEqual(await evidence(), before)
        await self.choose((track, "다음 순서에서 다시 들려줄 이유"))
        self.assertEqual(await evidence(), ["0", ""])

    async def test_actual_playlist_and_spoken_words_use_airtime_credits(self):
        self.enable()
        track = self.store.upsert_track(track_id="abcdefghijk", source=TrackSource.YOUTUBE, artist="밴드",
                                        title="원래 곡", seconds=161, url="https://www.youtube.com/watch?v=abcdefghijk")
        intro = self.start(text="곡 소개입니다.")
        self.finish(intro)
        song = self.start(kind=SegmentKind.TRACK, seconds=161, track_id=track["id"], title="선곡")
        self.store.attach_intro(song, intro)
        self.finish(song, 161)
        self.store.db.execute("UPDATE tracks SET title='수정된 제목', url='https://example.org/do-not-copy' WHERE id=?",
                              (track["id"],))
        self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                   duration=7, text="아직 비공개", now=self.clock())
        await self.refresh()
        playlist = str(self.csv("playlist"))
        self.assertIn("곡 소개입니다.", playlist)
        self.assertIn("원래 곡", playlist)
        self.assertIn("https://www.youtube.com/watch?v=abcdefghijk", playlist)
        self.assertNotIn("do-not-copy", playlist)
        self.assertNotIn("수정된 제목", playlist)
        self.assertNotIn("아직 비공개", (self.output / "index.html").read_text())

    async def test_finished_script_separates_review_delivery_from_time_in_the_audio_queue(self):
        self.enable()
        desk = self.air.scripts
        await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.AD_LIB, text="앞선 발언")
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.SCRIPTED,
                                     text="환승할 때 뛸 필요가 없어졌대요.")
        script = draft["script_id"]
        original = draft["delivery"]["delivery_id"]
        first = desk._get(script)["review_event_id"]
        self.store.mark_signal_delivered(original, first, self.clock.advance(.125))
        replacement = desk.redispatch("host-a", script, 1, original)
        delivery = replacement["delivery"]["delivery_id"]
        grant = desk._get(script)["review_event_id"]
        self.assertNotEqual(grant, first)
        self.store.mark_signal_delivered(delivery, grant, self.clock.advance(.25))
        self.clock.advance(2.625)
        await desk.review("news-ed", script, 1, Verdict.APPROVE, "사실 확인", None, grant, lambda: None)
        self.clock.advance(5)
        await self.air.tick()
        await self.refresh()
        self.assertEqual([row[5] for row in self.csv("spoken")[1:]], ["앞선 발언"])
        self.clock.advance(8)
        await self.air.tick()
        await self.refresh()
        current, earlier = self.csv("spoken")[1:]
        self.assertEqual(current[8:], ["1", "0.125", "0.25", "2.625", "5.0"])
        self.assertEqual(earlier[8:], ["", "", "", "", ""])
        self.assertNotIn(grant, (self.output / "index.html").read_text())

        # A withdrawn or unrelated review cannot supply the invitation times.
        db = self.store.db
        db.execute("UPDATE signals SET receipt_id='superseded' WHERE id=?", (delivery,))
        await self.refresh()
        self.assertEqual(self.csv("spoken")[1][8:], ["1", "", "", "", "5.0"])
        db.execute("UPDATE segments SET created_at=started_at+1 WHERE id="
                   "(SELECT voice_segment_id FROM radio_scripts WHERE script_id=?)", (script,))
        await self.refresh()
        self.assertEqual(self.csv("spoken")[1][8:], ["", "", "", "", ""])

    def solo_station(self):
        self.enable()
        self.station.write_text(self.schedule.replace('host = "host-a"\npanelists = ["guest-c", "guest-d"]',
                                                     'host = "host-a"'))
        self.cfg.reload_strict()

    async def story_plan(self, slot, count):
        brief = (await self.call(args={"action": "brief", **slot}))["structuredContent"]
        result = await self.call(args={"action": "prepare", **slot, "body": "늦게 도착한 편지를 다룹니다.",
                                       "brief_revision": brief["brief_revision"], "story_after_songs": count})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["brief_revision"]

    async def approve_line(self, words, **kwargs):
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.SCRIPTED,
                                     text=words, **kwargs)
        desk, script = self.air.scripts, draft["script_id"]
        grant = desk._get(script)["review_event_id"]
        await desk.review("news-ed", script, 1, Verdict.APPROVE, None, None, grant, lambda: None)
        await self.air.tick()
        return desk._get(script)["voice_segment_id"]

    async def test_solo_plan_changes_without_rewriting_completed_speech(self):
        self.solo_station()
        revision = await self.story_plan(self.slot, 3)
        await self.story_plan({**self.slot, "slot_start": self.slot["slot_start"] + 86400}, 2)
        await self.approve_line("봉투에 보내지 않았다고 적었어요.")
        await self.refresh()
        # Lounge has a panel. The main host is still speaking.
        row, = self.csv("solo")[1:]
        self.assertEqual(row, ["main", "18:00:00", "20:00:00", "Evening Talk", "Host Alpha", "3", "0", "0", ""])
        tomorrow = (self.output / "tomorrow.html").read_text()
        self.assertIn("2곡", tomorrow)
        self.assertNotIn("원고 0편", tomorrow)
        self.clock.advance(8)
        await self.air.tick()
        await self.refresh()
        self.assertEqual(self.csv("solo")[1][5:], ["3", "1", "8.0", "18:10:00"])
        self.assertNotIn("story_after_songs", str(self.air.public_on_air("main")))
        changed = await self.call(args={"action": "withdraw_brief", **self.slot, "brief_revision": revision})
        self.assertFalse(changed["isError"], changed)
        await self.refresh()
        self.assertEqual(self.csv("solo")[1][5:], ["", "1", "8.0", "18:10:00"])
        self.assertNotIn("이야기 차례", (self.output / "index.html").read_text())
        self.station.write_text(self.station.read_text().replace("Evening Talk", "Replacement"))
        self.cfg.reload_strict()
        await self.refresh()
        self.assertEqual(self.csv("solo")[1][6:], ["0", "0", ""])

    async def test_solo_counts_ignore_an_interruption_and_a_completed_song_intro(self):
        self.solo_station()
        interrupted = await self.approve_line("돌아온 봉투에 글자가 남아 있네요.")
        self.clock.advance(3)
        self.store.finish_segment(interrupted, SegmentStatus.SKIPPED, self.clock())
        self.assertIsNone(self.store.current_segment())
        track = self.recording("abcdefghijk", "여울")
        await self.approve_line("여울의 같은 제목입니다.", track_id=track)
        self.clock.advance(8)
        await self.air.tick()
        await self.refresh()
        self.assertEqual(self.csv("spoken")[1][5], "여울의 같은 제목입니다.")
        self.assertEqual(self.csv("solo")[1][5:], ["", "0", "0", ""])

    async def test_clock_correction_keeps_completed_dialogue_and_credited_intro(self):
        self.enable()
        thread = "c" * 64
        question = self.start(thread_id=thread, text="첫 장면은 어땠나요?")
        ask = self.store.create_panel_ask(ask_segment_id=question, guest="guest-c", prompt="질문", now=self.clock())
        self.finish(question)
        self.clock.advance(-18)
        reply = self.start(thread_id=thread, is_panel=True, speaker="guest-c", text="눈이 내렸어요.")
        self.store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=reply, now=self.clock())
        self.finish(reply)
        await self.refresh()
        self.assertEqual(len(self.csv("dialogue")), 1)
        self.clock.advance(10)
        await self.refresh()
        self.assertEqual(len(self.csv("dialogue")), 2)
        pair = self.csv("dialogue")[1]
        self.assertEqual((pair[4], pair[7], pair[8]), ("첫 장면은 어땠나요?", "눈이 내렸어요.", ""))

        track = self.store.upsert_track(track_id="abcdefghijk", source=TrackSource.YOUTUBE, artist="밴드",
                                        title="겨울", seconds=161)
        intro = self.start(text="겨울입니다.")
        self.finish(intro)
        self.clock.advance(-3)
        song = self.start(kind=SegmentKind.TRACK, seconds=161, track_id=track["id"], title="선곡")
        self.store.attach_intro(song, intro)
        await self.refresh()
        self.assertNotIn("겨울입니다.", str(self.csv("playlist")))
        self.clock.advance(3)
        await self.refresh()
        self.assertIn("겨울입니다.", str(self.csv("playlist")))

    async def test_reply_is_not_dialogue_until_both_voices_finish(self):
        self.enable()
        thread = "a" * 64
        first = self.start(thread_id=thread, text="질문을 받으셨나요?")
        ask = self.store.create_panel_ask(ask_segment_id=first, guest="guest-c", prompt="녹음 밖 요청", now=self.clock())
        self.finish(first)
        second = self.start(thread_id=thread, is_panel=True, speaker="guest-c", text="이렇게 답하겠습니다.")
        self.store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=second, now=self.clock())
        await self.refresh()
        self.assertEqual(len(self.csv("dialogue")), 1)
        self.assertNotIn("이렇게 답하겠습니다.", (self.output / "index.html").read_text())
        self.finish(second)
        await self.refresh()
        dialogue = self.csv("dialogue")
        self.assertEqual(len(dialogue), 2)
        self.assertIn("질문을 받으셨나요?", dialogue[1])
        self.assertIn("이렇게 답하겠습니다.", dialogue[1])
        self.assertNotIn("녹음 밖 요청", str(dialogue))

    async def returning_host(self, *, early=False, intervening_channel=None):
        self.enable()
        opening = await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.AD_LIB,
                                       text="평일 점심은 손님이 더 바빠요.", ask_guest="guest-c")
        ask = opening["panel_ask"]
        answer = await self.air.panel_reply(actor="guest-c", ask_id=ask["ask_id"], decision="accept",
                                            text="밖에서 줄 서는 사람은요?", consent=True)
        self.clock.advance(8)
        await self.air.tick()
        reply = answer["segment"]["id"]
        self.assertEqual(self.store.current_segment()["id"], reply)
        words = "저는 문 앞의 줄을 잊고 있었네요."
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.SCRIPTED,
                                     thread_id=ask["thread_id"], no_reply=True, text=words)
        desk, script = self.air.scripts, draft["script_id"]
        event = desk._get(script)["review_event_id"]

        async def approve():
            await desk.review("news-ed", script, 1, Verdict.APPROVE, None, None, event, lambda: None)

        if early:
            await approve()
            self.assertEqual(self.store.current_segment()["id"], reply)
        self.clock.advance(8)
        if not early:
            await self.air.tick()
            self.clock.advance(7.25)
        if intervening_channel:
            other = self.store.enqueue_segment(channel=intervening_channel, kind=SegmentKind.SPOT,
                                               duration=1, now=self.clock())
            self.assertTrue(self.store.start_segment(other["id"], self.clock()))
            self.clock.advance(.125)
            self.store.finish_segment(other["id"], SegmentStatus.SKIPPED, self.clock())
        if not early:
            await approve()
        await self.air.tick()
        self.assertEqual(self.store.get_segment(reply)["status"], "finished")
        self.assertEqual(self.store.current_segment()["text"], words)
        return words

    async def test_dialogue_adds_the_return_only_after_it_airs_and_times_it_from_the_reply(self):
        words = await self.returning_host()
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][9:], [""] * 4)
        self.clock.advance(8)
        await self.air.tick()
        await self.refresh()
        row = self.csv("dialogue")[1]
        # The idle channel starts the late recording immediately, before the next tick.
        self.assertEqual(row[9:], ["18:10:23", words, "7.25", "7.25"])
        self.assertEqual((row[4], row[7]), ("평일 점심은 손님이 더 바빠요.", "밖에서 줄 서는 사람은요?"))
        self.assertEqual(self.csv("spoken")[1][5], words)

    async def test_early_recording_and_an_intervening_start_are_distinct(self):
        words = await self.returning_host(early=True, intervening_channel="lounge")
        self.clock.advance(8)
        await self.air.tick()
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][10:], [words, "0.125", "-8.0"])

    async def test_interrupted_spot_on_this_channel_breaks_adjacency(self):
        words = await self.returning_host(intervening_channel="main")
        self.clock.advance(8)
        await self.air.tick()
        # The clock has moved back. By timestamp this spot would appear BEFORE
        # the guest, but it really started between the guest and presenter.
        self.store.db.execute(
            """UPDATE segments SET started_at=(SELECT started_at-1 FROM segments WHERE is_panel=1)
               WHERE channel='main' AND kind='spot' AND status='skipped'""")
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][9:], [""] * 4)
        self.assertEqual(self.csv("spoken")[1][5], words)

    async def test_another_programme_or_thread_cannot_supply_the_host_return(self):
        await self.returning_host()
        started = self.store.current_segment()
        self.clock.advance(8)
        await self.air.tick()
        for field in ("speaker", "thread_id", "programme_key"):
            with self.subTest(field=field):
                self.store.db.execute(f"UPDATE segments SET {field}='elsewhere' WHERE id=?", (started["id"],))
                await self.refresh()
                self.assertEqual(self.csv("dialogue")[1][9:], [""] * 4)
                self.store.db.execute(f"UPDATE segments SET {field}=? WHERE id=?", (started[field], started["id"]))

    async def test_overlap_preserves_sequence_but_does_not_report_a_negative_gap(self):
        words = await self.returning_host()
        start = self.store.current_segment()["started_at"]
        self.clock.advance(8)
        await self.air.tick()
        self.store.db.execute("UPDATE segments SET ends_at=? WHERE is_panel=1", (start + .25,))
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][10:], [words, "", ""])

    async def test_clock_reversal_before_start_hides_registration_but_keeps_the_return(self):
        words = await self.returning_host()
        segment = self.store.current_segment()["id"]
        self.clock.advance(8)
        await self.air.tick()
        self.store.db.execute("UPDATE segments SET created_at=started_at+1 WHERE id=?", (segment,))
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][10:], [words, "7.25", ""])
        self.assertEqual(self.csv("spoken")[1][8:], [""] * 5)

    async def test_private_book_is_escaped_and_no_recordings_are_archived(self):
        self.enable()
        station = 'Studio "East" & <i>West</i>'
        self.station.write_text(self.schedule.replace('"Unified Station"', json.dumps(station)))
        self.cfg.reload_strict()
        note = "=1+1 <script>notExecuted()</script>"
        await self.prepare(note)
        recording = "f" * 64 + ".mp3"
        clip = StationClip('겨울 "행사" & <img src=x>', "처음 듣는 겨울", "station-" + recording,
                           13, None, Rotation("promo", months=(12,)))
        expired = StationClip("지난 행사", "지난 소식", "gone.mp3", 90, 9, Rotation("original", months=(11,)))
        self.air.breaks = StationBreaks(self.root, [clip, expired])
        # A historical entry can outlive its channel. Treat its filter value as untrusted.
        old = 'old"&<br>'
        song = self.start(kind=SegmentKind.TRACK, track_id=self.recording("abcdefghijk", "원곡 가수"))
        self.finish(song)
        self.store.db.execute("UPDATE segments SET channel=? WHERE id=?", (old, song))
        await self.refresh()
        local = DeskDocument((self.output / "index.html").read_text(encoding="utf-8"))
        self.assertIn("'" + note, [row[16] for row in self.csv("programmes")[1:]])
        with ZipFile(self.output / (self.day + ".zip")) as z:
            self.assertIsNone(z.testzip())
            html = z.read("index.html").decode("utf-8")
            self.assertNotIn("../station-breaks/", html)
            archived = DeskDocument(html)
            self.assertEqual({Path(f).suffix for f in z.namelist()}, {".csv", ".html"})
        for edition, desk in (("local", local), ("archive", archived)):
            with self.subTest(edition=edition):
                self.assertEqual(desk.root.findtext("head/title"), f"{self.day} · {station} 오늘의 방송 준비실")
                self.assertCountEqual(desk.stats, [("시간대", 2), ("취재 후보·추천", 1), ("완료한 대화", 0), ("시작한 곡", 1)])
                self.assertEqual(desk.headings("playlist"), [(old, "같은 제목")])
                options = desk.root.findall(".//select[@id='where']/option")
                self.assertEqual([(o.attrib["value"], o.text) for o in options],
                                 [("", "모든 채널"), ("lounge", "LOUNGE"), ("main", "MAIN"), (old, old.upper())])
                self.assertEqual(desk.headings("breaks"), [("main lounge", clip.title)])
                self.assertIsNone(desk.tabs["breaks"][0].find(".//img"))
                brief, = desk.root.findall(".//p[@class='brief']")
                self.assertEqual(brief.text, note)
                self.assertFalse(list(brief))
        player, = local.root.findall(".//audio")
        self.assertIs(local.tabs["breaks"][0].find("div/audio"), player)
        self.assertEqual(player.attrib, {"controls": "", "preload": "none", "aria-label": clip.title,
                                         "src": "../station-breaks/" + recording})
        self.assertFalse(archived.root.findall(".//audio"))
        self.assertFalse(source("javascript:alert(0)"))
        self.assertFalse(source("https://user:pw@example.org/foo"))
        self.assertFalse(source("file:///Users/test"))

    async def test_observer_only_and_failed_publication_preserve_previous_index(self):
        self.enable()
        before = self.store.db.total_changes
        await self.refresh()
        fixed = self.output / "index.html"
        initial = fixed.read_bytes()
        self.assertEqual(self.store.db.total_changes, before)
        with patch("daily_studio.render", side_effect=OSError):
            with self.assertRaises(OSError):
                await self.refresh()
        self.assertEqual(fixed.read_bytes(), initial)
        self.config.write_text('{"version":1,"enabled":false}')
        self.clock.advance(100)
        self.assertIsNone(await self.refresh())
        self.assertEqual(fixed.read_bytes(), initial)
        self.assertEqual(self.store.db.total_changes, before)

    async def test_rejects_linked_directory_and_insecure_config(self):
        self.enable()
        self.config.chmod(0o644)
        with self.assertRaises(ValueError):
            await self.refresh()
        self.enable()
        other = self.root / "other"
        other.mkdir(mode=0o700)
        self.output.symlink_to(other)
        with self.assertRaises(ValueError):
            await self.refresh()
        self.assertFalse(list(other.iterdir()))

    async def test_intervals_separate_played_spots_from_unaccounted_time(self):
        self.enable()
        self.finish(self.start(text="질문 드릴게요."))
        self.clock.advance(11.5)
        self.finish(self.start(kind=SegmentKind.SPOT, title="안내", speaker="station"))
        self.clock.advance(13.5)
        self.finish(self.start(text="다음은 신청곡입니다."))
        self.clock.advance(.125)
        await self.refresh()
        gap, = [row for row in self.csv("intervals")[1:] if row[0] == "main" and row[2] == "18:10:08"]
        self.assertEqual([float(s) for s in gap[4:7]], [33, 8, 25])
        self.assertEqual(gap[3], "18:10:41")
        # One break in the presenter's programme contains two distinct gaps.
        # The other channel has its own schedule and never started.
        self.assertEqual(self.unlogged("main"), [(0, 600, 600), (608, 619.5, 11.5),
                                                 (627.5, 641, 13.5), (649, 649.125, .125)])
        self.assertEqual(self.unlogged("lounge"), [(0, 649.125, 649.125)])

    def unlogged(self, channel, start=None, day=None):
        origin = self.slot["slot_start"] if start is None else start
        return sorted((datetime.fromisoformat(row[2]).timestamp() - origin,
                       datetime.fromisoformat(row[3]).timestamp() - origin, float(row[4]))
                      for row in self.csv("unlogged", day)[1:] if row[0] == channel)

    def private_invitation(self, *, review=True):
        line = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=12, speaker="host-a",
                                          thread_id="d" * 64, text="방송 전 녹음", now=self.clock())
        return self.store.create_panel_ask(ask_segment_id=line["id"], guest="guest-c", prompt="내부용 연출",
                                           review_before_air=review, now=self.clock())

    def submit_first_reply(self, ask, at):
        script = ask["reply_review_id"]
        self.store.db.execute(
            """INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision, state)
               VALUES(?, 'main', 'guest-c', 'show', '{}', 1, 'in_review')""", (script,))
        copy = json.dumps({"text": "비공개 답변", "panel_reply": {"ask_id": ask["id"]}}, ensure_ascii=False)
        self.store.db.execute(
            """INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at)
               VALUES(?, 1, ?, ?)""", (script, copy, at))

    def reply_gaps(self, channel="main", day=None):
        return [(float(g[4]), float(g[7]), float(g[8])) for g in self.csv("unlogged", day)[1:]
                if g[0] == channel and float(g[7]) > 0]

    async def test_only_the_part_between_playout_and_cancellation_is_waiting_for_a_first_draft(self):
        self.enable()
        item = self.start(kind=SegmentKind.SPOT, speaker="station", seconds=51.975)
        ask = self.private_invitation()
        self.finish(item, 51.975)
        self.clock.advance(128.032)
        self.store.finish_segment(ask["ask_segment_id"], SegmentStatus.CANCELLED, self.clock())
        self.clock.advance(19.293)
        self.finish(self.start(text="방송을 이어갑니다."))
        await self.refresh()
        self.assertEqual(self.reply_gaps(), [(147.325, 128.032, 128.032)])
        self.assertEqual(self.reply_gaps("lounge"), [])
        page = (self.output / "index.html").read_text()
        self.assertIn("답변 준비와 겹침 128.032초", page)
        self.assertNotIn("내부용 연출", page)

    async def test_two_invitations_share_elapsed_seconds_and_stop_at_the_observation(self):
        self.enable()
        first = self.private_invitation()
        self.clock.advance(6)
        second = self.private_invitation()
        self.clock.advance(3.5)
        self.submit_first_reply(first, self.clock())
        self.clock.advance(2.5)
        self.store.finish_segment(second["ask_segment_id"], SegmentStatus.CANCELLED, self.clock())
        self.clock.advance(4)
        await self.refresh()
        self.assertEqual(self.reply_gaps(), [(616, 16, 12)])
        with ZipFile(self.output / (self.day + ".zip")) as archive:
            for path in archive.namelist():
                blob = archive.read(path)
                for private in ("비공개 답변", "방송 전 녹음", "내부용 연출", first["id"], second["id"]):
                    self.assertNotIn(private.encode(), blob)
        self.clock.advance(4)
        self.store.resolve_panel_ask(first["id"], AskState.DECLINED, now=self.clock())
        self.private_invitation(review=False)
        self.clock.advance(20)
        await self.refresh()
        self.assertEqual(self.reply_gaps(), [(640, 20, 12)])

    async def test_missing_first_version_leaves_only_affected_gaps_undated(self):
        self.enable()
        invite = self.private_invitation()
        script = invite["reply_review_id"]
        self.clock.advance(10)
        self.submit_first_reply(invite, self.clock())
        self.clock.advance(10)
        self.store.db.execute("UPDATE radio_scripts SET revision=2 WHERE script_id=?", (script,))
        self.store.db.execute(
            """UPDATE radio_script_versions SET revision=2, submitted_at=? WHERE script_id=? AND revision=1""",
            (self.clock(), script))
        self.clock.advance(20)
        self.store.finish_segment(invite["ask_segment_id"], SegmentStatus.CANCELLED, self.clock())
        self.finish(self.start(text="Next"))
        self.private_invitation()
        self.clock.advance(5)
        await self.refresh()
        gaps = {float(g[4]): g[7:] for g in self.csv("unlogged")[1:] if g[0] == "main"}
        self.assertEqual(float(gaps[640][0]), 40)
        self.assertEqual(gaps[640][1], "")
        self.assertEqual(list(map(float, gaps[5])), [5, 5])
        page = (self.output / "index.html").read_text()
        self.assertIn("답변 준비와 겹침 40.000초 · 그중 첫 원고 전 확인 불가", page)
        self.assertIn("답변 준비와 겹침 45.000초 · 그중 첫 원고 전 확인 불가", page)
        self.assertNotIn("비공개 답변", page)
        self.assertNotIn(script, page)
        self.store.db.execute(
            """INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at)
               SELECT script_id, 1, copy_json, ? FROM radio_script_versions WHERE script_id=? AND revision=2""",
            (invite["created_at"] + 10, script))
        await self.refresh()
        self.assertEqual(sorted(self.reply_gaps()), [(5, 5, 5), (640, 40, 10)])
        self.assertIn("답변 준비와 겹침 45.000초 · 그중 첫 원고 전 15.000초",
                      (self.output / "index.html").read_text())

    async def test_reversed_draft_clock_cannot_count_as_preparation(self):
        self.enable()
        ask = self.private_invitation()
        self.submit_first_reply(ask, self.clock() - 1)
        self.clock.advance(20)
        await self.refresh()
        self.assertEqual(self.reply_gaps(), [])
        self.assertEqual(self.unlogged("main"), [(0, 620, 620)])

    async def test_late_cancellation_reopens_a_closed_day_without_new_audio_or_a_new_script(self):
        self.enable()
        ask = self.private_invitation()
        day = await self.refresh()
        self.clock.advance(day.end - self.clock() + 1)
        await self.refresh()
        self.assertTrue(self.reply_gaps(day=day.day))
        self.store.finish_segment(ask["ask_segment_id"], SegmentStatus.CANCELLED, ask["created_at"] + 37)
        await self.refresh()
        self.assertEqual([g[1:] for g in self.reply_gaps(day=day.day)], [(37, 37)])

    async def test_gaps_follow_the_union_after_a_clock_correction_and_an_immediate_skip(self):
        self.enable()
        self.finish(self.start(kind=SegmentKind.SPOT, speaker="station", seconds=30), 30)
        self.clock.advance(-24)
        self.finish(self.start(text="아직 방송국 안내와 시간이 겹칩니다."))
        self.clock.advance(20)
        cut = self.start(text="재생되지 않은 문장")
        self.store.finish_segment(cut, SegmentStatus.SKIPPED, self.clock())
        self.clock.advance(3)
        self.start(text="지금 재생 중입니다.")
        self.clock.advance(1)
        await self.refresh()
        self.assertEqual(self.unlogged("main"), [(0, 600, 600), (630, 637, 7)])
        self.assertEqual(sum(float(r[6]) for r in self.csv("intervals") if r[0] == "main"), 607)

    async def test_midnight_carries_the_furthest_end_without_counting_either_start_twice(self):
        self.enable()
        self.station.write_text(self.schedule.replace("start_hour = 18", "start_hour = 0"))
        self.cfg.reload_strict()
        midnight = self.cfg.station.broadcast_day(self.clock())[1]
        self.clock.advance(midnight - self.clock() - 5)
        self.finish(self.start(text="자정을 넘는 멘트입니다.", seconds=16), 16)
        self.clock.advance(-14)
        self.finish(self.start(kind=SegmentKind.SPOT, speaker="station"))
        self.clock.advance(8)
        today = await self.refresh()
        self.assertEqual(self.unlogged("main", midnight, today.day), [(11, 13, 2)])
        self.assertFalse(self.csv("air", today.day)[1:])

    async def test_damaged_yesterday_does_not_block_new_day(self):
        self.enable()
        first = await self.refresh()
        path = self.output / (self.day + ".zip")
        save = path.read_bytes()
        path.rename(self.root / "old.zip")
        path.symlink_to(self.root / "old.zip")
        self.clock.advance(first.end - self.clock())
        with self.assertLogs("radio.daily", level="WARNING"):
            second = await self.refresh()
        self.assertEqual(path.read_bytes(), save)
        self.assertIn(second.day, (self.output / "index.html").read_text())
        with ZipFile(self.output / (second.day + ".zip")) as archive:
            self.assertIn("programmes.csv", archive.namelist())

    async def test_retiming_a_finished_show_preserves_observed_hours_and_brief(self):
        self.enable()
        await self.prepare("지난 방송의 메모")
        await self.refresh()
        self.clock.advance(3 * 3600)
        self.station.write_text(self.schedule.replace("start_hour = 18", "start_hour = 19")
                               .replace("end_hour = 20", "end_hour = 21").replace("Evening Talk", "New Show"))
        self.cfg.reload_strict()
        await self.refresh()
        main, = [r for r in self.csv("programmes") if r[0] == "main"]
        self.assertEqual(main[1:4], ["18:00", "20:00", "Evening Talk"])
        self.assertEqual(main[16], "지난 방송의 메모")
        self.clock.advance(86400)
        tomorrow = await self.refresh()
        main, = [r for r in self.csv("programmes", tomorrow.day) if r[0] == "main"]
        self.assertEqual(main[1:4], ["19:00", "21:00", "New Show"])
        self.assertFalse(main[16])

    async def test_completed_substitute_keeps_their_brief_after_restart(self):
        self.enable()
        self.clock.advance(-901)
        result = await self.worker.call("lane_operator", {"tool": "radio_shifts", "arguments": {
            "action": "book", "channel": "main", "slot_index": 0, "host": "relief-e"}})
        self.assertEqual(result["structuredContent"]["status"], "confirmed")
        await self.prepare("대체 진행자의 메모")
        self.clock.advance(902)
        await self.air.tick()
        self.clock.advance(7200)
        await self.air.tick()
        await self.refresh()  # No prior edition or cache.
        main, = [r for r in self.csv("programmes") if r[0] == "main"]
        self.assertEqual(main[4], self.cfg.station.credits["relief-e"])
        self.assertEqual(main[16], "대체 진행자의 메모")

    async def test_late_retiming_never_charges_an_hour_to_two_shows(self):
        await self.check_late_retiming(19)

    async def test_backdated_replacement_lists_effective_hours_in_order(self):
        await self.check_late_retiming(17)

    async def check_late_retiming(self, planned_hour):
        self.enable()
        await self.prepare("먼저 진행한 회차")
        await self.refresh()
        self.clock.advance(7200)
        self.station.write_text(self.schedule.replace("start_hour = 18", f"start_hour = {planned_hour}")
                               .replace("end_hour = 20", "end_hour = 21").replace("Evening Talk", "New Show"))
        self.cfg.reload_strict()
        start = self.slot["slot_start"] + (planned_hour - 18) * 3600
        await self.prepare("변경된 회차", slot={**self.slot, "slot_start": start})
        await self.refresh()
        self.clock.advance(3600)
        day = await self.refresh()
        self.clock.advance(day.end - self.clock())
        await self.refresh()
        main = [r for r in self.csv("programmes") if r[0] == "main"]
        self.assertEqual([(r[1], r[2], r[16]) for r in main],
                         [("18:00", "20:00", "먼저 진행한 회차"), ("20:00", "21:00", "변경된 회차")])
        self.assertEqual(main[1][-1], f"{planned_hour}:00")
        self.assertEqual(sum(float(r[4]) for r in self.csv("intervals") if r[0] == "main"), 3 * 3600)
        self.assertEqual(self.unlogged("main"), [(0, 7200, 7200), (7200, 10800, 3600)])

    async def test_closure_waits_for_earlier_speech_across_a_midnight_clock_correction(self):
        self.enable()
        earlier = await self.refresh()
        self.clock.advance(earlier.end - self.clock() + 3)
        thread = "c" * 64
        q = self.start(thread_id=thread, text="먼저 한 질문")
        ask = self.store.create_panel_ask(ask_segment_id=q, guest="guest-c", prompt="질문", now=self.clock())
        self.finish(q)
        self.clock.advance(-21)
        reply = self.start(thread_id=thread, is_panel=True, speaker="guest-c", text="나중에 한 대답")
        self.store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=reply, now=self.clock())
        self.finish(reply)
        self.clock.advance(3)
        await self.refresh()
        self.assertEqual(len(self.csv("dialogue")), 1)
        self.clock.advance(125)
        await self.refresh()
        self.assertEqual(self.csv("dialogue")[1][4], "먼저 한 질문")
        self.assertEqual(self.csv("dialogue")[1][7], "나중에 한 대답")
        self.assertEqual(self.csv("dialogue")[1][8], "")

    async def test_clock_adjustment_keeps_air_order(self):
        self.enable()
        self.finish(self.start(text="먼저 한 말"))
        self.clock.advance(-17)
        self.finish(self.start(text="그 뒤에 한 말"))
        self.clock.advance(30)
        await self.refresh()
        self.assertEqual([row[5] for row in self.csv("spoken")[1:]], ["그 뒤에 한 말", "먼저 한 말"])

    async def test_substitute_between_last_refresh_and_midnight_owns_the_completed_slot(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        end = self.cfg.station.broadcast_day(self.clock())[1]
        self.clock.advance(end - self.clock() - 90)
        await self.refresh()
        self.clock.advance(30)
        result = await self.worker.call("lane_operator", {"tool": "radio_shifts", "arguments": {
            "action": "book", "channel": "main", "slot_index": 0, "host": "relief-e"}})
        self.assertEqual(result["structuredContent"]["status"], "confirmed")
        await self.prepare("마감 직전 인계")
        await self.air.tick()
        self.clock.advance(61)
        await self.air.tick()
        await self.refresh()
        main, = [r for r in self.csv("programmes") if r[0] == "main"]
        self.assertEqual(main[4], self.cfg.station.credits["relief-e"])
        self.assertEqual(main[16], "마감 직전 인계")

    async def test_private_presenter_reflection_does_not_reach_any_output(self):
        self.enable()
        private = "진행자 개인 회고"
        shift = self.store.upsert_shift(**self.slot, slot_end=self.slot["slot_start"] + 7200,
                                        show_title="Evening Talk", host="host-a", now=self.clock())
        line = self.start(text="이미 방송한 말")
        self.finish(line)
        self.store.db.execute(
            """INSERT INTO shift_reflections(shift_id,host,revision,voice_segment_id,observation,change)
               VALUES (?,?,1,?,?,?)""", (shift["id"], shift["host"], line, private, private))
        await self.refresh()
        self.assertIn("이미 방송한 말", (self.output / "index.html").read_text())
        self.assert_private(private)

    async def test_private_listener_request_does_not_reach_any_output(self):
        self.enable()
        private = "비공개 청취자 메모"
        seed_request(self.store, channel="main", listener_name=private, query_text=private, note=private,
                                        now=self.clock())
        await self.refresh()
        self.assert_private(private)

    def assert_private(self, private):
        for path in self.output.rglob("*"):
            if path.suffix == ".zip":
                with ZipFile(path) as z:
                    for name in z.namelist():
                        self.assertNotIn(private.encode(), z.read(name))
            elif path.is_file():
                self.assertNotIn(private.encode(), path.read_bytes())

    async def test_recover_last_minute_edit_and_voice_finishing_after_midnight(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        end = self.cfg.station.broadcast_day(self.clock())[1]
        self.clock.advance(end - self.clock() - 75)
        note = await self.prepare("마감 직전 철회")
        await self.refresh()
        self.assertIn("마감 직전 철회", str(self.csv("programmes")))
        self.clock.advance(60)
        response = await self.call(args={"action": "withdraw_brief", **self.slot,
                                         "brief_revision": note["brief_revision"]})
        self.assertFalse(response["isError"])
        self.clock.advance(11)
        voice = self.start(text="자정을 넘기는 끝인사")
        self.clock.advance(4)
        today = await self.refresh()
        self.assertNotIn("마감 직전 철회", str(self.csv("programmes")))
        self.assertNotIn("자정을 넘기는 끝인사", str(self.csv("spoken")))
        self.finish(voice, 4)
        await self.refresh()
        self.assertIn("자정을 넘기는 끝인사", str(self.csv("spoken")))
        self.assertNotIn("자정을 넘기는 끝인사", str(self.csv("spoken", today.day)))
        self.assertEqual(self.csv("air")[1][5], "finished")
        self.assertIn(today.day, (self.output / "index.html").read_text())

    def guest_line(self):
        thread = "e" * 64
        question = self.start(thread_id=thread, text="한 가지 물을게요.")
        ask = self.store.create_panel_ask(ask_segment_id=question, guest="guest-c", prompt="질문", now=self.clock())
        self.finish(question)
        reply = self.start(thread_id=thread, is_panel=True, speaker="guest-c", text="나중에 철회한 답변")
        self.store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=reply, now=self.clock())
        self.finish(reply)
        return ask["id"]

    async def test_late_guest_withdrawal_rebuilds_both_historical_copies(self):
        self.enable()
        ask = self.guest_line()
        yesterday = await self.refresh()
        self.clock.advance(yesterday.end - self.clock() + 2 * 86400)
        await self.refresh()
        self.assertIn("나중에 철회한 답변", str(self.csv("dialogue")))
        await self.air.panel_withdraw(actor="guest-c", ask_id=ask)
        await self.refresh()
        self.assertNotIn("나중에 철회한 답변", (self.output / (yesterday.day + ".html")).read_text())
        with ZipFile(self.output / (yesterday.day + ".zip")) as archive:
            for filename in archive.namelist():
                self.assertNotIn("나중에 철회한 답변", archive.read(filename).decode("utf-8"))
        self.assertNotIn("나중에 철회한 답변", (self.output / ".editions" / (yesterday.day + ".json")).read_text())

    async def test_reopen_after_clock_correction_rechecks_last_start_and_withdrawal(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        note = await self.prepare("자정 전에 거둔 메모")
        earlier = await self.refresh()
        self.clock.advance(earlier.end - self.clock() + 1)
        await self.refresh()
        self.clock.advance(-7)
        voice = self.start(text="시계가 돌아간 뒤 시작한 말")
        await self.refresh()
        result = await self.call(args={"action": "withdraw_brief", **self.slot,
                                       "brief_revision": note["brief_revision"]})
        self.assertFalse(result["isError"], result)
        self.finish(voice)
        await self.refresh()
        self.assertNotIn("자정 전에 거둔 메모", str(self.csv("programmes")))
        self.assertIn("시계가 돌아간 뒤 시작한 말", str(self.csv("spoken")))
        self.assertEqual(self.csv("air")[1][5], "finished")

    async def test_missing_close_receipts_are_safe_to_rebuild(self):
        self.enable()
        ask = self.guest_line()
        yesterday = await self.refresh()
        self.clock.advance(yesterday.end - self.clock() + 10)
        await self.refresh()
        await self.air.panel_withdraw(actor="guest-c", ask_id=ask)
        (self.output / ".editions" / "closed.json").write_text("{")
        with self.assertLogs("radio.daily", level="WARNING"):
            await self.refresh()
        self.assertNotIn("나중에 철회한 답변", str(self.csv("dialogue")))

    async def test_clock_correction_entirely_between_refreshes(self):
        self.enable()
        self.station.write_text(self.schedule.replace("end_hour = 20", "end_hour = 24"))
        self.cfg.reload_strict()
        note = await self.prepare("시계 보정 후 철회")
        earlier = await self.refresh()
        self.clock.advance(earlier.end - self.clock() + 1)
        await self.refresh()
        self.clock.advance(-20)
        result = await self.call(args={"action": "withdraw_brief", **self.slot,
                                       "brief_revision": note["brief_revision"]})
        self.assertFalse(result["isError"], result)
        self.finish(self.start(text="마감 뒤 새로 확인한 멘트"))
        self.clock.advance(20)
        await self.refresh()
        self.assertNotIn("시계 보정 후 철회", str(self.csv("programmes")))
        self.assertIn("마감 뒤 새로 확인한 멘트", str(self.csv("spoken")))

    async def test_late_review_without_audio_or_brief_change_reopens_the_correct_date(self):
        self.enable()
        day = await self.refresh()
        db = self.store.db
        db.execute("""INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision, state)
                      VALUES('late', 'main', 'host-a', 'show', '{}', 1, 'in_review')""")
        db.execute("""INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at)
                      VALUES('late', 1, '{}', ?)""", (day.end - 31,))
        self.clock.advance(day.end - self.clock() - 20)
        await self.refresh()
        self.assertEqual(self.csv("reviews")[1][4], "검수 대기")
        self.clock.advance(day.end - self.clock() + 1)
        await self.refresh()
        self.assertEqual(self.csv("reviews")[1][4], "판정 없음")
        self.assertEqual(self.csv("reviews")[1][-1], "")
        db.execute("""UPDATE radio_script_versions SET reviewer='desk', decision='revise',
                      feedback='발언 출처를 확인해 주세요', reviewed_at=? WHERE script_id='late'""", (day.end - 4,))
        await self.refresh()
        self.assertIn("발언 출처를 확인해 주세요", str(self.csv("reviews")))

    async def test_another_dates_closure_cannot_hide_a_withdrawal(self):
        self.enable()
        ask = self.guest_line()
        day = await self.refresh()
        self.clock.advance(day.end - self.clock() + 1)
        next_day = await self.refresh()
        self.clock.advance(next_day.end - self.clock() + 1)
        await self.refresh()
        index = self.output / ".editions" / "closed.json"
        entries = json.loads(index.read_bytes())
        entries[day.day] = entries[next_day.day]
        entries[next_day.day] = [day.start, 10**24, [], "bad"]
        index.write_text(json.dumps(entries))
        await self.air.panel_withdraw(actor="guest-c", ask_id=ask)
        await self.refresh()
        self.assertNotIn("나중에 철회한 답변", str(self.csv("dialogue")))
        self.assertEqual(json.loads(index.read_bytes())[next_day.day][:2], [next_day.start, next_day.end])

    async def change_during_compression(self, change):
        started, resume = asyncio.Event(), threading.Event()
        loop, render = asyncio.get_running_loop(), daily_studio.render

        def hold(*args, program):
            loop.call_soon_threadsafe(started.set)
            resume.wait()
            return render(*args, program=program)

        with patch.object(daily_studio, "render", side_effect=hold):
            task = asyncio.create_task(self.refresh())
            task.add_done_callback(lambda _: started.set())
            try:
                await started.wait()
                if task.done():
                    await task
                    self.fail("No page was assembled")
                await change()
            finally:
                resume.set()
                await task

    async def test_guest_withdrawal_during_compression_is_rechecked(self):
        self.enable()
        ask = self.guest_line()
        await self.change_during_compression(lambda: self.air.panel_withdraw(actor="guest-c", ask_id=ask))
        self.assertNotIn("나중에 철회한 답변", str(self.csv("spoken")))
        self.assertNotIn("나중에 철회한 답변", str(self.csv("dialogue")))

    async def test_selection_swap_during_compression_reaches_the_page_and_export(self):
        self.enable()
        song = self.recording("abcdefghijk", "원곡 가수")
        await self.choose((song, "바꾸기 전 이유"))
        await self.change_during_compression(lambda: self.choose((song, "다시 쓴 이유")))
        self.assertEqual(self.csv("choices")[1][9], "다시 쓴 이유")
        self.assertNotIn("바꾸기 전 이유", (self.output / "index.html").read_text())

    async def test_next_desk_is_a_private_preview_and_becomes_the_live_desk_at_midnight(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        await self.prepare("오늘만 기록할 질문")
        await self.prepare("내일 진행 방향 <한 가지>", slot=slot)
        await self.prepare("모레 관찰할 차이", slot={**slot, "slot_start": slot["slot_start"] + 86400})
        unseen = self.store.db.total_changes
        today = await self.refresh()
        preview = self.output / "tomorrow.html"
        self.assertEqual(preview.stat().st_mode & 0o777, 0o600)
        local = DeskDocument((self.output / "index.html").read_text(encoding="utf-8"))
        self.assertIn("tomorrow.html", [a.attrib["href"] for a in local.root.findall(".//div[@class='actions']/a")])
        tomorrow = preview.read_text()
        self.assertIn("내일 진행 방향 &lt;한 가지&gt;", tomorrow)
        self.assertIn("Lounge Hour", tomorrow)
        self.assertNotIn("오늘만 기록할 질문", tomorrow)
        self.assertNotIn("모레 관찰할 차이", tomorrow)
        self.assertNotIn("New edition 1", tomorrow)
        self.assertNotIn("2026-12-14.zip", tomorrow)
        self.assertFalse((self.output / "2026-12-14.html").exists())
        self.assertFalse((self.output / ".editions" / "2026-12-14.json").exists())
        with ZipFile(self.output / (today.day + ".zip")) as archive:
            files = {name: archive.read(name).decode("utf-8") for name in archive.namelist()}
        archived = DeskDocument(files["index.html"])
        self.assertNotIn("tomorrow.html", [a.get("href") for a in archived.root.iter("a")])
        for contents in files.values():
            self.assertNotIn("내일 진행 방향", contents)
            self.assertNotIn("tomorrow.html", contents)
        self.assertEqual(self.store.db.total_changes, unseen)
        self.assertFalse(self.voice.calls)
        self.clock.advance(today.end - self.clock())
        await self.refresh()
        self.assertIn("내일 진행 방향", (self.output / "index.html").read_text())
        self.assertNotIn("내일 진행 방향", preview.read_text())
        self.assertIn("모레 관찰할 차이", preview.read_text())

    async def test_preview_follows_reassignment_and_withdrawal(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        preview = self.output / "tomorrow.html"

        async def check_preview(title, *, prepared=0, missing=False, withdrawn=False):
            before = self.store.db.total_changes
            await self.refresh()
            self.assertEqual(self.store.db.total_changes, before)
            desk = DeskDocument(preview.read_text(encoding="utf-8"))
            self.assertEqual(desk.root.find("body").attrib["class"], "preview")
            main, lounge = ("main", title), ("lounge", "Lounge Hour")
            self.assertCountEqual(desk.headings("programmes"), [main, lounge])
            self.assertCountEqual(desk.headings("missing"), [main, lounge] if missing else [lounge])
            self.assertEqual("withdrawn" in desk.tabs, withdrawn)
            if withdrawn:
                self.assertEqual(desk.headings("withdrawn"), [main])
            self.assertCountEqual(desk.stats, [("채널", 2), ("편성", 2), ("메모 있음", prepared),
                                               ("메모 필요", len(desk.tabs["missing"]))])
            card, = [c for c in desk.tabs["programmes"] if c.attrib["data-ch"] == "main"]
            return card

        await check_preview("Evening Talk", missing=True)
        saved = await self.prepare("예전 진행자의 취재 메모", slot=slot)
        prepared = await check_preview("Evening Talk", prepared=1)
        self.assertEqual(prepared.findtext("div/p[@class='brief']"), "예전 진행자의 취재 메모")
        self.station.write_text(self.schedule.replace("Evening Talk", "Replacement"))
        self.cfg.reload_strict()
        replacement = await check_preview("Replacement", missing=True)
        self.assertEqual(replacement.findtext("summary/span[@class='info']/small"),
                         "20:00까지 · Host Alpha · 예정 · 편성 변경 · 새 메모 필요")
        self.assertNotIn("예전 진행자의 취재 메모", preview.read_text())
        self.station.write_text(self.schedule)
        self.cfg.reload_strict()
        reply = await self.call(args={"action": "withdraw_brief", **slot, "brief_revision": saved["brief_revision"]})
        self.assertFalse(reply["isError"])
        await check_preview("Evening Talk", withdrawn=True)
        self.assertNotIn("예전 진행자의 취재 메모", preview.read_text())
        self.station.write_text(self.schedule.replace("Evening Talk", "Replacement"))
        self.cfg.reload_strict()
        await self.prepare("바뀐 회차의 메모", slot=slot)
        self.station.write_text(self.schedule)
        self.cfg.reload_strict()
        await check_preview("Evening Talk", withdrawn=True)
        self.assertNotIn("바뀐 회차의 메모", preview.read_text())
        self.assertNotIn("예전 진행자의 취재 메모", preview.read_text())

    async def test_preview_preserves_writers_sections_and_only_links_plain_https_references(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        await self.prepare('〔첫 질문〕<연결> 〔다시 볼 자료〕https://example.org/a?x=1&y=2 '
                           'https://name@example.org/a javascript:bad() 〔<b>〕', slot=slot)
        await self.refresh()
        html = (self.output / "tomorrow.html").read_text()
        self.assertIn("〔첫 질문〕", html)
        self.assertIn("〔&lt;b&gt;〕", html)
        self.assertIn("&lt;연결&gt;", html)
        self.assertIn('href="https://example.org/a?x=1&amp;y=2"', html)
        self.assertNotIn('href="https://name@', html)
        self.assertNotIn('href="javascript:', html)

    async def test_bad_preview_target_cannot_overwrite_another_file_or_block_today(self):
        self.enable()
        self.output.mkdir(mode=0o700)
        other = self.root / "private.txt"
        other.write_text("원본")
        (self.output / "tomorrow.html").symlink_to(other)
        await self.prepare("정규 방송 기록")
        await self.refresh()
        self.assertEqual(other.read_text(), "원본")
        self.assertIn("정규 방송 기록", (self.output / "index.html").read_text())

    async def test_new_roster_during_preview_render_cannot_publish_displaced_copy(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        await self.prepare("이전 회차의 메모", slot=slot)
        render = daily_studio.render_preview

        def change_cast(edition, *, program):
            html = render(edition, program=program)
            self.station.write_text(self.schedule.replace("Evening Talk", "New booking"))
            return html

        with patch.object(daily_studio, "render_preview", side_effect=change_cast):
            await self.refresh()
        preview = (self.output / "tomorrow.html").read_text()
        self.assertNotIn("이전 회차의 메모", preview)
        self.assertIn("New booking", preview)

    async def test_withdrawal_survives_a_failed_write_of_todays_archive(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        note = await self.prepare("미리 작성한 제작 메모", slot=slot)
        await self.refresh()
        preview = self.output / "tomorrow.html"
        self.assertIn("미리 작성한 제작 메모", preview.read_text())
        reply = await self.call(args={"action": "withdraw_brief", **slot, "brief_revision": note["brief_revision"]})
        self.assertFalse(reply["isError"])
        with patch.object(daily_studio, "render", side_effect=OSError):
            with self.assertRaises(OSError):
                await self.refresh()
        self.assertNotIn("미리 작성한 제작 메모", preview.read_text())

    async def change_during_preview_flush(self, change):
        started, resume = asyncio.Event(), threading.Event()
        loop = asyncio.get_running_loop()
        render, sync = daily_studio.render_preview, daily_studio.os.fsync
        preview = threading.Event()

        def rendered(edition, *, program):
            raw = render(edition, program=program)
            preview.set()
            return raw

        def hold(fd):
            sync(fd)
            if preview.is_set() and not resume.is_set():
                loop.call_soon_threadsafe(started.set)
                resume.wait()

        with patch.object(daily_studio, "render_preview", side_effect=rendered), patch.object(
                daily_studio.os, "fsync", side_effect=hold):
            task = asyncio.create_task(self.refresh())
            task.add_done_callback(lambda _: started.set())
            try:
                await started.wait()
                self.assertFalse(task.done())
                await change()
            finally:
                resume.set()
                await task
        return (self.output / "tomorrow.html").read_text()

    async def test_booking_accepted_during_preview_flush_replaces_the_original_cast(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        await self.choose((self.recording("abcdefghijk", "원곡 가수"), "대타 전의 선곡"), slot=slot)
        await self.prepare("원 진행자만의 준비", slot=slot)

        async def book():
            result = await self.worker.call("lane_operator", {"tool": "radio_shifts", "arguments": {
                "action": "book", "channel": "main", "slot_index": 0, "date": "2026-12-14", "host": "relief-e"}})
            self.assertEqual(result["structuredContent"]["status"], "confirmed")

        page = await self.change_during_preview_flush(book)
        self.assertNotIn("원 진행자만의 준비", page)
        self.assertNotIn("대타 전의 선곡", page)
        self.assertIn(self.cfg.station.credits["relief-e"], page)

    async def test_tomorrows_candidates_do_not_leak_into_today_or_survive_a_clear_during_flush(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        await self.choose((self.recording("abcdefghijk", "원곡 가수"), "내일의 첫 곡 후보"), slot=slot)
        await self.refresh()
        self.assertIn("내일의 첫 곡 후보", (self.output / "tomorrow.html").read_text())
        self.assertFalse(self.csv("choices")[1:])
        self.assertNotIn("내일의 첫 곡 후보", (self.output / "index.html").read_text())
        page = await self.change_during_preview_flush(lambda: self.choose(slot=slot))
        self.assertNotIn("내일의 첫 곡 후보", page)

    async def test_withdrawn_during_preview_flush_never_reaches_the_new_page(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        note = await self.prepare("저장하는 동안 철회", slot=slot)

        async def withdraw():
            result = await self.call(args={"action": "withdraw_brief", **slot,
                                           "brief_revision": note["brief_revision"]})
            self.assertFalse(result["isError"])

        self.assertNotIn("저장하는 동안 철회", await self.change_during_preview_flush(withdraw))

    async def test_new_booking_of_same_substitute_cannot_use_the_released_copy(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}

        async def book(host):
            result = await self.worker.call("lane_operator", {"tool": "radio_shifts", "arguments": {
                "action": "book", "channel": "main", "slot_index": 0, "date": "2026-12-14", "host": host}})
            self.assertEqual(result["structuredContent"]["status"], "confirmed")

        await book("relief-e")
        await self.prepare("첫 섭외의 비공개 취재", slot=slot)
        await self.refresh()
        self.assertIn("첫 섭외의 비공개 취재", (self.output / "tomorrow.html").read_text())

        async def rebook():
            await book("host-a")
            await book("relief-e")

        page = await self.change_during_preview_flush(rebook)
        self.assertNotIn("첫 섭외의 비공개 취재", page)
        self.assertIn(self.cfg.station.credits["relief-e"], page)

    async def test_publisher_removed_during_preview_flush_removes_excerpt_links(self):
        from test_radio_report_excerpt import REPORT, SOURCE
        self.enable()
        policy = self.root / "report-sources.json"
        policy.write_text(json.dumps({"publishers": {"report.example.org": SOURCE}}))
        self.air.briefs.allow_youtube = True
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        original = await self.call(args={"action": "brief", **slot})
        excerpt = {**REPORT, "publisher": SOURCE, "listener_playback": False}
        with patch("report_excerpt.verify", return_value=excerpt):
            result = await self.call(args={"action": "prepare", **slot, "body": "다음 날 확인할 전시",
                                           "brief_revision": original["structuredContent"]["brief_revision"],
                                           "excerpt": REPORT})
            self.assertFalse(result["isError"])
        await self.refresh()
        self.assertIn(REPORT["transcript_url"], (self.output / "tomorrow.html").read_text())

        async def remove():
            policy.unlink()

        page = await self.change_during_preview_flush(remove)
        self.assertIn("다음 날 확인할 전시", page)
        self.assertNotIn(REPORT["transcript_url"], page)

    async def test_two_withdrawals_during_preview_do_not_leave_the_old_bookmark(self):
        self.enable()
        first = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        second = {**first, "channel": "lounge"}
        notes = [(first, await self.prepare("첫 비공개 원고", slot=first)),
                 (second, await self.prepare("둘째 비공개 원고", slot=second))]
        await self.refresh()
        preview = self.output / "tomorrow.html"
        self.assertIn("첫 비공개 원고", preview.read_text())
        self.assertIn("둘째 비공개 원고", preview.read_text())
        loop = asyncio.get_running_loop()
        render = daily_studio.render_preview

        def withdraw(edition, *, program):
            html = render(edition, program=program)
            slot, note = notes.pop(0)
            response = asyncio.run_coroutine_threadsafe(self.call(args={
                "action": "withdraw_brief", **slot, "brief_revision": note["brief_revision"],
            }), loop).result(timeout=5)
            self.assertFalse(response["isError"])
            return html

        with patch.object(daily_studio, "render_preview", side_effect=withdraw):
            await self.refresh()
        self.assertFalse(notes)
        self.assertNotIn("비공개 원고", preview.read_text())
        self.assertIn('href="index.html"', preview.read_text())
        self.assertIn('href="tomorrow.html"', preview.read_text())
        await self.refresh()
        self.assertIn("메모 없는 회차", preview.read_text())
        self.assertNotIn("비공개 원고", preview.read_text())

    async def test_day_change_while_rendering_clears_withdrawn_copy_until_next_refresh(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        note = await self.prepare("철회한 자정 원고", slot=slot)
        today = await self.refresh()
        preview = self.output / "tomorrow.html"
        self.assertIn("철회한 자정 원고", preview.read_text())
        reply = await self.call(args={"action": "withdraw_brief", **slot, "brief_revision": note["brief_revision"]})
        self.assertFalse(reply["isError"])
        render = daily_studio.render_preview

        def cross_midnight(edition, *, program):
            html = render(edition, program=program)
            self.clock.advance(today.end - self.clock())
            return html

        with patch.object(daily_studio, "render_preview", side_effect=cross_midnight):
            await self.refresh()
        self.assertNotIn("철회한 자정 원고", preview.read_text())
        following = await self.refresh()
        self.assertEqual(following.start, today.end)
        self.assertIn("메모 없는 회차", preview.read_text())
        self.assertNotIn("철회한 자정 원고", (self.output / "index.html").read_text())

    async def test_capture_failure_clears_previous_preview_and_preserves_error(self):
        self.enable()
        slot = {**self.slot, "slot_start": self.slot["slot_start"] + 86400}
        note = await self.prepare("회수한 메모", slot=slot)
        await self.refresh()
        preview = self.output / "tomorrow.html"
        self.assertIn("회수한 메모", preview.read_text())
        reply = await self.call(args={"action": "withdraw_brief", **slot, "brief_revision": note["brief_revision"]})
        self.assertFalse(reply["isError"])
        with patch.object(daily_studio, "front_page", side_effect=OSError("desk offline")):
            with self.assertRaisesRegex(OSError, "desk offline"):
                await self.refresh()
        self.assertNotIn("회수한 메모", preview.read_text())

    async def test_tomorrow_uses_the_following_local_day_after_the_autumn_clock_change(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Asia/Seoul", "America/New_York"))
        self.cfg.reload_strict()
        tz = self.cfg.station.tz()
        self.clock.now = datetime(2026, 11, 1, 0, 15, tzinfo=tz).timestamp()
        start = int(datetime(2026, 11, 2, 18, tzinfo=tz).timestamp())
        await self.prepare("긴 일요일 다음 월요일", slot={"channel": "main", "slot_start": start})
        await self.refresh()
        self.assertIn("긴 일요일 다음 월요일", (self.output / "tomorrow.html").read_text())

    async def test_skipped_midnight_keeps_the_programme_hour_and_its_brief(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Asia/Seoul", "America/Santiago"))
        self.cfg.reload_strict()
        station = self.cfg.station
        tz = station.tz()
        self.clock.now = datetime(2026, 9, 6, 18, 10, tzinfo=tz).timestamp()
        _, start, end = station.channel("main").current_show(self.clock(), tz)
        await self.prepare("오늘의 메모", slot={"channel": "main", "slot_start": start})
        edition = await self.refresh()
        self.assertEqual(datetime.fromtimestamp(edition.start, tz).hour, 1)
        show = next(p for p in edition.programmes if p["channel"] == "main")
        self.assertEqual((show["start"], show["end"], show["host"]), (start, end, "host-a"))
        self.assertIn("오늘의 메모", str(self.csv("programmes", edition.day)))

    async def test_local_day_length_uses_station_timezone(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Asia/Seoul", "America/New_York"))
        self.cfg.reload_strict()
        # The clock changes twice in 2026. A local day is not always 86400 seconds.
        for day, hours in (("2026-03-08", 23), ("2026-11-01", 25)):
            tz = self.cfg.station.tz()
            ts = datetime.fromisoformat(day + "T12:00:00").replace(tzinfo=tz).timestamp()
            edition = await daily_studio.capture(self.air, ts)
            self.assertEqual(edition.end - edition.start, hours * 3600)
            self.assertEqual(day, edition.day)

    async def test_unlogged_time_distinguishes_both_occurrences_of_the_same_local_minute(self):
        self.enable()
        self.station.write_text(self.schedule.replace("Asia/Seoul", "America/New_York")
                               .replace("start_hour = 18", "start_hour = 0"))
        self.cfg.reload_strict()
        first = datetime(2026, 11, 1, 1, 15, tzinfo=self.cfg.station.tz())
        self.clock.now = first.timestamp()
        self.finish(self.start(text="첫 번째 한 시입니다."))
        self.clock.now = first.replace(fold=1).timestamp()
        self.finish(self.start(text="다시 한 시입니다."))
        today = await self.refresh()
        self.assertEqual(self.unlogged("main", today.start, today.day),
                         [(0, 4500, 4500), (4508, 8100, 3592)])
        html = (self.output / "index.html").read_text()
        self.assertIn("00:00:00.000-04:00 – 01:15:00.000-04:00", html)
        self.assertIn("01:15:08.000-04:00 – 01:15:00.000-05:00", html)

    def test_enabled_rejects_nonfinite_json_constants(self):
        for token in ("NaN", "Infinity", "-Infinity"):
            with self.subTest(token=token):
                self.config.write_text(f'{{"version":1,"enabled":true,"extra":{token}}}')
                self.config.chmod(0o600)
                with self.assertRaisesRegex(ValueError, f"Non-finite JSON constant: {token}"):
                    daily_studio.enabled(self.root)

    def test_reader_defaults_timeout_and_sets_busy_timeout_before_query_only(self):
        import inspect
        import sqlite3

        sig = inspect.signature(daily_studio.reader)
        self.assertEqual(sig.parameters["timeout"].default, 5.0)
        executed = []
        real_connect = sqlite3.connect

        class RecordingConnection:
            def __init__(self, conn):
                self._conn = conn

            def execute(self, sql, *args):
                executed.append(sql)
                return self._conn.execute(sql, *args)

            def __getattr__(self, name):
                return getattr(self._conn, name)

            def __setattr__(self, name, value):
                if name == "_conn":
                    super().__setattr__(name, value)
                else:
                    setattr(self._conn, name, value)

        with patch.object(
            daily_studio.sqlite3,
            "connect",
            side_effect=lambda *args, **kwargs: RecordingConnection(real_connect(*args, **kwargs)),
        ):
            with daily_studio.reader(self.store.db_path) as db:
                self.assertEqual(db.execute("PRAGMA busy_timeout").fetchone()[0], 5000)
                self.assertEqual(db.execute("PRAGMA query_only").fetchone()[0], 1)
        self.assertEqual(
            executed[:3],
            ["PRAGMA busy_timeout=5000", "PRAGMA query_only=ON", "BEGIN"],
        )
        executed.clear()
        with patch.object(
            daily_studio.sqlite3,
            "connect",
            side_effect=lambda *args, **kwargs: RecordingConnection(real_connect(*args, **kwargs)),
        ):
            with daily_studio.reader(self.store.db_path, timeout=0) as db:
                self.assertEqual(db.execute("PRAGMA busy_timeout").fetchone()[0], 1)
                self.assertEqual(db.execute("PRAGMA query_only").fetchone()[0], 1)
        self.assertEqual(
            executed[:3],
            ["PRAGMA busy_timeout=1", "PRAGMA query_only=ON", "BEGIN"],
        )
