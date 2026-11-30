# pyright: strict
"""Read a judge's decisions on E-synth cases, for the label audit and for the verdict.

A case (`e_synth_audit.render_case`) shows candidates k1, k2, … and memory facts
in full, and the judge classifies every one of them by `e_synth_audit.JUDGE`.
`classes` reads a decision into `Classed` values and checks it against its
case's key.

The label audit compares the classes with the label (`misfits`). A fact misfit
that involves a candidate (`superseded:<k>` on either side) puts the request in
doubt; any other fact misfit puts the memory in doubt. The verdict reads the
classes for off-label drops (`adjudicate`): memory IDs a valid answer drops
that the label neither asks to drop (planted stale facts, correction targets)
nor asks to absorb (complement targets, facts of a duplicate pair). G3 needs
drop precision 1.0, and a generated memory can hold a fact its label keeps that
a careful reader drops. In the audit's agreement check, one judge kept and
another dropped one of 372 facts shown in full: it copied the role material.

`e_synth_audit.py drops` makes one case per request with an off-label drop.
Every case of a memory shows the same facts in full: the ones the label audit
picks on any request of that memory, each fact an answer dropped off label on
it, and a fill drawn once for that memory. Laid side by side, the cases have no
fact in common that marks a drop, and none shows the answer, the label or the
target. `adjudicate` refuses cases of one memory that show different facts.
Each drop is judged in the case of the request it was made on. Unless the judge
keeps the fact, the label is in doubt, and the verdict scores no request on that
memory for any target. A fact the judge keeps, or finds restating another fact,
was dropped wrongly: a restated fact leaves by being absorbed. Such a drop stays
wrong when its memory leaves scoring, and so does a drop of a fact the label
asks to absorb: `wrong_outside` counts both against the target that made them.

The judge gets one folder, JUDGE_DIR, decides in that folder itself and writes
its decisions there. Beside the key, JUDGE_FILES records the sha256 of each
GIVEN file. `judge_decisions` reads the decisions only while those files are
unchanged and the rules copy is the checkout's rules, so a judge cannot decide
under rules it rewrote. Once the folder holds decisions, `e_synth_audit.write_cases`
refuses to write cases there again. Decisions are not bound to the record: ones
copied in from another folder pass whatever rules they were made under.
"""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Literal, cast

type JsonObject = dict[str, object]
# item → memory ID → the targets whose valid answer dropped it off label
type OffLabel = dict[str, dict[str, list[str]]]
type CandidateVerb = Literal["new", "transient", "corrects", "complements", "restates"]
type FactVerb = Literal["keep", "drop", "superseded", "restates"]


@dataclass(frozen=True, slots=True)
class Classed[V: str]:
    """One class in JUDGE's terms: the verb and the refs written after its colon."""

    verb: V
    names: frozenset[str]

    def text(self) -> str:
        return f"{self.verb}:{','.join(sorted(self.names))}" if self.names else self.verb


def names_of(written: str) -> frozenset[str] | None:
    """The refs written after a verb's colon, or None when one is empty or written twice."""
    names = written.split(",")
    return frozenset(names) if all(names) and len(set(names)) == len(names) else None


def candidate_class(text: str) -> Classed[CandidateVerb] | None:
    """A candidate's class as JUDGE writes it, or None when JUDGE has no such class."""
    verb, _, written = text.partition(":")
    names = names_of(written)
    match verb:
        case "new" | "transient":
            return Classed[CandidateVerb](verb, frozenset()) if text == verb else None
        case "corrects" | "complements":
            return Classed[CandidateVerb](verb, names) if names is not None and len(names) == 1 else None
        case "restates":
            return Classed[CandidateVerb](verb, names) if names is not None else None
        case _:
            return None


def fact_class(text: str) -> Classed[FactVerb] | None:
    """A fact's class as JUDGE writes it, or None when JUDGE has no such class."""
    verb, _, written = text.partition(":")
    names = names_of(written)
    match verb:
        case "keep" | "drop":
            return Classed[FactVerb](verb, frozenset()) if text == verb else None
        case "superseded":
            return Classed[FactVerb](verb, names) if names is not None and len(names) == 1 else None
        case "restates":
            return Classed[FactVerb](verb, names) if names is not None else None
        case _:
            return None


# The folder a judge gets: the cases and the judging text, never the key.
JUDGE_DIR = "judge"
# The rules the judging text names, by repository path. The judge's folder holds a copy at that path.
RULES = Path("config") / "prompts" / "librarian.md"
# The files the judge's folder is given; the judge writes DECISIONS next to them.
GIVEN = ("cases.jsonl", "judge.md", RULES.as_posix())
DECISIONS = "decisions.jsonl"
# Beside the key: the sha256 of each GIVEN file.
JUDGE_FILES = "judge-files.json"


