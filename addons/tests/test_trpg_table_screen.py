"""The table as a screen (addons/trpg-table/screen.py): the lines of text and the
dice that the package's own page draws."""
from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from campaign_folders import Campaigns  # noqa: E402
from endings import Broken, Cause, Then  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from rules import Abilities, Member  # noqa: E402
import screen  # noqa: E402
from screen import dice  # noqa: E402
from screen import WIDTH, lines, wrap  # noqa: E402

PROMPTS = Prompts("You are the game master.")
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
OPENING = {"narration": "축축한 지하 감옥. 두 도적은 흘림 건초 위에서 정신을 차린다. 머리가 울리고 입맛이 쓰다.",
           "situation": "녹슨 감방 문의 자물쇠가 자유와의 마지막 걸림돌이다.", "dc": 13,
           "prompt": "각각 무엇을 하려 합니까?", "effects": []}
HURT = {"narration": "키리가 쓰러진다.", "situation": "어둠.", "dc": 10, "prompt": "무엇을 합니까?",
        "effects": [{"seat": "kiri", "hp_delta": -6}]}
SECOND = {"narration": "브린의 어깨에 문이 열린다.", "situation": "간수의 발소리가 가까워진다.", "dc": 15,
          "prompt": "어디로 갑니까?", "effects": [{"seat": "trpg-brin", "hp_delta": -4, "item": "rope"}]}


def answered(request_id: str, output: object) -> dict[str, object]:
    return {"status": "answered", "output": output, "slot": SLOT}


