"""Evidence read from named Keeper turns, Board actions and Fusion receipts."""

from __future__ import annotations

from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from hashlib import sha256
import json
from pathlib import Path
import re
from urllib.parse import quote, urlencode

from masc_operator import OperatorError
from tool_call_log_paths import tool_call_log_paths


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def nonempty(value: object) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError("Expected non-blank text")
    return value


def slug(value: object) -> str:
    value = nonempty(value)
    require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]*", value) is not None, "Invalid identifier")
    return value


def encode(data: object) -> str:
    # Board resolves addresses in both prose and code blocks. Escape them at
    # the JSON layer so decoding recovers the exact submitted strings.
    return json.dumps(data, ensure_ascii=False, sort_keys=True, allow_nan=False).replace("@", r"\u0040")


@dataclass(frozen=True, slots=True)
class Submission:
    keeper: str
    operation_id: str
    turn_ref: str
    started_at: float
    completed_at: float
    reply: str


def operation(exchange: Callable[[str], tuple[int, dict]], keeper: str,
              operation_id: str, operator: str) -> dict:
    """Check both the operation and its original requester, even after a lost stream."""
    prefix = f"/api/v1/keepers/{quote(slug(keeper), safe='')}/chat/"
    path = prefix + "operations/" + quote(slug(operation_id), safe="")
    unknown = {"operation_id": operation_id, "state": None, "lookup": "unavailable"}
    try:
        status, op = exchange(path)
    except OperatorError:
        return unknown
    if status != 200:
        # Only the exact negative read from Keeper_chat_operation_read is
        # evidence of absence. Neither outcome authorizes a second dispatch.
        if (status == 404 and op.get("schema") == "masc.keeper_chat_operation.error.v1"
                and op.get("error") == "unknown_operation"
                and all(isinstance(op.get(k), str) and op[k].strip() for k in ("message", "incident_id"))
                and op.get("absent_operation") == {"keeper_name": keeper, "operation_id": operation_id}):
            return {**unknown, "lookup": "absent"}
        return unknown
    require(op["operation_id"] == operation_id and op["source_integrity"] == "intact",
            f"{keeper} operation identity or source mismatch")
    require(op["source"]["submitted_by"] == operator and op["source"]["thread_id"] == "keeper:" + keeper,
            "Operation belongs to another operator or thread")
    require(not op.get("batch_execution_id"), f"{keeper} shared a turn")
    return op


def read_submission(get: Callable[[str], dict], keeper: str, op: dict) -> Submission:
    """Fetch the exact terminal reply, including operations with multiple pages."""
    operation_id = op["operation_id"]
    prefix = f"/api/v1/keepers/{quote(slug(keeper), safe='')}/chat/"
    require(op["state"] == "Succeeded", "No successful operation yet")
    turn = nonempty(op["outcome_ref"])
    cursor = (-1, -1)
    params = {"operation_id": operation_id}
    replies: list[dict] = []
    while True:
        page = get(prefix + "events?" + urlencode(params))
        require(page["operation_id"] == operation_id, "Event page belongs to another operation")
        for row in page["events"]:
            event = row["event"]
            require(event["type"] != "batch_bound", f"{keeper} shared a turn")
            if event["type"] == "reply_details":
                replies.append(event)
        if page["has_more"] is False:
            break
        after = page["next_since_seq"], page["next_since_offset"]
        require(page["has_more"] is True and after > cursor, "Event cursor did not advance")
        cursor = after
        params = {**params, "since_seq": str(after[0]), "since_offset": str(after[1])}
    require(len(replies) == 1 and replies[0]["turn_ref"] == turn
            and replies[0]["turn_outcome"] == "visible_reply", f"{keeper} has no unique visible reply")
    return Submission(keeper, operation_id, turn, float(op["created_at"]),
                      float(op["completed_at"]), nonempty(replies[0]["reply"]))


def packet(spec: dict, replies: tuple[Submission, ...]) -> str:
    assignments = spec["assignments"]
    by_name = {s.keeper: s for s in replies}
    require(len(by_name) == len(replies) and set(by_name) == set(assignments) and bool(replies),
            "Need an independent answer from every assigned Keeper")
    require(len({s.operation_id for s in replies}) == len(replies), "Operation reused")
    return encode({
        "case_id": spec["case_id"], "question": spec["question"],
        "submissions": [
            {"source": source["source"], "reply": by_name[name].reply,
             **({"evidence": source["excerpt"]} if "excerpt" in source else {})}
            for name, source in sorted(assignments.items(), key=lambda pair: pair[1]["source"])
        ],
    })


