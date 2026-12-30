"""Compare pinned citations with one authoritative export. Never rewrite a document."""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
from enum import Flag, auto
from functools import partial
from graphlib import CycleError, TopologicalSorter
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from protocol import InvalidInput, Source, evidence, object_value, serve, stable_id, string


def identifier(value: object, key: str) -> str:
    text = string(value, key)
    if text.strip() != text or not text.isprintable():
        raise InvalidInput(f"invalid {key}")
    return text


def export(binding: dict, source: Source) -> tuple[list[dict], list[dict]]:
    specs = binding.get("sources")
    if not isinstance(specs, list) or len(specs) != 1:
        raise InvalidInput("bind one source")
    spec = object_value(specs[0], "source binding")
    if not source.complete or source.source_id != identifier(spec.get("source_id"), "source_id"):
        raise InvalidInput("incomplete or unrelated export")
    if spec.get("kind") == "snapshot_file":
        records = [object_value(item.get("record"), "record") for item in source.observations]
        captured = [] if source.snapshot_evidence is None else evidence([source.snapshot_evidence])
        return records, captured
    if spec.get("kind") != "lane_output" or len(source.observations) != 1:
        raise InvalidInput("expected one completed Lane output")
    envelope, = source.observations
    producer = object_value(envelope.get("producer"), "producer")
    if (envelope.get("kind") != "lane_output" or spec.get("selection") != "latest_completed"
            or producer.get("instance_id") != source.incarnation
            or producer.get("installation_id") != identifier(spec.get("installation_id"), "installation_id")
            or producer.get("output_id") != identifier(spec.get("output_id"), "output_id")):
        raise InvalidInput("unmatched Lane output")
    rows = object_value(envelope.get("output"), "output").get("rows")
    if not isinstance(rows, list):
        raise InvalidInput("missing export rows")
    return ([object_value(object_value(row, "row").get("fields"), "fields") for row in rows],
            evidence(envelope.get("evidence", [])))


@dataclass(frozen=True, order=True)
class Citation:
    item_id: str
    revision: str

    @classmethod
    def read(cls, value: object) -> Citation:
        ref = object_value(value, "citation")
        if set(ref) != {"item_id", "revision"}:
            raise InvalidInput("expected one pinned revision")
        return cls(identifier(ref["item_id"], "item_id"), identifier(ref["revision"], "revision"))


@dataclass(frozen=True)
class Item:
    kind: str
    revision: str
    inputs: tuple[Citation, ...]


def registry(scope: str, records: list[dict]) -> dict[str, Item]:
    items: dict[str, Item] = {}
    for record in records:
        if set(record) != {"scope", "item_id", "kind", "revision", "inputs"} or record["scope"] != scope:
            raise InvalidInput("unexpected record or scope")
        key = identifier(record["item_id"], "item_id")
        kind = identifier(record["kind"], "kind")
        if kind not in {"source", "document", "summary", "decision"} or not isinstance(record["inputs"], list):
            raise InvalidInput("invalid item kind or inputs")
        refs = tuple(sorted({Citation.read(value) for value in record["inputs"]}))
        if (kind == "source") != (not refs):
            raise InvalidInput("only original sources have no inputs")
        item = Item(kind, identifier(record["revision"], "revision"), refs)
        if items.setdefault(key, item) != item:
            raise InvalidInput("conflicting current records")
    return items


class Impact(Flag):
    NONE = 0
    CHANGED = auto()
    MISSING = auto()


states = {
    Impact.NONE: "aligned",
    Impact.CHANGED: "review",
    Impact.MISSING: "missing",
    Impact.CHANGED | Impact.MISSING: "mixed",
}


