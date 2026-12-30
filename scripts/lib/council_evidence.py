"""Evidence read from named Keeper turns, Board actions and panel receipts."""

from __future__ import annotations

from collections.abc import Callable, Iterable, Iterator
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from enum import StrEnum
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import sys
from urllib.parse import quote, urlencode

from masc_operator import OperatorError
from tool_call_log_paths import dated_log_paths, tool_call_log_paths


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


def operation_time(value: object) -> float | None:
    """Keeper_chat_operation.validate_timestamp plus a representable UTC day."""
    if type(value) not in (int, float) or value < 0:
        return None
    try:
        datetime.fromtimestamp(value, timezone.utc)
        return float(value)
    except (ValueError, OverflowError, OSError):
        return None


@dataclass(frozen=True, slots=True)
class Submission:
    keeper: str
    operation_id: str
    turn_ref: str
    started_at: float | None
    completed_at: float | None
    reply: str

    @classmethod
    def from_archive(cls, row: dict) -> Submission:
        return cls(**{**row, "started_at": operation_time(row.get("started_at")),
                      "completed_at": operation_time(row.get("completed_at"))})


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
    return Submission(keeper, operation_id, turn, operation_time(op.get("created_at")),
                      operation_time(op.get("completed_at")), nonempty(replies[0]["reply"]))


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
    """Bind a single path from the Board to the panel and its terminal reporters."""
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

    board, target_panel = "board:" + spec["board"], "panel:" + spec["preset"]
    patch, cable = edge(board + ".out.post_published", active)
    require(cable["toJack"] == target_panel + ".in.deliberate", "Unexpected review destination")
    other_routes = {board + ".out.comment_published", "domain:board.out.post_published",
                    "domain:board.out.comment_published"}
    require(not any(c["fromJack"] in other_routes for _, c in active),
            "Another patch could receive the review or its comments")

    # Board events are global, panel results are delivered inside the
    # originating patch even when another patch reuses a preset name.
    local = [(p, c) for p, c in active if p["id"] == spec["patch"]]

    def reporter(port: str) -> str:
        _, target = edge(target_panel + ".out." + port, local)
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
    require(isinstance(rows, list), "Expected seat records")
    attempts = []
    seats = []
    for kind, node in rows:
        require(isinstance(node, dict), "Expected seat data")
        if kind not in outcomes:
            return [None]
        usage = node.get("usage")
        calls = reported_calls(usage)
        if calls is None or (not calls and kind in ("Answered", "Synthesized")):
            return [None]
        attempts.extend(usage["attempts"])
        if calls:
            seats.append(totals(calls))
    if aggregate is None or reported_calls(aggregate) is None or attempts != aggregate["attempts"]:
        return [None]
    return seats


def panel_usage(evidence: dict) -> list[dict | None]:
    panels = seat_usage(evidence["panel"], evidence.get("panel_usage"), ("Answered", "Failed"))
    judges = seat_usage(evidence["judges"], evidence.get("judge_usage"), ("Synthesized", "Judge_failed"))
    # A graph without comparisons has no comparison charge to add.
    return [*panels, totals(judges)] if judges else panels


def evidence_object(pairs: list[tuple[str, object]]) -> dict[str, object]:
    """Do not let a second output or observation field overwrite the first."""
    fields = dict(pairs)
    require(len(fields) == len(pairs), "Repeated panel evidence field")
    return fields


def utility_id(value: object) -> str:
    """Utility ids follow Patchbay_first_class.validate_slug."""
    name = nonempty(value)
    require(len(name) <= 64 and re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", name) is not None,
            "Invalid model utility ID")
    return name


def comparison_result(synthesis: dict) -> dict:
    """Keep the recorded decision separate from the comparison's own wording."""
    text = synthesis.get("resolved_answer")
    decision = synthesis.get("decision")
    match decision:
        case ["Answer", answer]:
            nonempty(answer)
        case ["Recommend", {"action": action, "rationale": rationale, **extra}] if not extra:
            nonempty(action)
            nonempty(rationale)
        case ["Insufficient", {"missing_for_decision": list() as missing, **extra}] if not extra:
            require(isinstance(text, str) and all(isinstance(item, str) for item in missing),
                    "Invalid comparison deferral")
            return {"answer": text, "decision": decision}
        case _:
            raise ValueError("Invalid comparison decision")
    return {"answer": nonempty(text), "decision": decision}


