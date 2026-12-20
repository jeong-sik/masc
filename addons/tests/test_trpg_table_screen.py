"""The table as a screen (addons/trpg-table/screen.py): the lines of text and the
dice that the package's own page draws."""
from __future__ import annotations

import dataclasses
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
import trpg_table_scenes as scenes  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
OPENING = scenes.written("축축한 지하 감옥. 두 도적은 흘림 건초 위에서 정신을 차린다. 머리가 울리고 입맛이 쓰다.",
                         "녹슨 감방 문의 자물쇠가 자유와의 마지막 걸림돌이다.")
# The second scene's first choice is not the first scene's, so a line that names a choice of round 1
# by its words shows which scene it read them from.
GUARD = {"text": "간수를 속인다", "ability": "cha", "dc": 13, "gain": 1, "hp_delta": -1, "danger": 1}
SECOND = scenes.written("브린의 어깨에 문이 열린다.", "간수의 발소리가 가까워진다.", (GUARD, scenes.LOCK))
# A choice no roll of the basic ruleset passes, at the most a failure costs, and one that costs nothing.
DEADLY = {"text": "불길을 뚫는다", "ability": "str", "dc": 30, "gain": 1, "hp_delta": -10, "danger": 1}
SAFE = {"text": "숨는다", "ability": "dex", "dc": 5, "gain": 1, "hp_delta": 0, "danger": 1}
FIRE = scenes.written("불길이 번진다.", "어둠.", (DEADLY, SAFE))
FRAIL = Abilities.of(dict(str=10, dex=10, con=3, int=10, wis=10, cha=10))
STOUT = Abilities.of(dict(str=10, dex=10, con=14, int=10, wis=10, cha=10))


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

    def test_a_bar_is_ten_blocks_and_full_once_its_value_reaches_the_most(self):
        # The round that decides the end may carry a track past its length.
        for value, most, filled in ((0, 6, 0), (3, 6, 5), (6, 6, 10), (7, 6, 10), (11, 6, 10), (0, 0, 0)):
            with self.subTest(value=value, most=most):
                self.assertEqual(screen.bar(value, most), screen.FULL * filled + screen.EMPTY * (10 - filled))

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
        for seat, option in (("trpg-brin", 1), ("trpg-kiri", 2)):
            outcome = flow.declare(seat, option, "문을 찬다", 3.0)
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

    def test_a_played_table_shows_the_tracks_the_party_the_choices_the_dice_and_what_it_waits_for(self):
        table = self.play().table()
        assert table is not None
        shown = lines(table)
        self.assertTrue(all(screen.width(str(line["text"])) <= WIDTH for line in shown))
        text = [str(line["text"]) for line in shown]
        self.assertEqual(text[0], "TRPG  ·  기본  ·  라운드 2")
        # Under the title, how far each track has risen of its length.
        goal, danger, length = table.goal_track, table.danger_track, table.ruleset.tracks
        self.assertEqual(shown[1], {"text": f"  목표 {screen.bar(goal, length.goal)} {goal}/{length.goal}   "
                                            f"위험 {screen.bar(danger, length.danger)} {danger}/{length.danger}",
                                    "ink": "grey"})
        # Each character, its health and what it carries.
        member = table.member("trpg-brin")
        assert member is not None
        most = table.max_hp_of(member)
        self.assertEqual(text[3], f"  trpg-brin  HP {screen.bar(member.hp, most)} {member.hp}/{most}"
                                  f"  힘{member.abilities.score('str')} 민{member.abilities.score('dex')}"
                                  f" 체{member.abilities.score('con')} 지{member.abilities.score('int')}"
                                  f" 지혜{member.abilities.score('wis')} 매력{member.abilities.score('cha')}")
        for seat in table.characters:
            if seat.items:
                self.assertIn("      도구: " + ", ".join(seat.items), text)
        # The scene being played and the choices it offers, each with what it rolls and risks; and the
        # round before it.
        at = text.index("  " + SECOND["narration"])
        self.assertEqual(text[at - 1], "")
        self.assertIn(screen.fitting("  라운드 1  ", OPENING["narration"])[0], text)
        # The scene being played is not in the list of the rounds before it: that opens the same words twice.
        self.assertNotIn(screen.fitting("  라운드 2  ", SECOND["narration"])[0], text)
        self.assertEqual(sum(str(line["text"]).startswith("  라운드 ") for line in shown), 2)
        self.assertIn("  상황: " + SECOND["situation"], text)
        chosen = text.index("  고를 길")
        scene = table.scene
        assert scene is not None
        self.assertEqual(text[chosen + 1:chosen + 5],
                         ["    1. " + GUARD["text"], "       " + screen.stakes(table, scene.options[0]),
                          "    2. " + scenes.LOCK["text"], "       " + screen.stakes(table, scene.options[1])])
        self.assertEqual(text[chosen + 4], "       민첩 · 난이도 14 · 성공 목표+2 열쇠 · 실패 HP-1 위험+2")
        # Each declaration says the choice it took by its number and its words in the scene of its round,
        # how the seat goes about it, and its dice with the table's word for how each went. The round
        # before is on the screen with its dice, under its own number.
        brin = text.index("    trpg-brin  #1 " + scenes.DOOR["text"])
        self.assertEqual(text[brin + 1], "        문을 찬다")
        self.assertEqual(shown[brin + 1]["ink"], "grey")
        kiri = text.index("    trpg-kiri  #2 " + scenes.LOCK["text"])
        # Under the round once it is counted, what it came to: the tracks, the hit points each failure
        # cost, and the item a success found.
        door, lock = (d.roll is not None and d.roll.success for d in table.declarations if d.round_no == 1)
        came = [f"목표 +{int(door) * int(scenes.DOOR['gain']) + int(lock) * int(scenes.LOCK['gain'])}",
                f"위험 +{int(not door) * int(scenes.DOOR['danger']) + int(not lock) * int(scenes.LOCK['danger'])}",
                *([f"trpg-brin HP{scenes.DOOR['hp_delta']}"] if not door else []),
                *([f"trpg-kiri HP{scenes.LOCK['hp_delta']}"] if not lock else []),
                *([f"trpg-kiri {scenes.LOCK['item']}"] if lock else [])]
        self.assertEqual(shown[kiri + 3], {"text": "    결과: " + "  ·  ".join(came), "ink": "cyan"})
        self.assertIn("  라운드 1", text)
        self.assertEqual(sum(str(line["text"]).startswith("        d20 ") for line in shown), 2)
        for declaration in (d for d in table.declarations if d.round_no == 1):
            roll = declaration.roll
            assert roll is not None
            signed = f"+{roll.modifier}" if roll.modifier >= 0 else str(roll.modifier)
            expected = f"        d20 {roll.dice[0]:>2} {signed:>3} = {roll.total:>3}   난이도 {roll.dc}   " + (
                "성공" if roll.success else "실패")
            self.assertIn(expected, text)
            self.assertEqual(next(line for line in shown if line["text"] == expected)["ink"],
                             "green" if roll.success else "red")
        # The dice of the round before are drawn too. Two short lines tell each, in the words and the ink of
        # the line above.
        for die, declaration in zip(dice(table), (d for d in table.declarations if d.round_no == 1), strict=True):
            roll = declaration.roll
            assert roll is not None
            self.assertEqual(die, {"sides": 20, "value": roll.dice[0], "round": 1, "seat": declaration.seat,
                                   "index": 0, "told": [
                {"text": f"d20 {roll.dice[0]} {roll.modifier:+d} = {roll.total}", "ink": None},
                {"text": f"난이도 {roll.dc} {'성공' if roll.success else '실패'}",
                 "ink": "green" if roll.success else "red"}]})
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
        unfit = scenes.written(options=({**scenes.DOOR, "dc": 99}, scenes.LOCK))
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", unfit), 1.2)
        self.assertEqual(lines(flow.table())[-1], {"text": "◆ choice 1's dc is an integer in 5..30", "ink": "red"})
        decision = flow.listing()[0]["request_id"]
        assert flow.deliver(decision, {"status": "answered", "responder": {"name": "operator"}, "answered_at": 1.4,
                                       "answers": [{"question_id": f"{decision}-choice",
                                                    "response": {"kind": "chose", "choice_ids": ["retry"]}}]}, 1.4)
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
        assert flow.deliver(ask, {"status": "answered", "responder": {"name": "operator"}, "answered_at": 4.5,
                                  "answers": [{"question_id": ask + "intent", "response": {"kind": "skipped"}},
                                              {"question_id": ask + "option", "response": {"kind": "skipped"}}]}, 4.5)
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 다음 장면을 낭독하는 중")
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", SECOND), 5.0)
        shown = [str(line["text"]) for line in lines(flow.table())]
        self.assertEqual(shown.index("  라운드 1") + 1, shown.index("    me  holds back and does nothing this round"))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 운영자의 답을 기다리는 중")
        ask = flow.listing()[0]["request_id"]
        assert flow.deliver(ask, {"status": "answered", "responder": {"name": "operator"}, "answered_at": 6.0,
                                  "answers": [{"question_id": ask + "intent", "response": {"kind": "skipped"}},
                                              {"question_id": ask + "option", "response": {"kind": "skipped"}}]}, 6.0)
        # At a table opened with nobody, an answer closes nothing: the round waits to be told.
        self.assertFalse(any(str(line["text"]).startswith("◆") for line in lines(flow.table())))
        flow.write(flow.resolve(6.5))
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 다음 장면을 낭독하는 중")
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", SECOND), 7.0)
        flow.write((e.Ended(Broken(Cause.DECISION_UNANSWERED), 8.0),))
        # The ending, then what the campaign came to: the operator's seat still stands, worth the
        # basic ruleset's 20, and a broken campaign opens nothing next.
        self.assertEqual([line["text"] for line in lines(flow.table())[-3:]],
                         ["◆ 끝: 더 갈 수 없어 멈춤: 어떻게 갈지 답이 오지 않음",
                          "  점수 20  ·  닫은 라운드 2  ·  성공한 판정 0/0  ·  버틴 캐릭터 1/1",
                          "  다음 캠페인은 열지 않음"])

    def test_a_round_nobody_declared_in_still_shows_what_it_came_to(self):
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", (), 1.0))
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", OPENING), 2.0)
        flow.write(flow.resolve(3.0))  # type: ignore[arg-type]
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", SECOND), 4.0)
        shown = [str(line["text"]) for line in lines(flow.table())]
        self.assertTrue(shown[shown.index("  라운드 1") + 1].startswith("    결과: "), shown)

    def test_a_campaign_ended_mid_round_waits_for_no_seat(self):
        flow = self.play()
        flow.write(flow.declare("trpg-brin", 1, "문을 찬다", 6.0))  # type: ignore[arg-type]
        self.assertIn("  선언을 기다리는 자리: trpg-kiri", [line["text"] for line in lines(flow.table())])
        flow.write(flow.end(7.0))  # type: ignore[arg-type]
        shown = [str(line["text"]) for line in lines(flow.table())]
        self.assertFalse([text for text in shown if "선언을 기다리는 자리" in text], shown)
        self.assertEqual(shown[-3], "◆ 끝: 운영자가 끝냄")

    def test_a_character_at_zero_hit_points_is_shown_down_in_red(self):
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "premise", GOAL, Then.STOP, "ko", (  # type: ignore[arg-type]
            Member("brin", "브린", False, STOUT), Member("kiri", "키리", False, FRAIL)), 1.0))
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", FIRE), 2.0)
        # Kiri takes the choice nobody passes, at the most it costs, and falls.
        for seat, option in (("brin", 2), ("kiri", 1)):
            outcome = flow.declare(seat, option, "뛰어든다", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        # Every seat declared, so the table opened with its party asks for the next scene by itself.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", FIRE), 4.0)
        table = flow.table()
        assert table is not None
        shown = lines(table)
        kiri = next(line for line in shown if str(line["text"]).startswith("  키리  HP"))
        self.assertEqual((kiri["ink"], str(kiri["text"]).rstrip().split("  ")[-1]), ("red", "쓰러짐"))
        self.assertIn(str(kiri["text"]).split("HP ")[1].split(" ")[0], (screen.EMPTY * 10,))
        text = [str(line["text"]) for line in shown]
        self.assertIn("  선언을 기다리는 자리: brin", text)
        self.assertEqual(text[-1], "── TRPG " + "─" * (WIDTH - screen.width("── TRPG ")))

    def test_a_decided_campaign_tells_its_epilogue_and_its_end(self):
        flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "premise", GOAL, Then.STOP, "ko", (  # type: ignore[arg-type]
            Member("brin", "브린", False, FRAIL), Member("kiri", "키리", False, FRAIL)), 1.0))
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", FIRE), 2.0)
        for seat in ("brin", "kiri"):
            outcome = flow.declare(seat, 1, "뛰어든다", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        # The whole party fell: the end is decided, and the story of it is being told. No round is left
        # to take a choice in, so none is offered.
        self.assertEqual(lines(flow.table())[-1]["text"], "◆ 마지막 이야기를 낭독하는 중")
        self.assertNotIn("  고를 길", [line["text"] for line in lines(flow.table())])
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", scenes.EPILOGUE), 4.0)
        text = [str(line["text"]) for line in lines(flow.table())]
        told = text.index("  " + scenes.EPILOGUE["narration"])
        self.assertEqual(text[told + 1:told + 3], ["", "  " + scenes.EPILOGUE["epilogue"]])
        self.assertEqual(text[-3], "◆ 끝: 모두 쓰러짐")
        self.assertNotIn("  고를 길", text)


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
            outcome = flow.declare(member.seat, 1, "문을 찬다", 3.0)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        # A scene told without a space, whose choice is longer than one line holds.
        assert flow.deliver(flow.listing()[0]["request_id"], answered("x", scenes.written(
            "나" * 300, "다" * 120, ({**scenes.DOOR, "text": "라" * 90}, scenes.LOCK))), 4.0)
        played = flow.table()
        assert played is not None
        self.assertIsNone(played.stall, played.stall.reason if played.stall else None)
        # Every seat carries more than one line holds.
        table = dataclasses.replace(played, characters=tuple(
            dataclasses.replace(member, items=(*member.items, item))
            for member, item in zip(played.characters, items, strict=True)))
        shown = [str(line["text"]) for line in lines(table)]
        # The fullest lines are the rules, which fill the screen exactly.
        self.assertEqual(max(screen.width(text) for text in shown), WIDTH)
        compact = "".join(shown).replace(" ", "")
        for fact in (*items, "다" * 120, "라" * 90, long_name):
            self.assertIn(fact.replace(" ", ""), compact)
        # A choice longer than a line is numbered once, and the rest stands under its words.
        head, *rest = wrap("라" * 90, WIDTH - screen.width("    1. "))
        first = shown.index("    1. " + head)
        self.assertEqual((shown[first + 1:first + 1 + len(rest)], len(rest)), (["       " + text for text in rest], 2))
        # A line that tells what it is counts its own label: the history line is filled to the edge, not past it.
        history = next(text for text in shown if text.startswith("  라운드 1  "))
        self.assertEqual((screen.width(history), history), (WIDTH, "  라운드 1  " + "가" * 33))


if __name__ == "__main__":
    unittest.main()
