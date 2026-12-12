"""Full editorial handoffs, dispatch recovery, and hard two-hour boundaries."""

from dataclasses import replace
import json
from pathlib import Path
import sys
import tempfile
import unittest

ADDONS = Path(__file__).resolve().parents[1]
STATION = ADDONS / "radio-station"
sys.path[:0] = [str(STATION), str(ADDONS / "radio-dj"), str(ADDONS)]
from editorial import Step, script
from inputs import Refusal
from lineup import Lineup
from newsroom import Newsroom, connect
from protocol import InvalidInput


def submission(task):
    brief = task["brief"]
    content = {
        "schedule": {"commission": "해가 진 뒤 동네의 공공 공간을 살펴봅니다."},
        "grid": {"dj": brief["dj"], "reason": "정규 편성 순서"},
        "topic": {"topic": "주말 장터에서 공연을 허용할까요?", "sources": []},
        "book": {"guests": brief["panel"], "reason": "시장과 주민의 관점"},
        "script": {"questions": ["비용은?", "현장에서는?", "실패 사례는?", "어떻게 정할까요?"]},
        "open": {"openings": ["어서 오세요", "장을 보러 가요", "다시 생각해 볼까요", "마지막 질문입니다"],
                 "tracks": [t["track_id"] for t in task.get("music", [])]},
        "position_a": {"positions": ["비용이 듭니다", "상점에 맡겨요", "소음도 있죠", "자율적으로 합시다"]},
        "position_b": {"positions": ["나눌 수 있죠", "주민에게 물어요", "대화를 해요", "투표해요"]},
        "challenge": {"challenges": ["누가 내죠?", "왜죠?", "사례를 들어 주세요", "정리해 볼까요?"]},
        "reply_a": {"replies": ["주최 측이요", "영업권도 있죠", "밤잠을 깨워요", "자율 운영에 한 표"]},
        "reply_b": {"replies": ["동의해요", "거주권도 있죠", "낮에 하죠", "협약을 맺어요"]},
        "close": {"recaps": ["비용 이야기였습니다", "현장을 봤습니다", "낮에도 열 수 있죠", "다음에 봐요"],
                  "agreement": "주최 측 부담", "disagreement": "결정 주체", "follow_up": "주민 의견 확인"},
        "review": {"decision": "approve", "note": "두 관점 확인"},
    }[task["step"]]
    return {"start": task["start"], "ticket": task["ticket"], "content": content}


