"""Read the operator's retained webhook, Patchbay and Keeper records locally."""
from __future__ import annotations

from collections import defaultdict
from contextlib import closing
from dataclasses import dataclass
from hashlib import sha256
import json
import math
from pathlib import Path
import sqlite3
from urllib.parse import quote


class EvidenceError(ValueError):
    """A fixed diagnostic safe to show without disclosing local inputs."""


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def identifier(value):
    require(isinstance(value, str) and value.strip(), "invalid record identifier")
    return value


def timestamp(value):
    require(type(value) in (int, float) and math.isfinite(value), "invalid record time")
    return value


def unique_keys(pairs):
    result = dict(pairs)
    require(len(result) == len(pairs), "duplicate JSON key in local evidence")
    return result


def output_pointer(run, installation, output):
    """Patchbay_addon_chain.make_observation_output_ref on the wire."""
    def tagged(value):
        # Patchbay_first_class.tagged_component escapes even literal dots.
        return "." + quote(value, safe="!'()*").replace(".", "%2E")

    def owner(value):
        return tagged(value) if any(c in value for c in "/:.") else value

    name = tagged(output) if output.startswith("act:") or "." in output else output
    return f"{owner(run)}/{owner(installation)}:{name}"


@dataclass(frozen=True)
class PullIdentity:
    repo: str
    repo_id: int
    number: int
    pull_id: int

    def matches(self, body):
        pr = body["pull_request"]
        repositories = (body["repository"], pr["base"]["repo"])
        return (all(r["full_name"] == self.repo and type(r["id"]) is int
                    and r["id"] == self.repo_id for r in repositories)
                and type(pr["id"]) is int and pr["id"] == self.pull_id
                and type(body["number"]) is int and body["number"] == self.number
                and type(pr["number"]) is int and pr["number"] == self.number)


