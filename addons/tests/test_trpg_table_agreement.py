"""A game master and a scenario designer agree campaign after campaign as the
TRPG preset wires them (config/patch-templates/preset-trpg-table).

The worker runs over stdio as the host drives it. A write rings each output
whose rows it changed, compared field by field but for observed_at as the
host compares them (lib/lane_addon/lane_addon_types.ml same_row). An output
wakes every group a cable of the preset leads it to. A Keeper does what its
group's instructions say, from what trpg_table answers and the wake's own
sentence, which says whether the party went idle or an Add-on output changed
(lib/patchbay_runtime.ml note_sentence). The host answers a narration before
any woken Keeper takes its turn, so a Keeper woken by its own open already
sees the scene. The play is over once no write rings an output a Keeper is
wired to (designer RFC §4.2, §4.3)."""
from __future__ import annotations

from collections import deque
from pathlib import Path
import tempfile
import re
import tomllib
import unittest

from test_trpg_table_worker import Worker, narrated
from trpg_table_scenes import DOOR, LOCK, written

PRESET = Path(__file__).resolve().parents[2] / "config" / "patch-templates" / "preset-trpg-table"
ADDON_OUT = "addon:trpg-table/trpg-table.out."
# The party's idle output, and the wake the game master is told it by.
PARTY_IDLE = "group:trpg-party.out.all_idle"
# The host words that wake from this form, with the group's name (lib/patchbay_runtime.ml).
IDLE_FORM = re.compile(r'Group_all_idle ->\s*seen \(Printf\.sprintf "([^"%]*)%s([^"%]*)" subject\)')
# The groups with a Keeper in this play, by the Keeper's name. The party plays no scene here.
KEEPERS = {"trpg-gm": "trpg-gm", "trpg-designer": "trpg-designer"}
GOAL = "등대를 다시 켠다"
# A scene within every difficulty the designer here proposes: the table refuses a narration outside the
# ruleset a proposal narrowed (dc 10 to 15, a gain of 1, a failure's hit points -4 to -1).
SCENE = written("안개 낀 부두", "등대의 불이 꺼져 있다", (DOOR, {**LOCK, "gain": 1}))
# More turns than this and the two never stop answering each other.
TURNS_MOST = 40


def wires() -> dict[str, list[str]]:
    """Each output of the table, and the party's idle output, and the groups
    the preset's cables lead it to."""
    patch = tomllib.loads((PRESET / "patch.toml").read_text(encoding="utf-8"))
    wired: dict[str, list[str]] = {}
    for cable in patch["cables"]:
        if (cable["from"].startswith(ADDON_OUT) or cable["from"] == PARTY_IDLE) and cable["to"].startswith("group:"):
            group = cable["to"].removeprefix("group:").split(".", 1)[0]
            wired.setdefault(cable["from"].removeprefix(ADDON_OUT), []).append(group)
    return wired


def outputs() -> dict[str, list[str]]:
    manifest = tomllib.loads((PRESET.parents[2] / "addons" / "trpg-table" / "lane.toml").read_text(encoding="utf-8"))
    return {name: output["lanes"] for name, output in manifest["world"]["outputs"].items()}


def designed(tally: dict, danger: int) -> dict:
    """A difficulty of the basic ruleset with [danger] steps of danger."""
    return {"tracks": {"goal": tally["result"]["tracks"]["goal"]["length"], "danger": danger, "idle": 1},
            "dc": {"low": 10, "high": 15}, "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
            "scene_hp": {"low": -4, "high": -1}}