def check_failure(group: str, failure: object) -> None:
    """Check the stored failure variant without exposing its provider message."""
    match group, failure:
        case _, ["Timeout"]:
            return
        case _, ["Provider_error" | "Empty_response" | "Unknown_route", str()]:
            return
        case "panel", ["Bridge_error" | "Invalid_structured_response", str()]:
            return
        case "panel", ["Invalid_max_output_tokens", value] if type(value) is int:
            return
        case "panel", ["Invalid_timeout_s", value] if type(value) is float and math.isfinite(value):
            return
        case "judges", ["Empty_result"]:
            return
        case "judges", ["Build_error" | "Parse_error", str()]:
            return
        case _:
            raise ValueError("Invalid model or comparison failure")


def observation(group: str, row: object) -> tuple[str, dict | None]:
    """Read the identity even on a failed call. Usage is checked separately."""
    match group, row:
        case "panel", ["Answered", {"model": source, "answer": text, **extra}]:
            answer = {"answer": nonempty(text)}
        case "judges", ["Synthesized", {"role": ["Comparison", source],
                                       "synthesis": dict() as synthesis, **extra}]:
            answer = comparison_result(synthesis)
        case "panel", ["Failed", {"failed_model": source, "reason": failure, **extra}]:
            check_failure(group, failure)
            answer = None
        case "judges", ["Judge_failed", {"failed_role": ["Comparison", source], "failure": failure, **extra}]:
            check_failure(group, failure)
            answer = None
        case _:
            raise ValueError("Invalid model or comparison observation")
    require(extra.keys() <= {"usage"}, "Unexpected model observation fields")
    return utility_id(source), answer


def check_shortage(shortage: object) -> None:
    match shortage:
        case ["No_panel_answers", {"total": total, **extra}] if not extra:
            require(type(total) is int and total > 0, "Invalid collection size")
        case ["Quorum_shortfall", {"answered": n, "required": minimum, **extra}] if not extra:
            require(type(n) is int and type(minimum) is int and 0 < n < minimum, "Invalid collection shortfall")
        case _:
            raise ValueError("Invalid collection shortage")


def terminal_reason(reason: object) -> str:
    """Only setup failures and interrupted runs have no execution evidence."""
    match reason:
        case {"kind": "invalid_seat_graph", "detail": detail, **extra} if not extra:
            nonempty(detail)
            return "invalid_seat_graph"
        case {"kind": "ref_resolution_failed", "ref_kind": kind, "ref_id": ref,
              "detail": detail, **extra} if not extra:
            nonempty(kind)
            nonempty(ref)
            nonempty(detail)
            return "ref_resolution_failed"
        case {"kind": "interrupted_unknown_outcome", **extra} if not extra:
            return "interrupted_unknown_outcome"
        case _:
            raise ValueError("Invalid terminal reason without execution evidence")


def step_reference(reference: object) -> tuple[str, str]:
    match reference:
        case ["Panel_seat", name]:
            return utility_id(name), "panel"
        case ["Judge_seat", ["Comparison", name]]:
            return utility_id(name), "judges"
        case _:
            raise ValueError("Invalid model step reference")