def payload_digest(body):
    """Compare decoded payloads across different encodings. Never treat this
    digest as proof of the original bytes or as a GitHub signature."""
    normalized = json.dumps(body, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return sha256(normalized.encode()).digest()


def checked_pull(target, body):
    pr = body["pull_request"]
    require(target.matches(body), "webhook and GitHub identities differ")
    require(type(pr["draft"]) is bool and pr["state"] in ("open", "closed"),
            "invalid pull request state")
    return pr


def retained(db, installation, binding, target, delivery, expected_digest=None):
    """Join the header ID to its signed PR body on this binding only."""
    row = db.execute("""
        SELECT event, at, protocol, github_event, test_signal, accepted, body, body_digest,
               revision, run, output
          FROM observations WHERE installation=? AND binding=? AND delivery=?
    """, (installation, binding, delivery)).fetchone()
    if row is None:
        return None
    require(row["protocol"] == "github_v1" and row["github_event"] == "pull_request"
            and row["test_signal"] == 0 and row["accepted"] in (0, 1), "unexpected webhook origin")
    require(sha256(row["body"]).hexdigest() == row["body_digest"], "webhook body changed")
    body = json.loads(row["body"], object_pairs_hook=unique_keys)
    # Headers alone cannot establish the repo, PR or head.
    pr = checked_pull(target, body)
    if expected_digest is not None:
        require(payload_digest(body) == expected_digest, "GitHub attempt and retained payload differ")
    # Webhook_protocol.named_event_id binds the sender's ID to this binding.
    name = ["lane-webhook-named-v1", installation, binding, delivery]
    encoded = json.dumps(name, ensure_ascii=False, separators=(",", ":")).encode()
    event = "webhook:" + sha256(encoded).hexdigest()
    require(event == row["event"], "delivery names a different webhook event")
    repeats, last = db.execute(
        "SELECT count(*), max(attempt) FROM redeliveries WHERE event=?", (event,)
    ).fetchone()
    require(not repeats or last == repeats + 1, "missing webhook retry record")
    grantees = {r[0] for r in db.execute(
        "SELECT keeper FROM keeper_receivers WHERE event=?", (event,)
    )}
    output = identifier(row["output"])
    ref = {"kind": "addon_output", "id": output_pointer(identifier(row["run"]), installation, output),
           "revision_digest": identifier(row["revision"])}
    return ({"event_id": event, "observed_at": timestamp(row["at"]),
             "action": identifier(body["action"]), "head": pr["head"]["sha"],
             "draft": pr["draft"], "state": pr["state"],
             "settled": bool(row["accepted"]), "redeliveries": repeats,
             "passages": []}, ref, output, grantees)


def lines(path):
    """A Closed line points to a byte offset, even across non-ASCII input."""
    with path.open("rb") as stream:
        offset = 0
        for line in stream:
            require(line.endswith(b"\n"), "partial local log record")
            yield offset, json.loads(line, object_pairs_hook=unique_keys)
            offset += len(line)


def passages(folder, by_event):
    # Look across retained days. A queued or retried event can cross midnight.
    for month in sorted(folder.iterdir()):
        if not month.is_dir():
            continue
        for path in sorted(month.iterdir()):
            if path.suffix != ".jsonl":
                continue
            for _, row in lines(path):
                event = row["event"]
                key = event["event_id"]
                if key not in by_event:
                    continue
                receipt, reference, output, grantees = by_event[key]
                require(reference in event["refs"]
                        and event["fact"] == {"kind": "addon_output_committed", "output_id": output},
                        "passage refers to a different webhook version")
                receiver = row["receiver"]
                outcome = row["outcome"]
                kind = outcome["kind"]
                require(kind in ("delivered", "already_held", "refused", "not_delivered"),
                        "unknown passage outcome")
                entry = {"patch": identifier(row["patch_id"]), "cable": identifier(row["cable_id"]),
                         "at": timestamp(row["at"]), "outcome": kind,
                         "receiver_kind": identifier(receiver["kind"])}
                receipt["passages"].append(entry)
                if kind == "not_delivered":
                    entry["reason"] = identifier(outcome["reason"])
                if receiver["kind"] == "keeper":
                    keeper = identifier(receiver["name"])
                    require(receiver["wake"] in ("now", "steer", "carry", "at_tick"),
                            "unknown Keeper wake mode")
                    entry.update(keeper=keeper, wake=receiver["wake"])
                    if kind in ("delivered", "already_held"):
                        require(keeper in grantees and outcome["row_id"] == "patchbay-event:" + key,
                                "Keeper grant or queue row differs from delivery")
                        entry["row_id"] = outcome["row_id"]
                        yield keeper, key


def turn_history(path, keeper, requests):
    """Preserve retries. Several distinct stimuli can share one attempt."""
    attempts = {}
    seen = set()
    log = lines(path)
    first = next(log, None)
    require(first is not None and first[1]["line"] == "log_started", "missing Keeper log header")
    log_id = identifier(first[1]["id"])
    for offset, row in log:
        if row["line"] == "opened":
            stimuli = row["stimuli"]
            require(isinstance(stimuli, list), "missing turn stimuli")
            events = {identifier(s["event"]) for s in stimuli if s["kind"] == "patchbay_event"}
            matched = events.intersection(requests)
            if matched:
                ref = identifier(row["turn_ref"])
                require(ref not in seen, "ambiguous receiving turn")
                seen.add(ref)
                attempts[offset] = {
                    "keeper": keeper, "log_id": log_id, "turn_ref": ref,
                    "opened_at": timestamp(row["at"]),
                    "delivery_ids": sorted(requests[key] for key in matched),
                    "stimulus_count": len(stimuli), "closed_at": None, "outcome": None,
                }
        elif row["line"] == "closed":
            require(type(row["turn"]) is int and 0 <= row["turn"] < offset, "invalid turn offset")
            attempt = attempts.get(row["turn"])
            if attempt is not None:
                require(attempt["closed_at"] is None, "ambiguous turn closure")
                require(row["outcome"] in ("completed", "errored", "cancelled", "save_failed",
                                           "stale_save", "close_missing", "process_exited", "rolled_over"),
                        "unknown Keeper outcome")
                attempt.update(closed_at=timestamp(row["at"]), outcome=row["outcome"])
        elif row["line"] != "reset":
            raise EvidenceError("unknown Keeper log record")
    return list(attempts.values())


def read_local(root: Path, installation: str, binding: str, target: PullIdentity,
               requests: list[dict], *, expected_payloads=None):
    """Only operator-supplied scope and public GitHub identities enter SQLite."""
    by_event = {}
    path = root / "lane-webhook-inbound.sqlite3"
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        for request in requests:
            delivery = request["delivery_id"]
            expected = None if expected_payloads is None else expected_payloads[delivery]
            record = retained(db, installation, binding, target, delivery, expected)
            request["receipt"] = None
            if record is not None:
                receipt = record[0]
                key = receipt["event_id"]
                require(key not in by_event, "duplicate webhook identity")
                by_event[key] = record
                request["receipt"] = receipt
    if not by_event:
        return []
    delivery_ids = {r["receipt"]["event_id"]: r["delivery_id"] for r in requests if r["receipt"]}
    recipients = defaultdict(dict)
    for keeper, event in passages(root / "patchbay-passages", by_event):
        recipients[keeper][event] = delivery_ids[event]
    turns = []
    for keeper, events in sorted(recipients.items()):
        # A name read from a passage must not select another Keeper's log.
        directory = root / "keepers" / keeper
        path = directory / "turns.jsonl"
        require(keeper not in (".", "..") and Path(keeper).name == keeper
                and not directory.is_symlink() and not path.is_symlink(), "unsafe Keeper path")
        turns.extend(turn_history(path, keeper, events))
    return turns
