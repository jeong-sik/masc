#!/usr/bin/env python3
"""The upgrade guide, followed with the check tool of this build and the files that earlier versions shipped.

The shell blocks and the examples are taken out of the guide as they stand there, so what is run is what a reader runs.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import tempfile
from collections.abc import Mapping
from pathlib import Path

HERE = Path(__file__).resolve().parent
GONE_KEYS = 11
UNUSED = "no longer used"
# What the guide from 0.88 to 0.89 has a person take out of the shipped file, or move, before 0.89.0 starts.
TAKEN_OUT_FOR_0_89 = ("ping_interval_sec", "full_health_refresh_timeout_sec", "full_health_critical_failure_threshold")

failed: list[str] = []


def say(text: str) -> None:
    print(text, flush=True)


def expect(title: str, holds: bool, shown: str) -> None:
    say(f"  {'ok  ' if holds else 'FAIL'} {title}")
    if not holds:
        failed.append(title)
        for line in shown.splitlines()[:40]:
            say(f"         | {line[:600]}")


class Guide:
    def __init__(self, path: Path) -> None:
        self.text = path.read_text()

    def block(self, name: str) -> str:
        """The shell block whose first line is the comment with its name. One inside a list is moved to the margin."""
        found = re.findall(rf"^( *)```sh\n((?: *#) \[{re.escape(name)}\]\n.*?)^\1```$", self.text, re.M | re.S)
        assert len(found) == 1, f"{len(found)} blocks are called {name}"
        margin, body = found[0]
        return "".join(line.removeprefix(margin) for line in body.splitlines(keepends=True))

    def example(self, language: str, holding: str) -> str:
        found = [body for body in re.findall(rf"^```{language}\n(.*?)^```$", self.text, re.M | re.S) if holding in body]
        assert len(found) == 1, f"{len(found)} examples hold {holding}"
        return found[0]


class Workspace:
    def __init__(self, checker: Path, text: str) -> None:
        self.base = Path(tempfile.mkdtemp(prefix="guide-")).resolve()
        self.file = self.base / ".masc/config/runtime.toml"
        self.file.parent.mkdir(parents=True)
        (self.base / ".masc/config/keepers").mkdir()
        self.file.write_text(text)
        self.backup = self.base / "backup.tar"
        self.backup.write_text("a backup")
        self.home = self.base / "home"
        self.home.mkdir()
        self.tools = self.base / "tools"
        self.tools.mkdir()
        self.checker = checker

    def environment(self) -> Mapping[str, str]:
        return {"PATH": os.environ["PATH"], "HOME": str(self.home), "LANG": "C.UTF-8", "BASE": str(self.base),
                "M": str(self.base / ".masc"), "NEW": str(self.checker), "TOOLS": str(self.tools), "BACKUP": str(self.backup)}

    def run(self, block: str) -> str:
        done = subprocess.run(["bash", "-c", block], env=dict(self.environment()), cwd=self.base, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        return done.stdout

    def check(self) -> str:
        return self.run('"$NEW" validate-runtime-config --base-path "$BASE"')

    def is_taken(self, answer: str | None = None) -> bool:
        return "runtime.toml accepted" in (self.check() if answer is None else answer)


def table(text: str, name: str) -> str:
    """The table with its subtables, from its header to the next header of another table."""
    kept, inside = [], False
    for line in text.splitlines(keepends=True):
        header = re.match(r"\s*\[+\s*([^\[\]]+?)\s*\]+", line)
        if header:
            inside = header.group(1) == name or header.group(1).startswith(f"{name}.")
        if inside:
            kept.append(line)
    assert kept, f"no table {name}"
    return "".join(kept)


def as_0_89_leaves_it(text: str) -> str:
    keys = re.compile(rf"\s*({'|'.join(TAKEN_OUT_FOR_0_89)})\s*=")
    kept = [line for line in text.splitlines(keepends=True) if not keys.match(line)]
    assert len(text.splitlines()) - len(kept) == len(TAKEN_OUT_FOR_0_89), "the shipped file has other keys"
    return "".join(kept)


def first_words(answer: str) -> str:
    refused = next((line for line in answer.splitlines() if "refused" in line), answer.strip())
    return refused[:2400]


def follow(guide: Guide, checker: Path, shipped_now: str) -> None:
    before_orders = as_0_89_leaves_it((HERE / "shipped/0.88.0.toml").read_text())
    last = (HERE / "shipped/0.89.0.toml").read_text()

    say("the file this build ships")
    space = Workspace(checker, shipped_now)
    answer = space.check()
    expect("is taken, and nothing is said of it", space.is_taken(answer) and "warning" not in answer, answer)

    say("the file 0.89.0 shipped")
    space = Workspace(checker, last)
    answer = space.check()
    expect("is taken as it is", space.is_taken(answer), answer)
    expect(f"with a warning for each of the {GONE_KEYS} keys", answer.count(UNUSED) == GONE_KEYS, answer)
    found = space.run(guide.block("찾기-1"))
    lines = found.partition("== 3-1")[2].partition("== 3-2")[0].strip().splitlines()[1:]
    expect(f"[찾기-1] lists the {GONE_KEYS} lines", len(lines) == GONE_KEYS and "== 끝" in found, found)
    removed = space.run(guide.block("고치기-키"))
    answer = space.check()
    expect("[고치기-키] takes them out", f"지운 줄: {GONE_KEYS}" in removed, removed)
    expect("and the file is taken without a warning", space.is_taken(answer) and "warning" not in answer, answer)

    say("the file 0.88.0 shipped, as 0.89.0 takes it")
    space = Workspace(checker, before_orders)
    answer = space.check()
    expect("is refused", "runtime.toml refused" in answer, answer)
    say(f"         | {first_words(answer)}")
    for named in ("slack_guests, models", "claude_code", "glm-coding", 'unknown [runtime] key "lanes"', ".slots: unknown"):
        expect(f"and the refusal names {named}", named in first_words(answer), answer)

    say("the example of the guide, moved by hand")
    old, new = guide.example("text", "[runtime.lanes.coding]"), guide.example("toml", "[runtime.orders.coding]")
    space = Workspace(checker, old)
    answer = space.check()
    expect("before: refused", "runtime.toml refused" in answer, answer)
    space.run(guide.block("옮기기-1"))
    copy = space.file.with_name("runtime.toml.new")
    expect("[옮기기-1] makes the copy, and the file stays", copy.read_text() == old == space.file.read_text(), "")
    answer = space.run(guide.block("옮기기-검사"))
    expect("[옮기기-검사] refuses the copy while it is the older one", "runtime.toml refused" in answer, answer)
    copy.write_text(new)
    answer = space.run(guide.block("옮기기-검사"))
    expect("and takes it once it is written anew, with the file as it was", space.is_taken(answer) and space.file.read_text() == old, answer)
    answer = space.run(guide.block("옮기기-2"))
    expect("[옮기기-2] puts the new one in place, and it is taken", space.is_taken(answer) and space.file.read_text() == new, answer)
    aside = space.file.with_name("runtime.toml.before-orders")
    expect("the older one is kept beside it", aside.read_text() == old, "")

    say("starting over from the shipped file, with the GLM account of people's own keys")
    glm = "".join(line for line in table(before_orders, "providers.glm-coding").splitlines(keepends=True)
                  if not line.startswith("model-set"))
    header = "[providers.glm-coding]\n"
    assert glm.count(header) == 1
    space = Workspace(checker, shipped_now + "\n" + glm)
    answer = space.check()
    expect("without max-concurrent: refused", "runtime.toml refused" in answer, answer)
    space = Workspace(checker, shipped_now + "\n" + glm.replace(header, header + "max-concurrent = 4\n"))
    answer = space.check()
    expect("with it: taken", space.is_taken(answer), answer)
    renamed = shipped_now
    for now, then in (("[providers.claude-code]", "[providers.claude_code]"), ("[providers.codex]", "[providers.codex_subscription]")):
        assert renamed.count(now) == 1, now
        renamed = renamed.replace(now, then)
    space = Workspace(checker, renamed)
    answer = space.check()
    expect("with the older names of the two accounts: taken", space.is_taken(answer), answer)

    say("two accounts of a service, and the values of a step")
    second = '[providers.second]\nprotocol = "claude-code"\ncommand = "claude"\nmax-concurrent = 1\n\n'
    calls = '{ service = "claude-code", model = "claude-opus-5-5", effort = "high" }'
    glm_step, judge = '{ service = "glm-coding", model = "glm-5.4" }', "[runtime.exact_output_lanes.librarian_exact]\nsteps = ["
    two = new.replace("[providers.glm-coding]\n", second + "[providers.glm-coding]\n", 1)
    named = two + '\n[runtime.services.claude-code]\naccounts = ["claude_code", "second"]\n'
    kept = named.replace('scout = "glm"', 'scout = "second"') + (
        '\n[runtime.orders.second]\nsteps = [{ service = "claude-code", model = "claude-opus-5-5", accounts = ["second"] }]\n')
    hot = glm_step.replace(" }", ", temperature = 1.0 }")
    assert new.count(calls) == 1 and new.count(judge + glm_step) == 1 and new.count(glm_step) == 3
    for title, text, takes in (
        ("two accounts without their order", two, False),
        ("with their order, and one order that calls the second alone", kept, True),
        ("a temperature in an order that calls an API", new.replace(f"  {glm_step},", f"  {hot},"), True),
        ("a temperature in a step of Claude Code", new.replace(calls, calls.replace(" }", ", temperature = 1.0 }")), False),
        ("a temperature in an internal job", new.replace(judge + glm_step, judge + hot), False),
        ("a temperature in the job that checks finished work",
         new + f"\n[runtime.exact_output_lanes.verifier_exact]\nsteps = [{hot}]\n", True),
    ):
        space = Workspace(checker, text)
        answer = space.check()
        expect(f"{title}: {'taken' if takes else 'refused'}", space.is_taken(answer) == takes, answer)

    say("what else the guide says is refused")
    trio = table(last, "fusion.presets.trio")
    judged, seats = re.subn(r'^judge = "[^"]*"$', 'judge = "fusion-judge"', trio, count=1, flags=re.M)
    assert seats == 1 and last.count(trio) == 1
    for title, text, named in (
        ("a table nobody reads", last + "\n[slack_guests]\n", "slack_guests"),
        ("a Fusion seat on a name that is no order", last.replace(trio, judged),
         '[fusion.presets.trio].judge: no order is called "fusion-judge"'),
        ("a lane", last + '\n[runtime.lanes.coding]\ncandidates = ["claude-code.claude-opus-5-6"]\n', "runtime.lanes"),
    ):
        space = Workspace(checker, text)
        answer = space.check()
        expect(f"{title}: refused by its name", "runtime.toml refused" in answer and named in answer, answer)
        say(f"         | {first_words(answer)[:500]}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checker", type=Path, required=True)
    parser.add_argument("--guide", type=Path, required=True)
    parser.add_argument("--shipped", type=Path, required=True, help="config/runtime.toml of this build")
    args = parser.parse_args()
    follow(Guide(args.guide), args.checker.resolve(), args.shipped.read_text())
    say(f"not as the guide says: {len(failed)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