class StationFixture(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.lineup = Lineup.load(STATION / "station.toml")
        self.start = self.lineup.epoch
        self.now = self.start - 240 * 60
        self.library = [{"track_id": name, "genre": genre} for name, genre in
                        zip(self.lineup.reserve, ("ambient", "funk", "folk", "soul", "jazz"))]
        self.restart()

    def restart(self):
        if hasattr(self, "room"):
            self.room.db.close()
        db = connect(self.root / "station.db")
        self.addCleanup(db.close)
        self.room = Newsroom(db, self.lineup, self.library)
        self.room.tick(self.now)

    def task(self):
        actor = self.room.log(self.start)["edition"]["waiting_for"]
        task = next(item for item in self.room.desk(actor, self.now)["assignments"] if item["start"] == self.start)
        return actor, task

    def advance(self, until=None):
        for _ in Step:
            actor, task = self.task()
            if task["step"] == until:
                break
            self.room.submit(actor, submission(task), self.now)
            if task["step"] == Step.REVIEW:
                return self.room.get(self.start)

    def outbound(self):
        return [dict(p) for p in self.room.outbound(self.now) if p["start"] == self.start]


class TestStation(StationFixture):
    def test_all_hours_across_midnight_and_host_rotation(self):
        day = self.room.grid(self.start + 1)
        self.assertEqual(len(day), 12)
        self.assertEqual(day[-1]["end"], self.room.grid(self.start + 86400)[0]["local"])
        for index, item in enumerate(day):
            self.assertEqual(item["start"], self.start + index * 7200)
            self.assertEqual(self.lineup.start(item["start"] + 7199.99), item["start"])
            self.assertNotEqual(item["dj"], day[index - 1]["dj"])
            self.assertNotEqual(item["panel"], day[index - 1]["panel"])
        self.assertEqual([p["dj"] for p in day[:5]], [p.name for p in self.lineup.hosts])
        self.assertNotEqual(day[0]["dj"], self.room.grid(self.start + 86400)[0]["dj"])

    def test_broken_roster_and_holes_are_rejected(self):
        config = (STATION / "station.toml").read_text()
        for broken in (config.rsplit("[[shows]]", 1)[0], config.replace("fm-shop", "fm-chief"),
                       config.replace("120, 60", "60, 120")):
            path = self.root / "station.toml"
            path.write_text(broken)
            with self.assertRaises(InvalidInput):
                Lineup.load(path)

    def test_new_lineup_reissues_pending_assignments_without_losing_previous_drafts(self):
        self.advance(Step.OPEN)
        old_actor, task = self.task()
        old_log = self.room.log(self.start)
        hosts = (replace(self.lineup.hosts[0], name="fm-morning"), *self.lineup.hosts[1:])
        self.lineup = replace(self.lineup, hosts=hosts, desks={**self.lineup.desks, "scheduler": "fm-new"})
        self.restart()
        actor, first = self.task()
        self.assertEqual((actor, first["step"], first["draft"]), ("fm-new", "schedule", {}))
        self.assertEqual(first["speakers"][0]["name"], "fm-morning")
        self.assertEqual([p["keeper"] for p in self.outbound()], ["fm-new"])
        with self.assertRaises(Refusal):
            self.room.submit(old_actor, submission(task), self.now)
        log = self.room.log(self.start)
        self.assertEqual(log["history"][:-1], old_log["history"])
        self.assertEqual(log["history"][-1]["body"]["previous"]["draft"], old_log["draft"])
        self.assertEqual(log["edition"]["revision"], old_log["edition"]["revision"] + 1)
        self.restart()
        self.assertEqual(self.task(), (actor, first))
        self.advance(Step.OPEN)
        self.assertEqual(self.task()[0], "fm-morning")

    def test_reconfigured_library_retires_old_signoff_but_cannot_change_a_frozen_feed(self):
        row = self.advance()
        self.room.rendered(self.start, row["revision"], self.now, reel="original")
        self.library.reverse()
        self.restart()
        self.assertEqual(self.room.get(self.start)["reel"], "original")
        self.library[0]["sha256"] = "1" * 64
        self.restart()
        self.assertIsNone(self.room.get(self.start)["reel"])
        row = self.advance()
        self.room.rendered(self.start, row["revision"], self.now, reel="replacement")
        self.now = self.start + 1
        self.assertEqual(self.room.take(self.now)["reel"], "replacement")
        log = self.room.log(self.start)
        self.lineup = replace(self.lineup, hosts=tuple(reversed(self.lineup.hosts)))
        self.restart()
        self.assertEqual(self.room.take(self.now)["reel"], "replacement")
        self.assertEqual(self.room.log(self.start), log)
        self.lineup = replace(self.lineup, epoch=self.lineup.epoch + 7200)
        self.restart()
        self.assertEqual(self.room.log(self.start), log)

    def test_slot_outside_the_calendar_is_refused(self):
        for bad in (self.start + 7200 * 10**16, self.start - 7200 * 10**16, "today", True):
            with self.assertRaises(InvalidInput):
                self.room.log(bad)
            with self.assertRaises(InvalidInput):
                self.room.grid(bad)
        self.assertEqual(self.task()[0], "fm-calendar")

    def test_scheduler_gets_only_one_notice_and_late_boot_still_notifies_director(self):
        self.now = self.start - 60 * 60
        self.room.tick(self.now)
        self.assertEqual(sorted((p["keeper"], p["purpose"]) for p in self.outbound()),
                         [("fm-calendar", "reminder"), ("fm-chief", "escalate")])
        self.start += 24 * 3600
        self.now = self.start - 120
        self.restart()
        self.room.tick(self.now)
        self.assertEqual(sorted((p["keeper"], p["purpose"]) for p in self.outbound()),
                         [("fm-calendar", "assign"), ("fm-chief", "escalate")])

    def test_rotation_substitution_requires_the_absent_dj_and_a_reason(self):
        self.advance(Step.GRID)
        actor, task = self.task()
        args = submission(task)
        for invalid in ({"absent_dj": "fm-dawn"}, {"dj": "fm-night"},
                        {"dj": "fm-night", "absent_dj": "fm-market"},
                        {"dj": "fm-night", "absent_dj": "fm-dawn", "reason": ""}):
            with self.assertRaises(InvalidInput):
                self.room.submit(actor, {**args, "content": {**args["content"], **invalid}}, self.now)
        args["content"] = {"dj": "fm-night", "absent_dj": "fm-dawn", "reason": "정규 진행자 휴무"}
        self.room.submit(actor, args, self.now)
        self.advance(Step.OPEN)
        self.assertEqual(self.task()[0], "fm-night")
        self.assertEqual(self.room.log(self.start)["draft"]["grid"], args["content"])
        self.now += 7200
        self.start += 7200
        self.room.tick(self.now)
        self.advance(Step.BOOK)
        self.assertEqual(self.task()[1]["previous_booking"], {"start": self.start - 7200,
                                                             "guests": ["fm-union", "fm-shop"]})

    def test_every_voice_can_only_write_its_part_and_retries_restore_receipts(self):
        actor, task = self.task()
        args = submission(task)
        with self.assertRaises(Refusal):
            self.room.submit("fm-chief", args, self.now)
        self.room.submit(actor, args, self.now)
        self.restart()
        self.assertTrue(self.room.submit(actor, args, self.now)["duplicate"])
        with self.assertRaises(Refusal):
            self.room.submit(actor, {**args, "content": {"commission": "교체"}}, self.now)
        self.advance(Step.OPEN)
        actor, task = self.task()
        args = submission(task)
        args["content"]["tracks"] = ["unlisted"]
        with self.assertRaises(Refusal):
            self.room.submit(actor, args, self.now)
        self.advance(Step.REPLY_A)
        _, reply = self.task()
        self.assertIn("position_b", reply["draft"])
        self.assertIn("challenge", reply["draft"])
        row = self.advance()
        log = self.room.log(self.start)
        self.assertEqual(log["edition"]["phase"], "approved")
        self.assertEqual([e["actor"] for e in log["history"]],
                         ["fm-calendar", "fm-grid", "fm-editor", "fm-casting", "fm-writer", "fm-dawn",
                          "fm-union", "fm-shop", "fm-dawn", "fm-union", "fm-shop", "fm-dawn", "fm-chief"])
        self.assertEqual(log["draft"]["close"]["follow_up"], "주민 의견 확인")
        self.assertTrue(self.room.rendered(self.start, row["revision"], self.now, reel="r1"))
        self.assertEqual(self.room.take(self.start)["feed"], "show")
        self.now = self.start + 2700
        self.restart()
        self.assertEqual(self.room.take(self.now)["reel"], "r1")
        self.assertEqual(len([e for e in self.room.log(self.start)["history"] if e["action"] == "take"]), 1)
        self.assertEqual(self.room.take(self.start + 7200)["feed"], "reserve")

    def test_late_or_missing_render_never_delays_air_or_jumps_back_in(self):
        row = self.advance()
        self.assertEqual(self.room.take(self.start)["feed"], "reserve")
        self.assertFalse(self.room.rendered(self.start, row["revision"], self.start + 1, reel="late"))
        self.assertIsNone(self.room.take(self.start + 2)["reel"])
        self.assertEqual(self.room.log(self.start)["history"][-1]["action"], "late_render")
        actor = self.lineup.desks["scheduler"]
        self.assertEqual(self.room.take(self.start + 7200)["feed"], "reserve")
        log = self.room.log(self.start + 7200)
        self.assertEqual(log["history"][-1]["body"]["waiting"], actor)
        self.assertEqual({p["keeper"] for p in log["pages"] if p["purpose"] == "substitute"},
                         {"fm-calendar", "fm-chief"})

    def test_director_rebooks_without_reusing_a_recalled_voice_or_reel(self):
        self.advance(Step.REPLY_B)
        old_guest, old_task = self.task()
        row = self.advance()
        args = {"start": self.start, "revision": row["revision"], "step": "book", "reason": "패널 교체"}
        with self.assertRaises(Refusal):
            self.room.send_back(old_guest, args, self.now)
        self.room.send_back("fm-chief", args, self.now)
        with self.assertRaises(Refusal):
            self.room.send_back("fm-chief", args, self.now)
        self.assertFalse(self.room.rendered(self.start, row["revision"], self.now, reel="old-cast"))
        actor, task = self.task()
        changed = submission(task)
        changed["content"]["guests"] = ["fm-union", "fm-lab"]
        with self.assertRaises(Refusal):
            self.room.submit(actor, changed, self.now)
        changed["content"]["change_reason"] = "둘째 패널 대신 실증 자료를 검토할 패널을 초대합니다."
        self.room.submit(actor, changed, self.now)
        self.advance(Step.REPLY_B)
        self.assertEqual(self.task()[0], "fm-lab")
        receipt = self.room.submit(old_guest, submission(old_task), self.now)
        self.assertTrue(receipt["duplicate"])
        self.assertEqual(receipt["edition"]["waiting_for"], "fm-lab")
        row = self.advance()
        programme = list(script(self.lineup, json.loads(row["draft"])))
        self.assertEqual(len(programme), 4)
        self.assertEqual([speaker for _, speaker, _ in programme[0]],
                         ["fm-dawn", "fm-union", "fm-lab", "fm-dawn", "fm-union", "fm-lab", "fm-dawn"])
        self.assertIn("return", [e["action"] for e in self.room.log(self.start)["history"]])

    def test_pending_page_and_reminders_survive_restarts(self):
        actor, task = self.task()
        self.room.submit(actor, submission(task), self.now)
        notice, = self.outbound()
        self.assertEqual(notice["keeper"], "fm-grid")
        self.room.receipt(notice["delivery"], self.now, None)
        self.restart()
        self.assertEqual(self.outbound()[0]["delivery"], notice["delivery"])
        self.room.receipt(notice["delivery"], self.now, "webhook:confirmed")
        self.assertEqual(self.outbound(), [])
        self.now = self.start - 60 * 60
        self.restart()
        self.room.tick(self.now + 1)
        self.assertEqual(sorted((p["keeper"], p["purpose"]) for p in self.outbound()),
                         [("fm-calendar", "escalate"), ("fm-chief", "escalate"), ("fm-grid", "reminder")])
        self.assertEqual(self.task()[0], "fm-grid")
        self.now = self.start - 300
        self.room.tick(self.now)
        self.assertEqual({p["checkpoint"] for p in self.outbound()}, {5})
        self.assertEqual(len(self.outbound()), 3)

    def test_management_can_act_without_a_script_assignment(self):
        row = self.advance()
        self.room.rendered(self.start, row["revision"], self.now, error="speech_failed")
        desk = self.room.desk("fm-chief", self.now)
        self.assertEqual(desk["assignments"], [])
        notice, = desk["notices"]
        self.assertEqual((notice["purpose"], notice["error"]), ("failure", "speech_failed"))
        self.assertIn("station_return", notice["tools"])
        self.assertNotIn("station_return", self.room.desk("fm-calendar", self.now)["notices"][0]["tools"])
        self.room.take(self.start)
        notice, = self.room.desk("fm-chief", self.start)["notices"]
        self.assertEqual(notice["purpose"], "substitute")
        self.assertEqual(notice["tools"], ["station_log"])
        self.assertNotIn("notices", self.room.desk("fm-dawn", self.start))

    def test_failed_render_wakes_management_and_never_claims_broadcast(self):
        row = self.advance()
        self.room.rendered(self.start, row["revision"], self.now, error="voice_unavailable")
        self.assertEqual({p["keeper"] for p in self.outbound()}, {"fm-calendar", "fm-chief"})
        self.assertEqual(self.room.log(self.start)["edition"]["error"], "voice_unavailable")
        self.assertEqual(self.room.take(self.start)["feed"], "reserve")


if __name__ == "__main__":
    unittest.main()