@dataclass(frozen=True, slots=True)
class Route:
    revision: str
    cable: str
    settled: str
    degraded: str


def route(config: dict, spec: dict) -> Route:
    """Bind a single Board to Fusion path and its terminal reporters."""
    groups = [g for g in config["groups"] if g["id"] == spec["group"]]
    require(len(groups) == 1 and {m["name"] for m in groups[0]["members"]} == set(spec["assignments"]),
            "Live group and assignments differ")
    active = [(p, c) for p in config["patches"] if p["enabled"] for c in p["cables"]]

    def edge(source: str, candidates: list[tuple[dict, dict]]) -> tuple[dict, dict]:
        found = [(p, c) for p, c in candidates if c["fromJack"] == source]
        require(len(found) == 1 and found[0][0]["id"] == spec["patch"]
                and found[0][1]["fromJackProduced"], "Expected one active route for " + source)
        _, c = found[0]
        require(c["wake"] == "NOW" and c["whenFilter"] == "any"
                and c["gate"] is None and not c["excludeActor"], "Expected unconditional delivery")
        return found[0]

    board, fusion = "board:" + spec["board"], "fusion:" + spec["preset"]
    patch, cable = edge(board + ".out.post_published", active)
    require(cable["toJack"] == fusion + ".in.deliberate", "Unexpected review destination")
    other_routes = {board + ".out.comment_published", "domain:board.out.post_published",
                    "domain:board.out.comment_published"}
    require(not any(c["fromJack"] in other_routes for _, c in active),
            "Another patch could receive the review or its comments")

    # Board events are global, Fusion results are delivered inside the
    # originating patch even when another patch reuses a preset name.
    local = [(p, c) for p, c in active if p["id"] == spec["patch"]]

    def reporter(port: str) -> str:
        _, target = edge(fusion + ".out." + port, local)
        names = [n for n in spec["assignments"] if target["toJack"] == f"keeper:{n}.in.inbox"]
        require(len(names) == 1, "Terminal report must go to a group member")
        return names[0]

    return Route(nonempty(patch["revision"]), cable["id"], reporter("settled"), reporter("degraded"))


def reported_calls(value: dict | None) -> list[dict] | None:
    """An empty list means no invocation. None means incomplete observations."""
    if not isinstance(value, dict) or not isinstance(value.get("attempts"), list):
        return None
    counts = []
    for attempt in value["attempts"]:
        match attempt:
            case ["Not_invoked"]:
                continue
            case ["Reported", {"input": inputs, "output": outputs}]:
                counts.append({"input_tokens": inputs, "output_tokens": outputs})
            case _:  # Partial or unreported calls leave even nonzero subtotals incomplete.
                return None
    if any(type(value.get(k)) is not int or value[k] != len(counts)
           for k in ("observed_attempts", "total_attempts")):
        return None
    if not counts:
        # A seat rejected before the provider ran has no token readings.
        return [] if all(k in value and value[k] is None for k in ("input_tokens", "output_tokens")) else None
    total = totals(counts)
    if total is None or any(type(value.get(k)) is not int or value[k] != n for k, n in total.items()):
        return None
    return counts


def seat_usage(rows: list, aggregate: dict | None, outcomes: tuple[str, ...]) -> list[dict | None]:
    """Check the aggregate against the ordered attempts. Never charge it on top of the seats."""
    attempts = []
    seats = []
    for kind, node in rows:
        if kind not in outcomes:
            return [None]
        usage = node.get("usage")
        calls = reported_calls(usage)
        if calls is None:
            return [None]
        attempts.extend(usage["attempts"])
        if calls:
            seats.append(totals(calls))
    if (not seats or aggregate is None or reported_calls(aggregate) is None
            or attempts != aggregate["attempts"]):
        return [None]
    return seats


def fusion_usage(version: int, evidence: dict) -> list[dict | None] | None:
    # As in Fusion_evidence_store.read_without_attempts, v1 counts cannot
    # establish which calls reported usage. The decision is still readable.
    if version == 1:
        return None
    panels = seat_usage(evidence["panel"], evidence.get("panel_usage"), ("Answered", "Failed"))
    judges = seat_usage(evidence["judges"], evidence.get("judge_usage"), ("Synthesized", "Judge_failed"))
    return [*panels, totals(judges)]