def public_output(evidence: dict, *, port: str) -> dict:
    """Resolve the designated results or the public reason the run was blocked."""
    require(evidence.keys() <= {"question", "panel", "judges", "output", "panel_usage", "judge_usage",
                                "seat_routes", "tool_trace"}, "Unexpected panel evidence fields")
    observed: dict[str, tuple[str, dict | None]] = {}
    for group in ("panel", "judges"):
        records = evidence.get(group)
        if not isinstance(records, list):
            raise ValueError("Missing model or comparison observations")
        for row in records:
            name, answer = observation(group, row)
            require(name not in observed, "Ambiguous model observation for " + name)
            observed[name] = group, answer

    def lookup(reference: object) -> tuple[str, str, dict | None]:
        name, expected = step_reference(reference)
        found = observed.get(name)
        if found is None or found[0] != expected:
            raise ValueError("Unconfirmed panel output for " + name)
        return name, expected, found[1]

    def select(reference: object) -> tuple[str, dict]:
        name, _, answer = lookup(reference)
        if answer is None:
            raise ValueError("Failed call cannot supply an answer for " + name)
        return name, answer

    def blocked_reason(cause: object, *, input_id: str | None = None) -> str:
        match cause:
            case ["Failed_input", reference]:
                failed, group, answer = lookup(reference)
                require(answer is None, "The designated call succeeded")
                require(input_id not in observed or input_id == failed, "Input failed for a different reason")
                return "model_call_failed" if group == "panel" else "judge_failed_terminal"
            case ["Too_few_inputs", {"collector": collector, "shortage": shortage, **extra}] if not extra:
                require(utility_id(collector) not in observed, "Collector ID also identifies a call")
                require(input_id not in observed and input_id != collector, "Invalid blocked input")
                check_shortage(shortage)
                return "panel_quorum_skipped"
            case _:
                raise ValueError("Invalid cause of a missing response")

    match port, evidence.get("output"):
        case "settled", ["Returned", reference]:
            _, response = select(reference)
            return response
        case "settled", ["Collected", {"responses": list() as references,
                                      "missing": list() as missing, **extra}] if references and not extra:
            responses = [{"id": name, **response} for name, response in map(select, references)]
            seen = {r["id"] for r in responses}
            require(len(seen) == len(responses), "Repeated panel output")
            for item in missing:
                require(isinstance(item, dict) and item.keys() == {"input_id", "blocked_by"},
                        "Missing input has no identified cause")
                name = utility_id(item["input_id"])
                require(name not in seen, "Repeated collection input")
                blocked_reason(item["blocked_by"], input_id=name)
                seen.add(name)
            return {"responses": responses, "missing_count": len(missing)}
        case "degraded", ["Blocked", cause]:
            return {"reason": blocked_reason(cause)}
        case _:
            raise ValueError("Missing panel output or inconsistent delivery port")


class PanelPhase(StrEnum):
    DISPATCHED = "dispatched"
    TERMINAL_PENDING_EMIT = "terminal_pending_emit"
    EMITTED = "emitted"

    @classmethod
    def read(cls, phase: dict) -> PanelPhase:
        """Match Patchbay_panel_receipt.receipt_phase_of_yojson."""
        state = cls(phase["state"])
        fields = {"state"}
        if state is not cls.DISPATCHED:
            fields.update(("port", "evidence_revision_digest"))
        if state is cls.TERMINAL_PENDING_EMIT:
            fields.add("ended_at")
            ended = phase.get("ended_at")
            require(type(ended) is int or (type(ended) is float and math.isfinite(ended)),
                    "Invalid terminal timestamp")
        require(set(phase) == fields, "Inconsistent panel phase fields")
        return state


@dataclass(frozen=True, slots=True)
class PanelResult:
    proof: dict
    evidence: dict | None

    def report(self) -> dict:
        """Only a status report asks for statistics. The proof stands on its own."""
        if self.evidence is None:
            return {**self.proof, "usage": None}
        report = dict(self.proof)
        try:
            report["usage"] = panel_usage(self.evidence)
            if None in report["usage"]:
                report["usage_issue"] = "Not all panel usage totals could be verified against the attempts"
        except (KeyError, TypeError, ValueError):
            report.update(usage=None, usage_issue="Invalid panel usage records")
        try:
            routes = self.evidence["seat_routes"]
            require(isinstance(routes, list), "Expected seat routes")
            entries = []
            known = {(observation(group, row)[0], group)
                     for group in ("panel", "judges") for row in self.evidence[group]}
            for route in routes:
                name, group = step_reference(route["seat"])
                require((name, group) in known, "Missing or duplicate step for this route")
                known.remove((name, group))
                require(isinstance(route["failed_attempts"], list), "Expected seat attempts")
                if route.get("answered_by") is not None:
                    nonempty(route["answered_by"])
                entries.append({"id": name, "kind": "model" if group == "panel" else "compare",
                                "order": nonempty(route["route"]), "answered_by": route.get("answered_by"),
                                "failed_attempts": len(route["failed_attempts"])})
            report["routes"] = entries
        except (KeyError, TypeError, ValueError):
            report.update(routes=None, routes_issue="Invalid panel seat routes")
        return report