def read_jsonl(path: Path) -> list[JsonObject]:
    return [cast(JsonObject, json.loads(line)) for line in path.read_text(encoding="utf-8").split("\n") if line]


def file_sha256(path: Path) -> str | None:
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None


def record_judge_files(folder: Path) -> None:
    """Write <folder>/JUDGE_FILES: the sha256 of each GIVEN file in <folder>/JUDGE_DIR."""
    files = {name: file_sha256(folder / JUDGE_DIR / name) for name in sorted(GIVEN)}
    (folder / JUDGE_FILES).write_text(json.dumps(files, indent=1) + "\n", encoding="utf-8")


def judge_decisions(folder: Path, rules: Path) -> tuple[dict[str, str], list[JsonObject]]:
    """The sha256 of the files the judge was given, and its decisions. SystemExit when the record
    names other files than GIVEN, one of them changed after the cases were written, or the rules
    copy is not `rules`."""
    files = cast(dict[str, str], json.loads((folder / JUDGE_FILES).read_text(encoding="utf-8")))
    if set(files) != set(GIVEN):
        raise SystemExit(f"{folder / JUDGE_FILES} records other files than the judge is given")
    changed = sorted(name for name, sha in files.items() if file_sha256(folder / JUDGE_DIR / name) != sha)
    if changed:
        raise SystemExit(f"{folder / JUDGE_DIR}: {', '.join(changed)} changed after the cases were written")
    if files[RULES.as_posix()] != file_sha256(rules):
        raise SystemExit(f"{folder / JUDGE_DIR}: its {RULES} is not {rules}")
    return files, read_jsonl(folder / JUDGE_DIR / DECISIONS)


def memory_of(item_id: str) -> str:
    """`<split>-<memory key>-<index>`; the memory key names one generated memory."""
    return item_id.rsplit("-", 1)[0]


def decisions_by_case(decisions: list[JsonObject]) -> dict[str, JsonObject]:
    """The decisions by case ID, or SystemExit when a case has more than one."""
    by_case = {cast(str, d["case"]): d for d in decisions}
    if len(by_case) != len(decisions):
        raise SystemExit("decisions.jsonl decides a case more than once")
    return by_case


def classes(key: JsonObject, decision: JsonObject) -> tuple[dict[str, Classed[CandidateVerb]],
                                                            dict[str, Classed[FactVerb]]]:
    """The decision's candidate and fact classes. SystemExit unless it classifies exactly the
    case's candidates and facts, each in JUDGE's terms and naming only what the case shows: a
    `superseded` fact names a candidate, any other class names facts, and a fact never itself."""
    case = cast(str, key["case"])
    refs = frozenset(cast(list[str], key["refs"]))
    want_c, want_f = cast(dict[str, object], key["candidates"]), cast(dict[str, object], key["facts"])
    got_c = cast(dict[str, object], decision.get("candidates", {}))
    got_f = cast(dict[str, object], decision.get("facts", {}))
    if set(got_c) != set(want_c) or set(got_f) != set(want_f):
        raise SystemExit(f"{case}: the decision does not classify exactly the case's candidates and facts")
    candidates: dict[str, Classed[CandidateVerb]] = {}
    for ref, text in got_c.items():
        got = candidate_class(text) if isinstance(text, str) else None
        if got is None:
            raise SystemExit(f"{case}: {ref} has an unknown classification {text!r}")
        if not got.names <= refs:
            raise SystemExit(f"{case}: {ref} names {text}, which the case does not show")
        candidates[ref] = got
    facts: dict[str, Classed[FactVerb]] = {}
    for mid, text in got_f.items():
        got = fact_class(text) if isinstance(text, str) else None
        if got is None:
            raise SystemExit(f"{case}: {mid} has an unknown classification {text!r}")
        if not got.names <= (frozenset(want_c) if got.verb == "superseded" else refs - {mid}):
            raise SystemExit(f"{case}: {mid} names {text}, which the case does not show")
        facts[mid] = got
    return candidates, facts


def misfits(key: JsonObject, decision: JsonObject) -> tuple[list[str], list[str]]:
    """(request-level misfits, memory-level misfits) as ID-only strings, or SystemExit on a malformed
    decision or key. A fact misfit is request-level when either class names a candidate."""
    want_c, want_f = classes(key, key)
    got_c, got_f = classes(key, decision)
    request = [f"{ref} expect {want.text()} got {got_c[ref].text()}"
               for ref, want in want_c.items() if got_c[ref] != want]
    memory: list[str] = []
    for mid, want in want_f.items():
        got = got_f[mid]
        if got != want:
            line = f"{mid} expect {want.text()} got {got.text()}"
            (request if "superseded" in (want.verb, got.verb) else memory).append(line)
    return request, memory


