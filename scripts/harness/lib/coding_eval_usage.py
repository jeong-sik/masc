"""Keep a subtotal of operation-owned provider responses when an episode has no settled total."""

import argparse
import json
import os
from pathlib import Path
import stat
import sys

import coding_eval_inputs as inputs


def count(value):
    # These counters pass through jq when the shell writes the receipt.
    return type(value) is int and 0 <= value <= 2**53 - 1


def checked_partial(value, operation_id):
    if value is None:
        return None
    if (not isinstance(operation_id, str) or not operation_id or not isinstance(value, dict)
            or value.keys() != {"operation_id", "responses", "input_tokens", "output_tokens"}
            or value["operation_id"] != operation_id or not count(value["responses"])
            or value["responses"] == 0 or not count(value["input_tokens"])
            or not count(value["output_tokens"])):
        raise ValueError("invalid response subtotal or operation identity")
    return value


def day_files(ledger):
    if ledger.is_symlink():
        raise ValueError("cost directory is a symlink")
    try:
        months = sorted(ledger.iterdir())
    except FileNotFoundError:
        return
    for month in months:
        if month.is_symlink():
            raise ValueError("cost month is a symlink")
        if month.is_dir():
            yield from sorted(month.glob("*.jsonl"))


def file_key(info):
    return f"{info.st_dev}/{info.st_ino}"


def cursor(ledger):
    offsets = {}
    for path in day_files(ledger):
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("cost segment is not a regular file")
        offsets[file_key(info)] = info.st_size
    return offsets


def appended_rows(ledger, offsets):
    for path in day_files(ledger):
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                raise ValueError("cost segment is not a regular file")
            end = info.st_size
            start = offsets.get(file_key(info), 0)
            if 0 < start <= end:
                stream.seek(start - 1)
                if stream.read(1) != b"\n":
                    # This row started before this operation was submitted.
                    stream.readline(end - start)
            while stream.tell() < end:
                line = stream.readline(end - stream.tell())
                if not line.endswith(b"\n"):
                    break
                if line.strip():
                    yield inputs.decode_json(line, path)


def response_subtotal(rows, keeper, operation_id):
    seen = {}
    for row in rows:
        if not isinstance(row, dict):
            raise ValueError("cost row is not an object")
        if (row.get("agent") != keeper or row.get("operation_id") != operation_id
                or row.get("source") != "auto_trajectory" or row.get("usage_projection") != "raw_observation"
                or row.get("usage_scope") != "per_request" or row.get("usage_missing") is not False):
            continue
        reading = row.get("spend_observation")
        if not isinstance(reading, dict) or reading.get("kind") != "agent_core_response":
            continue
        trace, routing_run, runtime = row["trace_id"], row["routing_run_id"], row["runtime_id"]
        turn, lane, ordinal = row["keeper_turn_id"], row["lane_attempt_index"], row["agent_core_turn_ordinal"]
        if (not all(isinstance(s, str) and s for s in (trace, routing_run, runtime))
                or not all(count(n) for n in (turn, lane, ordinal, reading["ordinal"]))
                or reading["ordinal"] != ordinal or not isinstance(reading["response_id"], str)):
            raise ValueError("provider response has no stable attempt and ordinal")
        usage = reading["usage"]
        incoming, outgoing = row["input_tokens"], row["output_tokens"]
        if (not isinstance(usage, dict)
                or not all(count(n) for n in (incoming, outgoing, usage["input_tokens"], usage["output_tokens"]))
                or (incoming, outgoing) != (usage["input_tokens"], usage["output_tokens"])):
            raise ValueError("provider response disagrees with its ledger row")
        identity = (trace, turn, routing_run, lane, ordinal)
        observation = (runtime, reading["response_id"], incoming, outgoing)
        if identity in seen and seen[identity] != observation:
            raise ValueError("provider response identity has conflicting usage")
        seen[identity] = observation
    if not seen:
        return None
    return checked_partial(dict(operation_id=operation_id, responses=len(seen),
                                input_tokens=sum(i for _, _, i, _ in seen.values()),
                                output_tokens=sum(o for _, _, _, o in seen.values())), operation_id)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest="action", required=True)
    mark = subs.add_parser("cursor")
    mark.add_argument("ledger", type=Path)
    read = subs.add_parser("read")
    read.add_argument("ledger", type=Path)
    read.add_argument("run", type=Path)
    args = parser.parse_args()
    if args.action == "cursor":
        result = cursor(args.ledger)
    else:
        admission = inputs.read_json(args.run / "msg-submit.json")
        operation = admission["operation_id"]
        if not isinstance(operation, str) or not operation:
            raise ValueError("missing admitted operation")
        offsets = json.load(sys.stdin)
        result = response_subtotal(appended_rows(args.ledger, offsets), "coding-eval-" + args.run.name, operation)
    print(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, KeyError) as error:
        sys.exit(f"coding eval response usage: {error}")