@dataclass(frozen=True, slots=True)
class PanelReceipt:
    run_id: str
    state: PanelPhase
    result: PanelResult | None

    @property
    def emitted(self) -> PanelResult | None:
        return self.result if self.state is PanelPhase.EMITTED else None


def panel(root: Path, spec: dict, cable: str, post_id: str, author: str, body: str) -> PanelReceipt | None:
    """The original Board event ID is part of the key. The passage log can expire."""
    identity = (spec["patch"], cable, spec["preset"], post_id)
    candidate = None
    store = root / "patchbay/panel-receipts"
    if not store.exists():
        return None
    for path in store.iterdir():
        if not re.fullmatch(r"[0-9a-f]{64}\.json", path.name):
            continue
        try:
            require(not path.is_symlink() and path.is_file(), "Not a receipt file")
            receipt = json.loads(path.read_bytes())
            route_id = tuple(nonempty(receipt[k]) for k in ("patch_id", "cable_id", "preset_slug", "subject_key"))
        except (OSError, ValueError, KeyError, TypeError) as exc:
            # An unreadable identity is unknown. Never report it as another case
            # or discard a known match for having a malformed phase or digest.
            print(f"Cannot identify panel receipt {path.name}: {exc}", file=sys.stderr)
            continue
        if route_id == identity:
            require(candidate is None, "Ambiguous panel receipt")
            candidate = path, receipt
    return None if candidate is None else read_panel(root, spec, cable, post_id, author, body, *candidate)


def read_panel(root: Path, spec: dict, cable: str, post_id: str, author: str, body: str,
                path: Path, receipt: dict) -> PanelReceipt:
    """Verify the source, evidence and outcome without reading usage or seat routing."""
    route_id = (spec["patch"], cable, spec["preset"], post_id)
    require((receipt["patch_id"], receipt["cable_id"], receipt["preset_slug"], receipt["subject_key"])
            == route_id, "Panel receipt belongs to another route or subject")
    run_id, phase = receipt["request_id"], receipt["phase"]
    # The host commits to the five fields by UTF-8 byte length. Setup failures
    # and interrupted runs have no question we can use to check the subject.
    parts = (*route_id, nonempty(receipt["event_id"]))
    framed = "".join(f"{len(part.encode())}:{part}" for part in parts).encode()
    digest = sha256(framed).hexdigest()
    require(type(receipt["schema_version"]) is int and receipt["schema_version"] == 2
            and path.name == digest + ".json"
            and run_id == "patchbay-panel:" + digest, "Invalid panel receipt")
    state = PanelPhase.read(phase)
    if state is PanelPhase.DISPATCHED:
        return PanelReceipt(run_id, state, None)
    raw = (root / "panel/evidence" / (run_id + ".json")).read_bytes()
    require(sha256(raw).hexdigest() == phase["evidence_revision_digest"], "Panel evidence changed")
    record = json.loads(raw, object_pairs_hook=evidence_object)
    version = record["schema_version"]
    require(type(version) is int and version == 3, "Unsupported panel evidence version")
    require(record["run_id"] == run_id and record["preset"] == spec["preset"]
            and record["target"] == {"kind": "patchbay_signal_target", "patch_id": spec["patch"],
                                     "cable_id": cable}, "Panel target mismatch")
    port = phase["port"]
    proof = {"run_id": run_id, "digest": phase["evidence_revision_digest"], "outcome": port}
    match record.get("body"):
        case {"kind": "degraded_terminal", "reason": reason, **extra} if not extra and port == "degraded":
            failure = PanelResult({**proof, "reason": terminal_reason(reason)}, None)
            return PanelReceipt(run_id, state, failure)
        case {"kind": "run_evidence", "evidence": dict() as evidence, **extra} if not extra:
            pass
        case _:
            raise ValueError("Invalid panel terminal body or delivery port")
    # The Board brief carries one headline, then its title line and the body.
    # Additional comments or other material invalidate this reviewed input.
    _, separator, content = nonempty(evidence.get("question")).partition("\n\n")
    expected = f"Board post {post_id} by {author}: {spec['case_id']}\n{body}"
    require(bool(separator) and content == expected, "The panel received different or additional material")
    answer = PanelResult({**proof, **public_output(evidence, port=port)}, evidence)
    return PanelReceipt(run_id, state, answer)