class Agreement(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.worker = Worker(Path(self.temp.name))
        self.addCleanup(self.worker.close)
        self.wired, self.lanes = wires(), outputs()
        # Who is woken, by which output, rung by whose write: a Keeper's name and tool, or the host or operator.
        self.woken: deque[tuple[str, str, str]] = deque()
        # Each turn: who woke, by which output and whose write, and what it wrote, if anything.
        self.turns: list[tuple[str, str, str, str | None]] = []

    def rows(self) -> dict[str, list[dict]]:
        seen = self.worker.lanes(self.worker.observe())
        return {lane: [{k: v for k, v in row.items() if k != "observed_at"} for row in rows]
                for lane, rows in seen.items()}

    def ringing(self, write, by: str) -> object:
        """[write], [by]'s, done, and the groups woken by each output it changed."""
        before = self.rows()
        done = write()
        after = self.rows()
        for output, lanes in self.lanes.items():
            if any(before.get(lane) != after.get(lane) for lane in lanes):
                self.woken.extend((group, output, by) for group in self.wired.get(output, ()) if group in KEEPERS)
        return done

    def call(self, keeper: str, tool: str, arguments: dict) -> dict:
        reply = self.ringing(lambda: self.worker.keeper(keeper, tool, arguments), f"{keeper} {tool}")
        assert isinstance(reply, dict) and reply["isError"] is False, reply
        return reply["structuredContent"]

    def game_master(self, output: str) -> str | None:
        """The game master group's instructions, steps 1 to 4, woken by [output]."""
        table = self.call("trpg-gm", "trpg_table", {})
        if table["campaign"] is not None and table["ended"] is None:
            if output == PARTY_IDLE and table["scene"] is not None and not any(
                    table[flag] for flag in ("round_closed", "narration_pending", "stalled")):
                self.call("trpg-gm", "trpg_resolve", {"round": table["round"]})
                return f"resolve {table['round']}"
            return None
        if not table["opens_next"]:
            return None
        last, design = table["campaigns"][0], table["design"]
        carried = {"then": last["then"], "theme": last["theme"], "language": last["language"]}
        if not design["designs_next"]:
            self.call("trpg-gm", "trpg_open", {"premise": last["premise"], "goal": last["goal"],
                                               "ruleset": last["ruleset"], **carried})
            return "open"
        if design["waiting"]:
            return None
        proposal = design["proposals"][0]
        # What this game master can point at: danger as long as the ended campaign's, which the operator
        # had to stop.
        if proposal["difficulty"]["tracks"]["danger"] >= last["result"]["tracks"]["danger"]["length"]:
            self.call("trpg-gm", "trpg_design_note", {"proposal": proposal["proposal"],
                                                      "note": "위험 칸이 끝난 판과 같아 같은 자리에서 멈춘다"})
            return f"note {proposal['proposal']}"
        self.call("trpg-gm", "trpg_open", {"design": proposal["proposal"], **carried})
        return f"open {proposal['proposal']}"

    def designer(self) -> str | None:
        """The designer group's instructions, steps 1 to 4."""
        table = self.call("trpg-designer", "trpg_table", {})
        design = table["design"]
        if not design["designs_next"] or not design["waiting"]:
            return None
        last = table["campaigns"][0]
        length = last["result"]["tracks"]["danger"]["length"]
        # A note on the last proposal says what to change; with none, the ended campaign's danger stands.
        danger = length - 1 if design["notes"] else length
        made = self.call("trpg-designer", "trpg_design", {
            "premise": f"{last['number'] + 1}번째 밤의 항구", "goal": GOAL, "ruleset": last["ruleset"],
            "difficulty": designed(last, danger),
            "reason": f"끝난 판의 위험 칸 {length}" + (", 메모대로 하나 줄임" if design["notes"] else "")})
        return f"design {made['proposal']}"

    def told(self) -> None:
        """The host answers every narration asked for. A question waits for the operator."""
        for request in self.worker.requests():
            if (request["kind"], request.get("output")) != ("exact_output", "narrate"):
                continue
            self.ringing(lambda: self.worker.deliver(request["request_id"], narrated(SCENE)), "host")

    def settle(self) -> None:
        """Every Keeper woken takes its turn, until none is woken. The host is
        quicker than any Keeper."""
        self.told()
        while self.woken:
            group, output, by = self.woken.popleft()
            did = self.game_master(output) if group == "trpg-gm" else self.designer()
            self.turns.append((group, output, by, did))
            self.assertLessEqual(len(self.turns), TURNS_MOST, self.turns)
            self.told()

    def ended(self) -> None:
        """The operator ends the campaign being played."""
        self.ringing(lambda: self.worker.act(f"end-{len(self.turns)}", {"kind": "end"}), "operator")
        self.settle()

    def test_the_game_master_closes_a_round_on_the_wake_the_host_words_for_the_idle_party(self):
        # The game master tells the party's idle wake by its sentence; a sentence the host no longer sends
        # would leave every round open with nothing to say so.
        found = IDLE_FORM.search((PRESET.parents[2] / "lib" / "patchbay_runtime.ml").read_text(encoding="utf-8"))
        assert found is not None, "the host no longer words the idle wake from one Printf form"
        party = PARTY_IDLE.removeprefix("group:").split(".", 1)[0]
        sentence = f"{found[1]}{party}{found[2]}."
        instructions = tomllib.loads((PRESET / "groups" / "trpg-gm.toml").read_text(encoding="utf-8"))
        self.assertIn(f"「{sentence}」", instructions["group"]["instructions"])

    def test_campaign_after_campaign_the_designer_narrows_danger_as_the_game_master_notes(self):
        self.assertEqual(self.wired, {"scene": ["trpg-party"], "campaigns": ["trpg-gm", "trpg-designer"],
                                      "design": ["trpg-gm"], "design_notes": ["trpg-designer"],
                                      PARTY_IDLE: ["trpg-gm"]})
        self.call("trpg-gm", "trpg_open", {"premise": "안개 낀 항구", "goal": GOAL, "language": "ko",
                                           "then": "design", "theme": "sea"})
        self.settle()
        self.ended()
        self.ended()
        # The operator stops the chain while the third campaign's first round is played: that wake shows
        # the game master a scene nobody declared in, and the round stays open until the party is idle.
        self.ringing(lambda: self.worker.act("then-stop", {"kind": "then", "then": "stop"}), "operator")
        self.settle()
        self.assertEqual(self.call("trpg-gm", "trpg_table", {})["round_closed"], False)
        self.woken.append(("trpg-gm", PARTY_IDLE, "trpg-party"))
        self.settle()
        self.ended()

        wrote = [(group, did) for group, _, _, did in self.turns if did is not None]
        self.assertEqual(wrote, [("trpg-designer", "design 2-1"), ("trpg-gm", "note 2-1"),
                                 ("trpg-designer", "design 2-2"), ("trpg-gm", "open 2-2"),
                                 ("trpg-designer", "design 3-1"), ("trpg-gm", "note 3-1"),
                                 ("trpg-designer", "design 3-2"), ("trpg-gm", "open 3-2"),
                                 ("trpg-gm", "resolve 1")])
        # Every wake that showed the game master a scene but was not the party's idle closed nothing.
        shown = [(output, by) for group, output, by, did in self.turns if group == "trpg-gm" and did is None
                 and output != PARTY_IDLE]
        self.assertIn(("campaigns", "trpg-gm trpg_open"), shown)
        self.assertIn(("campaigns", "operator"), shown)
        # A proposal wakes the game master and a note the designer: neither row changes on a write of the
        # Keeper it wakes. Only an open rings an output back to the Keeper that wrote it, the campaigns row
        # and the rows of the number that just opened, and that turn writes nothing (RFC §4.2).
        for group, output, by, did in self.turns:
            with self.subTest(group=group, output=output, by=by, did=did):
                if by.split()[0] == KEEPERS[group]:
                    self.assertEqual(did, None)
                    self.assertIn(output, ("campaigns", "design", "design_notes"))
        self.assertEqual(sorted({(output, by) for group, output, by, _ in self.turns
                                 if by.split()[0] == KEEPERS[group]}),
                         [("campaigns", "trpg-gm trpg_open"), ("design", "trpg-gm trpg_open")])
        table = self.call("trpg-gm", "trpg_table", {})
        self.assertEqual([(c["number"], c["design"], c["then"], c["result"]["tracks"]["danger"]["length"])
                          for c in table["campaigns"]],
                         [(3, "3-2", "stop", 8), (2, "2-2", "design", 9), (1, None, "design", 10)])
        self.assertEqual((table["opens_next"], table["design"]["designs_next"]), (False, False))
        # Once the chain stops, the last turns write nothing and nothing is woken again.
        self.assertEqual([did for _, _, _, did in self.turns[-2:]], [None, None])
        self.assertEqual(self.woken, deque())


if __name__ == "__main__":
    unittest.main()