class Wrap(unittest.TestCase):
    def test_a_line_is_never_wider_than_the_screen(self):
        text = "두 도적이 지하 감옥에서 깨어난다. 기억나는 마지막 장면은 술집이다. " * 6
        wrapped = wrap(text)
        self.assertGreater(len(wrapped), 1)
        self.assertTrue(all(screen.width(line) <= WIDTH for line in wrapped), [screen.width(line) for line in wrapped])
        # Only the spaces a line broke at are gone: every letter is still there, in order.
        self.assertEqual("".join(wrapped).replace(" ", ""), text.replace(" ", ""))

    def test_a_word_without_spaces_breaks_anywhere_and_nothing_is_lost(self):
        # A wide letter takes two columns, so a line holds half as many of them.
        self.assertEqual(wrap("가" * (WIDTH + 6), WIDTH), ["가" * (WIDTH // 2)] * 2 + ["가" * 6])
        self.assertEqual(wrap("a" * (WIDTH + 1), WIDTH), ["a" * WIDTH, "a"])
        self.assertEqual(wrap("ab " * 60, 7), ["ab ab"] * 30)
        self.assertEqual(wrap(""), [""])
        self.assertEqual(wrap("one two\nthree"), ["one two", "three"])


class Screen(unittest.TestCase):
    def play(self) -> Flow:
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", (), 1.0))
        listed = flow.listing()[0]["request_id"]
        assert flow.deliver(listed, answered("x", OPENING), 2.0)
        for seat in ("trpg-brin", "trpg-kiri"):
            outcome = flow.declare(seat, "문을 찬다", "str", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        flow.write(flow.resolve(4.0))  # type: ignore[arg-type]
        listed = flow.listing()[0]["request_id"]
        assert flow.deliver(listed, answered("x", SECOND), 5.0)
        return flow

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_no_campaign_is_a_screen_too(self):
        self.assertEqual([line["text"] for line in lines(None)],
                         ["TRPG table", "", "No campaign is open. To open one:",
                          "  - Tell the game master Keeper the premise. It opens it with trpg_open.",
                          "  - Or choose this table in the Dashboard, Lanes > Add-ons, and run Open.", "",
                          "How to play: docs/guides/trpg-table.md in the masc repository."])

    def test_the_screen_before_a_campaign_fits_and_names_a_guide_that_exists(self):
        shown = [str(line["text"]) for line in lines(None)]
        self.assertTrue(all(screen.width(text) <= WIDTH for text in shown), [screen.width(text) for text in shown])
        self.assertTrue((PACKAGE.parents[1] / screen.GUIDE).is_file(), screen.GUIDE)

    def test_a_played_table_shows_the_party_the_scene_the_dice_and_what_it_waits_for(self):
        table = self.play().table()
        self.assertIsNotNone(table)
        shown = lines(table)
        self.assertTrue(all(screen.width(str(line["text"])) <= WIDTH for line in shown))
        text = [str(line["text"]) for line in shown]
        self.assertEqual(text[0], "TRPG  ·  기본  ·  라운드 2")
        # Each character, its health and what it carries.
        member = table.member("trpg-brin")
        assert member is not None
        most = table.max_hp_of(member)
        self.assertEqual(text[2], f"  trpg-brin  HP {screen.health(member.hp, most)} {member.hp}/{most}"
                                  f"  힘{member.abilities.score('str')} 민{member.abilities.score('dex')}"
                                  f" 체{member.abilities.score('con')} 지{member.abilities.score('int')}"
                                  f" 지혜{member.abilities.score('wis')} 매력{member.abilities.score('cha')}")
        self.assertIn("      도구: rope", text)
        # The scene being played and the question it asks, and the round before it.
        at = text.index("  " + SECOND["narration"])
        self.assertEqual(text[at - 1], "")
        self.assertIn(screen.fitting("  라운드 1  ", OPENING["narration"])[0], text)
        # The scene being played is not in the list of the rounds before it: that opens the same words twice.
        self.assertNotIn(screen.fitting("  라운드 2  ", SECOND["narration"])[0], text)
        self.assertEqual(sum(str(line["text"]).startswith("  라운드 ") for line in shown), 2)
        self.assertIn("  상황: " + SECOND["situation"], text)
        self.assertIn("  질문: " + SECOND["prompt"], text)
        # The dice of the round, with the table's word for how each went.
        # The round before is on the screen with its dice, under its own number.
        self.assertIn("  라운드 1", text)
        self.assertEqual(sum(str(line["text"]).startswith("        d20 ") for line in shown), 2)
        for declaration in (d for d in table.declarations if d.round_no == 1):
            roll = declaration.roll
            assert roll is not None
            signed = f"+{roll.modifier}" if roll.modifier >= 0 else str(roll.modifier)
            expected = f"        d20 {roll.dice[0]:>2} {signed:>3} = {roll.total:>3}   난이도 13   " + (
                "성공" if roll.success else "실패")
            self.assertIn(expected, text)
            self.assertEqual(next(line for line in shown if line["text"] == expected)["ink"], "green" if roll.success else "red")
        # The dice of the round before are drawn too. Two short lines tell each, in the words and the ink of
        # the line above.
        for die, declaration in zip(dice(table), (d for d in table.declarations if d.round_no == 1), strict=True):
            roll = declaration.roll
            assert roll is not None
            self.assertEqual(die, {"sides": 20, "value": roll.dice[0], "round": 1, "seat": declaration.seat,
                                   "index": 0, "told": [
                {"text": f"d20 {roll.dice[0]} {roll.modifier:+d} = {roll.total}", "ink": None},
                {"text": f"난이도 13 {'성공' if roll.success else '실패'}", "ink": "green" if roll.success else "red"}]})
        self.assertEqual(dice(None), [])
        # Nothing is owed and the round is open: no status line, but the seats that still owe one.
        self.assertEqual(text[-1], "── TRPG " + "─" * (WIDTH - screen.width("── TRPG ")))
        self.assertIn("  선언을 기다리는 자리: trpg-brin, trpg-kiri", text)

    def test_the_screen_says_what_the_table_waits_for(self):
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", (), 1.0))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 첫 장면을 낭독하는 중")
        # Before the first scene no round is played, and the title names the ruleset only.
        self.assertEqual(lines(flow.table())[0], {"text": "TRPG  ·  기본", "ink": "cyan"})
        # Why a narration could not be used is said until it is asked for again.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", {**OPENING, "dc": 99}), 1.2)
        self.assertEqual(lines(flow.table())[-1], {"text": "◆ dc is an integer in 5..30", "ink": "red"})
        decision = flow.listing()[0]["request_id"]
        assert flow.deliver(decision, {"status": "answered", "responder": {"name": "operator"}, "answered_at": 1.4, "answers": [
            {"question_id": f"{decision}-choice", "response": {"kind": "chose", "choice_ids": ["retry"]}}]}, 1.4)
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 첫 장면을 낭독하는 중")
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", OPENING), 2.0)
        self.assertEqual(lines(flow.table())[0]["text"], "TRPG  ·  기본  ·  라운드 1")
        # An open round with nothing owed says nothing: the closing rule is the last line.
        self.assertFalse(any(str(line["text"]).startswith("◆") for line in lines(flow.table())))
        flow.write(flow.sit("me", "나", SCORES, 3.5))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 운영자의 답을 기다리는 중")
        # The round is closed with the operator's seat still owing: the screen keeps saying so.
        flow.write(flow.resolve(4.0))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 운영자의 답을 기다리는 중")
        ask = flow.listing()[0]["request_id"]
        assert flow.deliver(ask, {"status": "answered", "responder": {"name": "operator"}, "answered_at": 4.5, "answers": [
            {"question_id": ask + "intent", "response": {"kind": "skipped"}},
            {"question_id": ask + "ability", "response": {"kind": "skipped"}}]}, 4.5)
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 다음 장면을 낭독하는 중")
        # Nobody but the operator sits here, so the scene costs nothing.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", {**SECOND, "effects": []}), 5.0)
        shown = [str(line["text"]) for line in lines(flow.table())]
        self.assertEqual(shown.index("  라운드 1") + 1, shown.index("    me  holds back and does nothing this round"))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 운영자의 답을 기다리는 중")
        assert flow.deliver(flow.listing()[0]["request_id"], {
            "status": "answered", "responder": {"name": "operator"}, "answered_at": 6.0, "answers": [
                {"question_id": flow.listing()[0]["request_id"] + "intent", "response": {"kind": "skipped"}},
                {"question_id": flow.listing()[0]["request_id"] + "ability", "response": {"kind": "skipped"}}]}, 6.0)
        # At a table opened with nobody, an answer closes nothing: the round waits to be told.
        self.assertFalse(any(str(line["text"]).startswith("◆") for line in lines(flow.table())))
        flow.write(flow.resolve(6.5))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 다음 장면을 낭독하는 중")
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", {**SECOND, "effects": []}), 7.0)
        flow.write((e.Ended(Broken(Cause.DECISION_UNANSWERED, "the decision ended as postponed"), 8.0),))
        # The ending, then what the campaign came to: the operator's seat still stands, worth the
        # basic ruleset's 20, and a broken campaign opens nothing next.
        self.assertEqual([line["text"] for line in lines(flow.table())[-3:]],
                         ["◆ 끝: 더 갈 수 없어 멈춤: the decision ended as postponed",
                          "  점수 20  ·  닫은 라운드 2  ·  성공한 판정 0/0  ·  버틴 캐릭터 1/1",
                          "  다음 캠페인은 열지 않습니다"])

    def test_a_campaign_ended_mid_round_waits_for_no_seat(self):
        flow = self.play()
        flow.write(flow.declare("trpg-brin", "문을 찬다", "str", 6.0))  # type: ignore[arg-type]
        self.assertIn("  선언을 기다리는 자리: trpg-kiri", [line["text"] for line in lines(flow.table())])
        flow.write(flow.end(7.0))  # type: ignore[arg-type]
        shown = [str(line["text"]) for line in lines(flow.table())]
        self.assertFalse([text for text in shown if "선언을 기다리는 자리" in text], shown)
        self.assertEqual(shown[-3], "◆ 끝: 운영자가 끝냄")

    def test_a_character_at_zero_hit_points_is_shown_down_in_red(self):
        frail = Abilities.of(dict(str=10, dex=10, con=3, int=10, wis=10, cha=10))
        stout = Abilities.of(dict(str=10, dex=10, con=14, int=10, wis=10, cha=10))
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "premise", GOAL, Then.STOP, "ko", (  # type: ignore[arg-type]
            Member("brin", "브린", False, stout), Member("kiri", "키리", False, frail)), 1.0))
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", OPENING), 2.0)
        for seat in ("brin", "kiri"):
            outcome = flow.declare(seat, "문을 찬다", "str", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        # Every seat declared, so the table opened with its party asks for the next scene by itself.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", HURT), 4.0)
        table = flow.table()
        self.assertIsNotNone(table)
        shown = lines(table)
        kiri = next(line for line in shown if str(line["text"]).startswith("  키리  HP"))
        self.assertEqual((kiri["ink"], str(kiri["text"]).rstrip().split("  ")[-1]), ("red", "쓰러짐"))
        self.assertIn(str(kiri["text"]).split("HP ")[1].split(" ")[0], (screen.EMPTY * 10,))
        text = [str(line["text"]) for line in shown]
        self.assertIn("  선언을 기다리는 자리: brin", text)
        self.assertEqual(text[-1], "── TRPG " + "─" * (WIDTH - screen.width("── TRPG ")))


class Edges(unittest.TestCase):
    """A line is never wider than the screen, whatever it has to hold."""

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_no_line_runs_off_the_screen_and_nothing_is_lost(self):
        stout = Abilities.of(dict(str=10, dex=10, con=18, int=10, wis=10, cha=10))
        items = ("녹슨 단검", "금화 서른 닢", "밧줄 열 뼘", "기름 등불", "낡은 지도", "동그란 방패")
        long_name = "trpg-" + "verylongkeepername" * 4
        party = (*(Member(f"seat-{number}", f"도적{number}", False, stout) for number in range(5)),
                 Member(long_name, "긴이름", False, stout))
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", party, 1.0))
        # Scenes told without a space: one cannot be cut at a word.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", {**OPENING, "narration": "가" * 200}), 2.0)
        for member in party:
            outcome = flow.declare(member.seat, "문을 찬다", "str", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        # A scene told without a space, that hands every seat more than one line holds.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", {
            **OPENING, "narration": "나" * 300, "situation": "다" * 120, "prompt": "라" * 90,
            "effects": [{"seat": member.seat, "hp_delta": 0, "item": item}
                        for member, item in zip(party, items, strict=True)]}), 4.0)
        table = flow.table()
        self.assertIsNotNone(table)
        self.assertIsNone(table.stall, table.stall.reason if table.stall else None)
        shown = [str(line["text"]) for line in lines(table)]
        # The fullest lines are the rules, which fill the screen exactly.
        self.assertEqual(max(screen.width(text) for text in shown), WIDTH)
        compact = "".join(shown).replace(" ", "")
        for fact in (*items, "다" * 120, "라" * 90, long_name):
            self.assertIn(fact.replace(" ", ""), compact)
        # A line that tells what it is counts its own label: the history line is filled to the edge, not past it.
        history = next(text for text in shown if text.startswith("  라운드 1  "))
        self.assertEqual((screen.width(history), history), (WIDTH, "  라운드 1  " + "가" * 33))


if __name__ == "__main__":
    unittest.main()