def recipient_receipt(root: Path, spec: dict, wiring: dict, post_id: str, author: str, body: str) -> dict:
    """A delivered passage identifies the exact receipt. Only that receipt proves the outcome."""
    source = "panel:" + spec["preset"]
    paths = dated_log_paths(root / "patchbay-passages")
    deliveries = set()
    for row in rows(paths, (post_id.encode(),)):
        event = row["event"]
        if (row["patch_id"], event["source"], event["subject_key"]) != (spec["patch"], source, post_id):
            continue
        match event["fact"]:
            case {"kind": "panel_settled"}:
                port = "settled"
            case {"kind": "panel_degraded"}:
                port = "degraded"
            case _:
                raise ValueError("Unknown panel fact")
        receiver, result = row["receiver"], row["outcome"]
        if receiver.get("kind") != "keeper" or receiver.get("name") != wiring[port]:
            continue
        if result["kind"] not in ("delivered", "already_held"):
            continue
        require(row["from"] == source + ".out." + port
                and row["to"] == "keeper:" + wiring[port] + ".in.inbox", "Wrong recipient route")
        pointer, = event["refs"]
        require(pointer["kind"] == "panel_run", "Missing run reference")
        run_id = nonempty(pointer["id"])
        prefix, separator, key = run_id.partition(":")
        require(prefix == "patchbay-panel" and separator and len(key) == sha256().digest_size * 2
                and bytes.fromhex(key).hex() == key, "Invalid panel request ID")
        require(event["event_id"] == "pb-panel-" + key
                and result["row_id"] == "patchbay-event:" + event["event_id"], "Wrong recipient event")
        deliveries.add((key, event["event_id"], pointer["revision_digest"], port))
    require(len(deliveries) == 1, "Missing or ambiguous handoff to the designated Keeper")
    (key, event_id, digest, port), = deliveries
    path = root / "patchbay/panel-receipts" / (key + ".json")
    # Patchbay_panel_host publishes to receivers before recording mark_emitted.
    # A recipient can have the correct event while the sender is still pending.
    receipt = json.loads(path.read_bytes())
    verified = read_panel(root, spec, wiring["cable"], post_id, author, body, path, receipt)
    require(verified.result is not None, "No stored panel terminal")
    proof = verified.result.proof
    require((proof["digest"], proof["outcome"]) == (digest, port), "Handoff and panel receipt disagree")
    return {**proof, "event_id": event_id, "reporter": wiring[port],
            "emission_state": verified.state}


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
                    if line.endswith(b"\n") and any(key in line for key in needles):
                        yield json.loads(line)


@dataclass(frozen=True, slots=True)
class FinalTurn:
    ref: str
    opened_at: float
    shared: bool
    closed_at: float | None
    outcome: str | None


