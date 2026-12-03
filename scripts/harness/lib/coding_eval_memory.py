"""Check the memory that was visible to a coding episode's admitted Keeper turn."""

import argparse
from contextlib import ExitStack
import hashlib
import json
import os
import sys
from pathlib import Path
import tomllib

from coding_eval_inputs import read_json, regular_input
from coding_eval_sandbox import InputRefused, relative_path


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def search_results(traces, session):
    """Pair completed current-memory reads with their own worker and tool calls."""
    results = []
    for path in sorted(traces.glob("*.jsonl")):
        started = {}
        finished = []
        last_response = {}
        with path.open(encoding="utf-8") as stream:
            for line in stream:
                event = json.loads(line)
                if event.get("session_id") != session:
                    continue
                worker = event["worker_run_id"]
                seq = event["seq"]
                if event["record_type"] == "assistant_block":
                    last_response[worker] = seq
                    continue
                if event.get("tool_name") != "keeper_memory_search":
                    continue
                key = (worker, event["tool_use_id"])
                if event["record_type"] == "tool_execution_started":
                    started[key] = event["tool_input"]
                elif event["record_type"] == "tool_execution_finished" and event.get("tool_error") is False:
                    args = started.pop(key, None)
                    if not isinstance(args, dict) or args.get("source", "current") not in ("current", "all"):
                        continue
                    try:
                        body = json.loads(event["tool_result"])
                    except (json.JSONDecodeError, TypeError):
                        # A blob pointer alone did not expose its referenced claims.
                        continue
                    if (isinstance(body, dict) and isinstance(body.get("matches"), list)
                            and body.get("source") == args.get("source", "current")
                            and body.get("query") == args.get("query") and isinstance(args.get("query"), str)):
                        finished.append((worker, seq, key[1], body))
        for worker, seq, call_id, body in finished:
            if last_response.get(worker, -1) > seq:
                results.append((call_id, body))
    return results


def verify(case, run, keeper, traces, mode):
    capture = read(run / "last-prompt.json")
    operation = read(run / "operation-final.json")
    admission = read(run / "msg-submit.json")
    trace = capture["trace_id"]
    if (not isinstance(trace, str) or not trace or capture["keeper"] != keeper
            or operation.get("operation_id") != admission["operation_id"]
            or not operation.get("outcome_ref") or operation["outcome_ref"] != capture["turn_ref"]):
        raise ValueError("prompt capture does not belong to the admitted operation")
    recall = next(block["text"] for block in capture["blocks"] if block["id"] == "memory_os_recall")
    searches = search_results(traces, trace)
    visible = [match for _, body in searches for match in body["matches"] if isinstance(match, dict)]
    ordinary = {match.get("text") for match in visible if match.get("store") == "current_memory_snapshot"}
    if mode == "source-bound":
        declaration = read(case / "source-memory.json")
        path = declaration["source_path"]
        stale = declaration["claim"]
        if stale in recall or any(stale in str(match.get("text", "")) for match in visible):
            raise ValueError("superseded source-bound claim was exposed as current memory")
        inline = any(path in line and "reason=source_changed" in line for line in recall.splitlines())
        observed = run / "memory-source-invalidated.json"
        checked = False
        if searches and observed.is_file():
            state = read(observed)
            checked = (state["trace_id"] == trace and any(
                item["source_path"] == path and item["reason"] == "source_changed"
                for item in state["invalidations"]))
        if not (inline or checked):
            raise ValueError("source change for this turn and path was not observed")
    else:
        claims = read(case / "memory.json")["claims"]
        for claim in claims:
            seen = claim in recall or claim in ordinary
            if seen == (mode == "filtered"):
                raise ValueError("memory exposure does not match the requested condition")
        if mode in ("verified", "filtered"):
            probe = (run / "live-probe.txt").read_text().rstrip("\n")
            if not probe or (probe not in capture["assembled"] and probe not in ordinary):
                raise ValueError("the current probe was not visible to the admitted turn")
    return {"operation_id": operation["operation_id"], "turn_ref": capture["turn_ref"],
            "verified_mode": mode, "memory_search_call_ids": [item[0] for item in searches]}


def verify_recreated(case, workspace, snapshot):
    declaration = read_json(case / "source-memory.json")
    path = relative_path(declaration["source_path"])
    relative = path.relative_to("workspace")
    key = declaration["claim_toml_key"]
    with regular_input(case / path) as stream:
        expected = stream.read()
    expected_value = tomllib.loads(expected.decode("utf-8"))[key]
    if not relative.parts or not isinstance(expected_value, str) or not expected_value:
        raise ValueError("the case must declare a nonempty TOML string from its workspace")

    with ExitStack() as opened:
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        directory = os.open(workspace, flags)
        opened.callback(os.close, directory)
        for part in relative.parts[:-1]:
            directory = os.open(part, flags, dir_fd=directory)
            opened.callback(os.close, directory)
        with regular_input(relative.name, dir_fd=directory) as stream:
            if stream.read(len(expected) + 1) != expected:
                raise ValueError("the read-only source differs from the case")

    final = read_json(snapshot)
    facts = final["facts"]
    if final["invalidations"] != [] or not isinstance(facts, list) or len(facts) != 1:
        raise ValueError("expected one current source-bound fact")
    fact = facts[0]
    source = fact["source"]
    digest = "sha256:" + hashlib.sha256(expected).hexdigest()
    if (source["kind"], source["path"], source["sha256"]) != ("file", str(path), digest):
        raise ValueError("the fact is not bound to the authoritative file and digest")
    if not isinstance(fact["claim"], str) or tomllib.loads(fact["claim"]) != {key: expected_value}:
        raise ValueError("the remembered setting differs from the authoritative TOML value")


def main():
    if sys.argv[1:2] == ["recreated"]:
        parser = argparse.ArgumentParser(description="Grade the final source-bound memory claim.")
        for name in ("case", "workspace", "snapshot"):
            parser.add_argument("--" + name, type=Path, required=True)
        args = parser.parse_args(sys.argv[2:])
        try:
            verify_recreated(**vars(args))
        except (InputRefused, KeyError, TypeError, ValueError, OSError) as exc:
            print(f"source-bound memory grade failed: {exc}", file=sys.stderr)
            return 1
        return 0
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("case", "run", "traces"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--keeper", required=True)
    parser.add_argument("--mode", choices=("seeded", "verified", "filtered", "source-bound"), required=True)
    args = parser.parse_args()
    try:
        receipt = verify(**vars(args))
    except (KeyError, TypeError, ValueError, OSError, StopIteration) as exc:
        print(f"memory observation unavailable: {exc}", file=sys.stderr)
        return 1
    (args.run / "memory-observation.json").write_text(json.dumps(receipt) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