def fusion(root: Path, spec: dict, cable: str, post_id: str, author: str, body: str) -> dict | None:
    """Join by exact route and subject. An emitted failure is not a verdict."""
    route_id = (spec["patch"], cable, spec["preset"], post_id)
    receipts = ((p, json.loads(p.read_bytes())) for p in (root / "patchbay/fusion-receipts").glob("*.json"))
    matches = [(p, r) for p, r in receipts if
               (r["patch_id"], r["cable_id"], r["preset_slug"], r["subject_key"]) == route_id]
    require(len(matches) <= 1, "Ambiguous Fusion receipt")
    if not matches:
        return None
    path, receipt = matches[0]
    run_id, phase = receipt["request_id"], receipt["phase"]
    # The host commits to the five fields by UTF-8 byte length. In particular
    # a degraded result has no prompt we can use to check the subject.
    parts = (*route_id, nonempty(receipt["event_id"]))
    framed = "".join(f"{len(part.encode())}:{part}" for part in parts).encode()
    digest = sha256(framed).hexdigest()
    require(type(receipt["schema_version"]) is int and receipt["schema_version"] == 2
            and path.name == digest + ".json"
            and run_id == "patchbay-fusion:" + digest, "Invalid Fusion receipt")
    if phase["state"] != "emitted":
        return None
    raw = (root / "fusion/evidence" / (run_id + ".json")).read_bytes()
    require(sha256(raw).hexdigest() == phase["evidence_revision_digest"], "Fusion evidence changed")
    record = json.loads(raw)
    version = record["schema_version"]
    require(type(version) is int and version in (1, 2), "Unsupported Fusion evidence version")
    require(record["run_id"] == run_id and record["preset"] == spec["preset"]
            and record["target"] == {"kind": "patchbay_signal_target", "patch_id": spec["patch"],
                                     "cable_id": cable}, "Fusion target mismatch")
    result = record["body"]
    proof = {"run_id": run_id, "digest": phase["evidence_revision_digest"], "outcome": phase["port"]}
    if phase["port"] == "degraded":
        require(result["kind"] == "degraded_terminal", "Inconsistent unsuccessful receipt")
        return {**proof, "usage": None, "reason": result["reason"]["kind"]}
    require(phase["port"] == "settled" and result["kind"] == "settled_evidence", "Unknown Fusion outcome")
    evidence = result["evidence"]
    # The Board brief carries one headline, then its title line and the body.
    # Additional comments or other material invalidate this reviewed input.
    _, separator, content = evidence["question"].partition("\n\n")
    expected = f"Board post {post_id} by {author}: {spec['case_id']}\n{body}"
    require(bool(separator) and content == expected, "Fusion received different or additional material")
    require(evidence["judge"][0] == "Ok", "Missing final judgment")
    return {**proof, "usage": fusion_usage(version, evidence),
            "routes": [{"order": r["route"], "answered_by": r.get("answered_by"),
                        "failed_attempts": len(r["failed_attempts"])} for r in evidence["seat_routes"]],
            "answer": nonempty(evidence["judge"][1]["resolved_answer"])}


def days(start: float, end: float) -> Iterator[date]:
    day = datetime.fromtimestamp(start, timezone.utc).date()
    last = datetime.fromtimestamp(end, timezone.utc).date()
    while day <= last:
        yield day
        day += timedelta(days=1)


def rows(paths: Iterable[Path], needles: tuple[bytes, ...]) -> Iterator[dict]:
    """Filter large journals before decoding. Only structured fields identify the record."""
    for path in paths:
        if path.is_file():
            with path.open("rb") as stream:
                for line in stream:
                    if any(key in line for key in needles):
                        yield json.loads(line)


@dataclass(frozen=True, slots=True)
class FinalTurn:
    ref: str
    opened_at: float
    shared: bool
    closed_at: float | None
    outcome: str | None