def tool_turn_ref(row: dict) -> str:
    """Keeper_tool_call_log_context.turn_ref_of_ids owns the attribution. Observation is optional."""
    trace, number = nonempty(row["trace_id"]), row["keeper_turn_id"]
    # Keeper_id.Trace_id.of_string accepts 1 to 64 bytes of this ASCII alphabet.
    require(re.fullmatch(r"[A-Za-z0-9_-]{1,64}", trace) is not None, "Invalid Keeper trace identifier")
    require(type(number) is int, "Missing numeric Keeper turn")
    ref = f"{trace}#{number}"
    observed = row.get("tool_observation")
    if observed is not None:
        require(isinstance(observed, dict) and observed.get("turn_ref") == ref,
                "Missing or conflicting tool observation turn")
    return ref


def event_turns(base: Path, keeper: str, event_id: str) -> dict[str, FinalTurn]:
    """Index only admissions of this event. A retry can open another turn."""
    event = {"kind": "patchbay_event", "event": event_id}
    path = base / ".masc/keepers" / slug(keeper) / "turns.jsonl"
    turns: dict[str, FinalTurn] = {}
    offsets: dict[int, str] = {}
    with path.open("rb") as stream:
        offset = 0
        for line in stream:
            if not line.endswith(b"\n"):
                break
            at = offset
            offset += len(line)
            try:
                row = json.loads(line)
            except (json.JSONDecodeError, UnicodeDecodeError):
                # Preserve the log's byte coordinates. This line cannot attest
                # to either an admission or a closure of any particular turn.
                print(f"Unreadable Keeper turn record at byte {at}", file=sys.stderr)
                continue
            if not isinstance(row, dict):
                print(f"Invalid Keeper turn record at byte {at}", file=sys.stderr)
                continue
            if row.get("line") == "opened" and isinstance(row.get("stimuli"), list) and event in row["stimuli"]:
                ref = nonempty(row["turn_ref"])
                require(ref not in turns, "Duplicate turn reference for the same event")
                turns[ref] = FinalTurn(ref, float(row["at"]), len(row["stimuli"]) > 1, None, None)
                offsets[at] = ref
            elif row.get("line") == "closed" and type(row.get("turn")) is int and row["turn"] in offsets:
                ref = offsets[row["turn"]]
                first = turns[ref]
                require(first.closed_at is None, "Duplicate closure for the same admission")
                turns[ref] = FinalTurn(ref, first.opened_at, first.shared, float(row["at"]), nonempty(row["outcome"]))
    return turns


@dataclass(frozen=True, slots=True)
class TurnCalls:
    """One journal read, with independent attribution of tool effects and Board writes."""
    turns: dict[str, FinalTurn]
    tools: tuple[dict, ...]
    board_claims: tuple[tuple[dict, ...], ...]

    def source(self, row: dict) -> FinalTurn | None:
        trace, number = row.get("trace_id"), row.get("keeper_turn_id")
        if type(number) is not int or f"{trace}#{number}" not in self.turns:
            return None
        return self.turns[tool_turn_ref(row)]

    def executions(self) -> Iterator[tuple[FinalTurn, dict]]:
        for row in self.tools:
            turn = self.source(row)
            if turn is not None:
                yield turn, row

    def comments(self) -> Iterator[tuple[FinalTurn, dict]]:
        for entries in self.board_claims:
            for row in entries:
                turn = self.source(row)
                if turn is not None:
                    require(len(entries) == 1, "Conflicting receipts for the same Board comment")
                    yield turn, row


