"""Report independent reviews in one authoritative export. Never grant or act."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from dataclasses import dataclass
from enum import Enum
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from protocol import InvalidInput, Source, evidence, object_value, serve, stable_id, string


class Decision(Enum):
    AGREE = "agree"
    REJECT = "reject"
    WITHDRAW = "withdraw"


class State(Enum):
    WAITING = "waiting"
    READY = "ready"
    REJECTED = "rejected"
    INVALID = "invalid"
    UNAVAILABLE = "unavailable"


def identifier(value: object, key: str) -> str:
    text = string(value, key)
    if text.strip() != text:
        raise InvalidInput(f"invalid {key}")
    return text


@dataclass(frozen=True, order=True)
class Scope:
    tenant: str
    case_id: str
    action: str
    revision: str
    policy: str
    request_id: str

    @classmethod
    def read(cls, record: dict) -> Scope:
        return cls(**{key: identifier(record.get(key), key) for key in cls.__annotations__})


@dataclass(frozen=True)
class Request:
    scope: Scope
    requester: str
    roles: tuple[str, ...]


@dataclass(frozen=True)
class Review:
    scope: Scope
    role: str
    actor: str
    decision: Decision
    receipt: str


def parse(record: dict) -> Request | Review:
    scope = Scope.read(record)
    keys = set(record) - set(vars(scope)) - {"type"}
    if record.get("type") == "request" and keys == {"requester", "roles"}:
        values = record["roles"]
        if not isinstance(values, list) or not values:
            raise InvalidInput("missing required roles")
        roles = tuple(sorted(identifier(item, "role") for item in values))
        if len(set(roles)) != len(roles):
            raise InvalidInput("duplicate role")
        return Request(scope, identifier(record["requester"], "requester"), roles)
    if record.get("type") == "review" and keys == {"role", "actor", "decision", "receipt"}:
        try:
            decision = Decision(record["decision"])
        except ValueError as error:
            raise InvalidInput("unknown decision") from error
        return Review(scope, identifier(record["role"], "role"), identifier(record["actor"], "actor"),
                      decision, identifier(record["receipt"], "receipt"))
    raise InvalidInput("invalid review register row")


def records(binding: dict, source: Source) -> list[dict]:
    configured = binding.get("sources")
    if not isinstance(configured, list) or len(configured) != 1:
        raise InvalidInput("one review register is required")
    spec = object_value(configured[0], "source binding")
    if source.source_id != spec.get("source_id") or not source.complete:
        raise InvalidInput("incomplete review register")
    if spec.get("kind") == "snapshot_file":
        # The host attaches evidence to each observation. Business fields live in record.
        return [object_value(item.get("record"), "record") for item in source.observations]
    if spec.get("kind") != "lane_output" or len(source.observations) != 1:
        raise InvalidInput("expected one completed Lane output")
    observation = source.observations[0]
    producer = object_value(observation.get("producer"), "producer")
    if (observation.get("kind") != "lane_output" or spec.get("selection") != "latest_completed"
            or producer.get("instance_id") != source.incarnation
            or producer.get("installation_id") != identifier(spec.get("installation_id"), "installation_id")
            or producer.get("output_id") != identifier(spec.get("output_id"), "output_id")):
        raise InvalidInput("unmatched Lane output")
    output = object_value(observation.get("output"), "output")
    rows = output.get("rows")
    if not isinstance(rows, list):
        raise InvalidInput("missing register rows")
    return [object_value(object_value(item, "row").get("fields"), "fields") for item in rows]


def compare(request: Request, reviews: list[Review]) -> dict:
    # An export has no decision order. Even an invalid role must report
    # the same missing and rejected roles when the rows are rearranged.
    roles = {review.role for review in reviews}
    active = {review.role for review in reviews if review.decision != Decision.WITHDRAW}
    actors = {review.actor for review in reviews}
    missing = [role for role in request.roles if role not in active]
    rejected = sorted({r.role for r in reviews if r.decision == Decision.REJECT})
    if roles.difference(request.roles) or len(roles) != len(reviews):
        state, reason = State.INVALID, "필수 역할과 검토 내역이 맞지 않거나 한 역할의 결정이 여럿입니다."
    elif request.requester in actors or len(actors) != len(reviews):
        state, reason = State.INVALID, "신청자와 검토자 또는 검토자끼리 겹칩니다."
    elif rejected:
        state, reason = State.REJECTED, "반려한 역할 · " + ", ".join(rejected)
    elif missing:
        state, reason = State.WAITING, "필요한 검토 · " + ", ".join(missing)
    else:
        state, reason = State.READY, "필수 검토가 일치합니다. 집행 전 원장과 권한을 다시 확인하세요."
    return {**vars(request.scope), "state": state.value, "reason": reason,
            "required": list(request.roles), "missing": missing, "rejected": rejected,
            "receipts": sorted(r.receipt for r in reviews)}


def join(register: list[dict]) -> list[dict]:
    # Only current requests drive output. An old review can neither count
    # towards a new round nor create a case on its own.
    requests: dict[tuple[str, str, str], Request] = {}
    receipts: dict[tuple[str, str], Review] = {}
    by_scope: dict[Scope, list[Review]] = defaultdict(list)
    for raw in register:
        record = parse(raw)
        scope = record.scope
        if isinstance(record, Request):
            case = (scope.tenant, scope.case_id, scope.action)
            if requests.setdefault(case, record) != record:
                raise InvalidInput("conflicting active requests")
        else:
            key = (scope.tenant, record.receipt)
            if key in receipts:
                if receipts[key] != record:
                    raise InvalidInput("conflicting receipt")
                continue
            receipts[key] = record
            by_scope[scope].append(record)
    return [compare(req, by_scope[req.scope]) for _, req in sorted(requests.items())]


def overview(results: list[dict], complete: bool) -> dict:
    # Unknown coverage can never mean an empty backlog.
    if not complete:
        return {"counts": None, "total": "확인 불가", "agreed": "집계 보류",
                "attention": "원장 연결과 내보내기 범위를 확인하세요."}
    counts = Counter(result["state"] for result in results)
    return {
        "counts": {state.value: counts[state.value] for state in State if state != State.UNAVAILABLE},
        "total": f"{len(results)}건",
        "agreed": f"{counts[State.READY.value]}건",
        "attention": (f"대기 {counts[State.WAITING.value]}건 · 반려 {counts[State.REJECTED.value]}건"
                      f" · 충돌 {counts[State.INVALID.value]}건"),
    }


def observe(binding: dict, sources: tuple[Source, ...]) -> dict:
    if len(sources) != 1:
        raise InvalidInput("bind one complete review register")
    source, = sources
    coverage = source.coverage(set())
    captured = []
    try:
        results = join(records(binding, source))
        # The host replaces snapshot_evidence on file input and constructs
        # the Lane envelope. Never take a reference from an exported record.
        if binding["sources"][0]["kind"] == "snapshot_file":
            if source.snapshot_evidence is not None:
                captured = evidence([source.snapshot_evidence])
        else:
            captured = evidence(source.observations[0].get("evidence", []))
    except InvalidInput as error:
        # Replace any earlier 'ready' view when this export is unreadable.
        coverage.update(complete=False, detail=source.detail or str(error))
        results = [{"state": State.UNAVAILABLE.value, "reason": "검토 원장을 확인할 수 없습니다."}]
    now = time.time()

    def row(lane: str, subject: str, title: str, fields: dict) -> dict:
        return {
            "id": stable_id(source.source_id, lane, fields),
            "lane_id": lane, "kind": "value", "title": title,
            "observed_at": now, "subject_id": subject,
            "clock": None, "actor": None, "fields": fields,
            "evidence": [], "related_ids": [],
        }

    # The overview reads one row per metric. Keep the totals separate from
    # the review_state port, which reports changes to individual requests.
    summary = overview(results, coverage["complete"])
    summary["reference"] = " · ".join(ref["uri"] for ref in captured) or "보관 참조 없음"
    register = row("register", source.source_id, "마지막 관측의 전체 검토 현황", summary)
    # A snapshot can include more than one tenant. Its evidence belongs
    # to the register, outside the per-request notification output.
    register["evidence"] = captured
    rows = [register]
    for fields in results:
        if fields["state"] == State.UNAVAILABLE.value:
            rows.append(row("reviews", source.source_id, "원장 확인 불가", fields))
            continue
        scope = Scope.read(fields)
        title = (f"{scope.tenant} · {scope.case_id} · {scope.action} · 판본 {scope.revision}"
                 f" · 정책 {scope.policy} · 요청 {scope.request_id}")
        rows.append(row("reviews", stable_id(source.source_id, vars(scope)), title, fields))
    return {"rows": rows, "coverage": [coverage]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--max-reply-bytes", type=int, required=True)
    args = parser.parse_args()
    serve("review-join", observe, version="0.1.1", max_reply_bytes=args.max_reply_bytes)