def final_turn(base: Path, comment: dict, run_id: str) -> FinalTurn:
    # The Board entry alone names the writer, not which turn filed it.
    post_id = comment["postId"]
    day = datetime.fromisoformat(comment["createdAtIso"]).astimezone(timezone.utc)
    path = base / ".masc/tool_calls" / day.strftime("%Y-%m/%d.jsonl")
    expected = {
        "schema": "masc.board-action-evidence/v1", "kind": "comment_added",
        "post_id": post_id, "comment_id": comment["commentId"],
        "parent_id": None, "author": comment["author"],
    }
    refs = {
        row["tool_observation"]["turn_ref"]
        for row in rows(tool_call_log_paths(base, path), (comment["commentId"].encode(),))
        if row.get("board_action_evidence") == expected and row.get("keeper") == comment["author"]
        and row.get("disposition") == "completed"
    }
    require(len(refs) == 1, "No unique comment turn in the tool journal")
    ref = nonempty(next(iter(refs)))
    # The comment id proves the write. The input event proves *why* this
    # Keeper wrote it. Do not attribute a concurrent chat to the review.
    event = {"kind": "patchbay_event", "event": "pb-fusion-" + run_id.split(":", 1)[1]}
    turns = base / ".masc/keepers" / slug(comment["author"]) / "turns.jsonl"
    # A close names the byte offset of its open, not the previous row.
    with turns.open("rb") as stream:
        offset = 0
        shared = False
        opened: tuple[int, float] | None = None
        token = ref.encode()
        for line in stream:
            if not line.endswith(b"\n"):
                break
            if opened is None and token in line:
                row = json.loads(line)
                if row["line"] == "opened" and row["turn_ref"] == ref:
                    require(event in row["stimuli"], "Comment does not belong to this Fusion event")
                    opened = (offset, float(row["at"]))
                    shared = len(row["stimuli"]) > 1
            elif opened is not None:
                row = json.loads(line)
                if row["line"] == "closed" and row["turn"] == opened[0]:
                    return FinalTurn(ref, opened[1], shared, float(row["at"]), nonempty(row["outcome"]))
            offset += len(line)
    if opened is None:
        raise ValueError("Comment turn is missing")
    return FinalTurn(ref, opened[1], shared, None, None)


def totals(parts: Iterable[dict | None]) -> dict | None:
    entries = tuple(parts)
    if not entries:
        return None
    keys = ("input_tokens", "output_tokens")
    if any(item is None or type(item.get(k)) is not int or item[k] < 0 for item in entries for k in keys):
        return None
    return {k: sum(item[k] for item in entries if item is not None) for k in keys}


def usage_by_turn(root: Path, turns: tuple[tuple[str, str], ...], dates: Iterable[date]) -> list[dict]:
    """Do not infer a price, extrapolate missing deltas or charge a concurrent turn."""
    paths = (root / "costs" / day.strftime("%Y-%m/%d.jsonl") for day in sorted(set(dates)))
    records: dict[tuple[str, str], list[dict]] = {turn: [] for turn in turns}
    for row in rows(paths, tuple(ref.rsplit("#", 1)[0].encode() for _, ref in turns)):
        if row.get("usage_projection") in ("resolved_delta", "resolved_attempt_delta"):
            key = (row["agent"], f"{row.get('trace_id')}#{row.get('keeper_turn_id')}")
            if key in records:
                records[key].append(row)

    def identity(delta: dict) -> tuple:
        ordinal = delta["agent_core_turn_ordinal"]
        if delta["usage_projection"] == "resolved_delta":
            return (ordinal,)
        return (ordinal, delta["routing_run_id"], delta["lane_attempt_index"],
                delta["runtime_id"], delta["reading_index"])

    def entry(name: str, ref: str, deltas: list[dict]) -> dict:
        known = (all(d.get("usage_missing") is False and d.get("usage_trust") == "trusted"
                     and not d.get("usage_anomaly") for d in deltas)
                 and len({identity(d) for d in deltas}) == len(deltas))
        return {"keeper": name, "turn_ref": ref, "models": sorted({d["model"] for d in deltas}),
                "usage": totals(deltas) if known else None}

    return [entry(*turn, deltas) for turn, deltas in records.items()]


def measurement(base: Path, submissions: tuple[Submission, ...], review: dict,
                published_iso: str, comment: dict) -> dict:
    start = min(r.started_at for r in submissions)
    received = max(r.completed_at for r in submissions)
    published = datetime.fromisoformat(published_iso).timestamp()
    end = datetime.fromisoformat(comment["createdAtIso"]).timestamp()
    final = final_turn(base, comment, review["run_id"])
    turns = tuple((r.keeper, r.turn_ref) for r in submissions) + ((comment["author"], final.ref),)
    keepers = usage_by_turn(base / ".masc", turns, days(start, final.closed_at or end))
    components = [entry["usage"] for entry in keepers] + (review["usage"] or [None])
    return {
        "keepers": keepers, "final_turn": final.ref, "fusion_usage": review["usage"],
        "final_closed_at": final.closed_at, "final_outcome": final.outcome, "shared_final_turn": final.shared,
        "reported_tokens": None if final.shared or final.outcome != "completed" else totals(components),
        "first_round_seconds": received - start,
        # Board timestamps have second precision. Preserve an unmeasurable
        # boundary rather than inventing zero or reporting a negative duration.
        "handoff_seconds": published - received if published >= received else None,
        "fusion_and_delivery_seconds": final.opened_at - published if final.opened_at >= published else None,
        "report_seconds": end - final.opened_at if end >= final.opened_at else None,
        "seconds_to_comment": end - start if end >= start else None, "cost_usd": None,
    }