def turn_calls(base: Path, keeper: str, turns: dict[str, FinalTurn], post_id: str, *,
               comment_id: str | None = None, tools: tuple[str, ...] = ()) -> TurnCalls:
    """Read named calls and comment receipts once.

    The workspace's empirical-council skill consumes executions() and all
    top-level comments to verify a linked report. Closure needs one comment.
    """
    dates = set()
    now = datetime.now(timezone.utc).timestamp()
    for turn in turns.values():
        dates.update(days(turn.opened_at, turn.closed_at if turn.closed_at is not None else now))
    paths = (file for day in sorted(dates)
             for file in tool_call_log_paths(base, base / ".masc/tool_calls" / day.strftime("%Y-%m/%d.jsonl")))
    # A second claimant on the same comment may have used another trace.
    needles = [(post_id if comment_id is None else comment_id).encode()]
    if tools:
        needles.extend(ref.rpartition("#")[0].encode() for ref in turns)
    calls: list[dict] = []
    claims: dict[str, list[dict]] = {}
    for row in rows(paths, tuple(needles)):
        if row.get("keeper") != keeper or row.get("record_kind", "tool_call") != "tool_call":
            continue
        if row.get("tool") in tools:
            calls.append(row)
        receipt = row.get("board_action_evidence")
        if row.get("disposition") != "completed" or not isinstance(receipt, dict):
            continue
        cid = receipt.get("comment_id")
        if not isinstance(cid, str) or (comment_id is not None and cid != comment_id):
            continue
        if receipt == {"schema": "masc.board-action-evidence/v1", "kind": "comment_added",
                       "post_id": post_id, "comment_id": cid, "parent_id": None, "author": keeper}:
            claims.setdefault(cid, []).append(row)
    return TurnCalls(turns, tuple(calls), tuple(tuple(entries) for entries in claims.values()))


def final_turn(base: Path, comment: dict, run_id: str) -> FinalTurn:
    event_id = "pb-panel-" + run_id.split(":", 1)[1]
    turns = event_turns(base, comment["author"], event_id)
    calls = turn_calls(base, comment["author"], turns, comment["postId"], comment_id=comment["commentId"])
    matches = [turn for turn, _ in calls.comments()]
    require(len(matches) == 1, "No unique comment receipt for this panel event")
    return matches[0]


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


def board_time(value: str | None) -> float | None:
    try:
        stamp = datetime.fromisoformat(value)
        return stamp.timestamp() if stamp.tzinfo is not None else None
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def elapsed(start: float | None, end: float | None) -> float | None:
    # Board timestamps have second precision. Do not invent a duration
    # if either endpoint or their ordering is unconfirmed.
    return end - start if start is not None and end is not None and end >= start else None


def measurement(base: Path, submissions: tuple[Submission, ...], panel_counts: list[dict | None] | None,
                published_iso: str | None, comment: dict, final: FinalTurn) -> dict:
    starts = {r.keeper + ".started_at": r.started_at for r in submissions}
    ends = {r.keeper + ".completed_at": r.completed_at for r in submissions}
    start = min(starts.values()) if None not in starts.values() else None
    received = max(ends.values()) if None not in ends.values() else None
    published = board_time(published_iso)
    end = board_time(comment.get("createdAtIso"))
    turns = tuple((r.keeper, r.turn_ref) for r in submissions) + ((comment["author"], final.ref),)
    issues = {}
    times = {**starts, **ends, "post.createdAtIso": published, "comment.createdAtIso": end}
    missing = [field for field, value in times.items() if value is None]
    if missing:
        issues["unavailable_times"] = missing
    keepers = None
    if start is None or final.closed_at is None or final.closed_at < start:
        issues["keeper_usage_issue"] = "No complete time range for these turns"
    else:
        try:
            keepers = usage_by_turn(base / ".masc", turns, days(start, final.closed_at))
        except (OSError, ValueError, OverflowError, TypeError, KeyError, AttributeError):
            issues["keeper_usage_issue"] = "Could not read Keeper usage for these turns"
    reported = None
    if keepers is not None and panel_counts is not None and not final.shared and final.outcome == "completed":
        # An empty, verified attempt list adds no charge to the Keeper turns.
        reported = totals([entry["usage"] for entry in keepers] + panel_counts)
    return {
        **issues,
        "keepers": keepers, "final_turn": final.ref, "panel_usage": panel_counts,
        "final_closed_at": final.closed_at, "final_outcome": final.outcome, "shared_final_turn": final.shared,
        "reported_tokens": reported,
        "first_round_seconds": elapsed(start, received),
        "handoff_seconds": elapsed(received, published),
        "panel_and_delivery_seconds": elapsed(published, final.opened_at),
        "report_seconds": elapsed(final.opened_at, end),
        "seconds_to_comment": elapsed(start, end), "cost_usd": None,
    }