def trace(scope: str, items: dict[str, Item], max_reply_bytes: int) -> list[dict]:
    # Follow an edge only if this export actually describes the cited revision.
    # The current revision's parents cannot explain a historical citation.
    graph = TopologicalSorter()
    # A large current revision can be cited by many rows. Its value alone
    # may exceed the reply envelope when expanded. Check this lower bound
    # before constructing any reasons. The protocol checks the exact frame.
    current_bytes = {key: len(item.revision.encode("utf-8")) for key, item in items.items()}
    if sum(current_bytes.get(ref.item_id, 0) for item in items.values() for ref in item.inputs) > max_reply_bytes:
        raise InvalidInput("expanded citations exceed max_reply_bytes")
    for key, item in items.items():
        graph.add(key, *(ref.item_id for ref in item.inputs
                         if ref.item_id in items and items[ref.item_id].revision == ref.revision))
    impacts: dict[str, Impact] = {}
    rows = {}
    try:
        graph.prepare()
    except CycleError as error:
        raise InvalidInput("cycle among cited revisions") from error
    while graph.is_active():
        for key in graph.get_ready():
            item = items[key]
            impact = Impact.NONE
            inputs, reasons = [], []
            for ref in item.inputs:
                parent = items.get(ref.item_id)
                if parent is None:
                    effect = Impact.MISSING
                    reasons.append(f"{ref.item_id} {ref.revision}판의 현행 자료 없음")
                elif parent.revision != ref.revision:
                    effect = Impact.CHANGED
                    reasons.append(f"{ref.item_id} 인용 {ref.revision}판 · 현행 {parent.revision}판")
                else:
                    effect = impacts[ref.item_id]
                    if effect:
                        reasons.append(f"{ref.item_id} {ref.revision}판의 근거 확인 필요")
                inputs.append({"item_id": ref.item_id, "cited": ref.revision,
                               "current": parent.revision if parent else None, "state": states[effect]})
                impact |= effect
            impacts[key] = impact
            normal = "원문으로 등록" if not inputs else "등록된 모든 인용 판본 일치"
            rows[key] = {"scope": scope, "item_id": key, "kind": item.kind, "revision": item.revision,
                         "state": states[impact], "reason": " / ".join(reasons) or normal, "inputs": inputs}
            graph.done(key)
    return [rows[key] for key in sorted(rows)]


def observe(binding: dict, sources: tuple[Source, ...], *, max_reply_bytes: int) -> dict:
    if len(sources) != 1:
        raise InvalidInput("expected one source")
    source, = sources
    scope = source.source_id
    coverage = source.coverage(set())
    try:
        records, captured = export(binding, source)
        results = trace(scope, registry(scope, records), max_reply_bytes)
        counts = Counter(row["state"] for row in results)
        summary = {"total": f"{len(results)}건", "counts": {state: counts[state] for state in states.values()},
                   "attention": (f"판본 차이 {counts['review']}건 · 자료 누락 {counts['missing']}건"
                                 f" · 둘 다 {counts['mixed']}건")}
    except InvalidInput as error:
        coverage.update(complete=False, detail=source.detail or str(error))
        captured = []
        results = [{"state": "unavailable", "reason": "적용 범위와 원장 전체를 확인하세요."}]
        summary = {"total": "확인 불가", "counts": None, "attention": "집계 보류"}

    now = time.time()

    def row(lane: str, key: str | None, title: str, fields: dict) -> dict:
        return {"id": stable_id(scope, lane, fields), "subject_id": stable_id(scope, lane, key),
                "kind": "value", "lane_id": lane, "title": title, "fields": fields, "observed_at": now,
                "clock": None, "actor": None, "evidence": [], "related_ids": []}

    # Keep the retained export out of the named notification output.
    summary["reference"] = " · ".join(ref["uri"] for ref in captured) or "보관 참조 없음"
    register = row("register", None, "마지막 관측의 판본 대조", summary)
    register["evidence"] = captured
    rows = [register]
    for fields in results:
        key = fields.get("item_id")
        title = f"{scope} · {key} · {fields['revision']}판" if key else "출처 원장 확인 불가"
        rows.append(row("lineage", key, title, fields))
    return {"rows": rows, "coverage": [coverage]}


def text_summary(result: dict) -> str:
    totals = result["rows"][0]["fields"]
    return f"판본 대조 {totals['total']} · {totals['attention']}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--max-reply-bytes", type=int, required=True)
    limit = parser.parse_args().max_reply_bytes
    serve("source-lineage", partial(observe, max_reply_bytes=limit), text_summary=text_summary,
          max_reply_bytes=limit)