def off_label(rows: list[JsonObject]) -> OffLabel:
    """The off-label drops of an E-synth run, from its rows (`eval_admission.score_synth`)."""
    found: OffLabel = {}
    for row in rows:
        for mid in cast(list[str], row["dropped_off_label"]):
            found.setdefault(cast(str, row["item"]), {}).setdefault(mid, []).append(cast(str, row["target"]))
    return {item: {mid: sorted(found[item][mid]) for mid in sorted(found[item])} for item in sorted(found)}


def dropped_on_memory(drops: OffLabel) -> dict[str, set[str]]:
    """Memory key → every memory ID an answer dropped off label on one of its requests."""
    out: dict[str, set[str]] = {}
    for item, mids in drops.items():
        out.setdefault(memory_of(item), set()).update(mids)
    return out


@dataclass(frozen=True, slots=True)
class Judged:
    item: str
    memory_id: str
    targets: tuple[str, ...]
    judged: Classed[FactVerb]


@dataclass(frozen=True, slots=True)
class Adjudication:
    """The judge's class for each off-label drop, the memories the verdict leaves out, and the
    sha256 of the files the judge decided on."""
    drops: tuple[Judged, ...]
    excluded: frozenset[str]
    judge_files: tuple[tuple[str, str], ...] = ()

    def scored(self, rows: list[JsonObject]) -> list[JsonObject]:
        """The E-synth rows the verdict scores: none on an excluded memory, whatever the target."""
        return [r for r in rows if memory_of(cast(str, r["item"])) not in self.excluded]

    def wrong_outside(self, rows: list[JsonObject]) -> dict[str, int]:
        """Per target, its wrong drops on excluded memories, whose rows `scored` leaves out, so drop
        precision counts them apart: off-label drops of a fact the judge keeps or finds restating
        another, and drops of a fact the label asks to absorb (`dropped_unmerged`)."""
        out: dict[str, int] = {}
        for d in self.drops:
            if d.judged.verb in ("keep", "restates") and memory_of(d.item) in self.excluded:
                for target in d.targets:
                    out[target] = out.get(target, 0) + 1
        for r in rows:
            unmerged = len(cast(list[str], r["dropped_unmerged"]))
            if unmerged and memory_of(cast(str, r["item"])) in self.excluded:
                out[cast(str, r["target"])] = out.get(cast(str, r["target"]), 0) + unmerged
        return dict(sorted(out.items()))

    def record(self, rows: list[JsonObject]) -> JsonObject:
        return {"off_label_drops": [{"item": d.item, "memory_id": d.memory_id, "targets": list(d.targets),
                                     "judged": d.judged.text()} for d in self.drops],
                "excluded_memories": sorted(self.excluded), "wrong_outside": self.wrong_outside(rows),
                "items_scored": len({r["item"] for r in self.scored(rows)}), "judge_files": dict(self.judge_files)}


NO_DROPS = Adjudication((), frozenset())


def adjudicate(keys: list[JsonObject], decisions: list[JsonObject], drops: OffLabel) -> Adjudication:
    """The judge's classes for `drops`. SystemExit when the cases were made for other drops, the cases
    of one memory show different facts or not every off-label drop of the memory, or a decision is
    missing or malformed."""
    if {cast(str, k["item"]): k["off_label"] for k in keys} != drops or len(keys) != len(drops):
        raise SystemExit("the drop cases were made for other drops: run e_synth_audit.py drops on this run")
    by_case = decisions_by_case(decisions)
    if set(by_case) != {cast(str, k["case"]) for k in keys}:
        raise SystemExit(f"decisions cover {len(by_case)} cases, the drop cases are {len(keys)}")
    on_memory = dropped_on_memory(drops)
    shown: dict[str, set[str]] = {}
    judged: list[Judged] = []
    for key in keys:
        item = cast(str, key["item"])
        full = set(cast(dict[str, str], key["facts"]))
        if shown.setdefault(memory_of(item), full) != full:
            raise SystemExit(f"{key['case']}: the case shows other facts than another case of its memory")
        if not on_memory[memory_of(item)] <= full:
            raise SystemExit(f"{key['case']}: the case does not show every off-label drop of its memory")
        _, facts = classes(key, by_case[cast(str, key["case"])])
        judged += [Judged(item, mid, tuple(targets), facts[mid]) for mid, targets in drops[item].items()]
    return Adjudication(tuple(judged), frozenset(memory_of(d.item) for d in judged if d.judged.verb != "keep"))


def read_adjudication(folder: Path, drops: OffLabel, rules: Path) -> Adjudication:
    """`adjudicate` over <folder>/key.jsonl, written by `e_synth_audit.py drops`, and the judge's
    decisions (`judge_decisions`)."""
    files, decisions = judge_decisions(folder, rules)
    judged = adjudicate(read_jsonl(folder / "key.jsonl"), decisions, drops)
    return replace(judged, judge_files=tuple(sorted(files.items())))
