"""Exercise the public masc-trace command against the layouts written by MASC."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile


def write_rows(path, *rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row) + "\n" for row in rows))


def trace(binary, base):
    return subprocess.run([binary, str(base), "sample", "17"],
                          capture_output=True, text=True, check=False)


def check_dated_evidence(binary, base):
    root = base / ".masc"
    receipts = root / "keepers/sample/execution-receipts/2026-12"
    tools = root / "tool_calls/2026-12"
    receipt = {"keeper_name": "sample", "turn_count": 17, "outcome": "ok",
               "terminal_reason_code": "completed", "ended_at": "end",
               "runtime": {"name": "lane-a"}}
    tool = {"keeper": "sample", "runtime_contract": {"keeper_turn_id": 17},
            "disposition": "completed", "duration_ms": 1, "ts": 1}

    for segment in ("03.jsonl", "03.1000.jsonl", "03.999.jsonl"):
        write_rows(receipts / segment, {**receipt, "keeper_name": "other"},
                   {**receipt, "turn_count": 18}, receipt)
        write_rows(tools / segment, {**tool, "keeper": "other", "tool": "wrong"},
                   {**tool, "runtime_contract": {"keeper_turn_id": 18}, "tool": "wrong"},
                   {**tool, "tool": segment})

    result = trace(binary, base)
    assert result.returncode == 0, result.stderr
    ordered = ("03.999.jsonl", "03.1000.jsonl", "03.jsonl")
    assert result.stdout.splitlines() == [
        *(f"end [receipt 2026-12/{segment}] runtime=lane-a outcome=ok reason=completed"
          for segment in ordered),
        *(f"1 [tool {segment}] ok duration_ms=1" for segment in ordered),
    ], result.stdout
    assert trace(binary, root).stdout == result.stdout, "W/.masc names the workspace W"

    # Two regular names can point at one physical receipt or tool-call file.
    for store, hidden, visible in ((receipts, "[receipt ", "[tool "),
                                   (tools, "[tool ", "[receipt ")):
        alias = store / "03.998.jsonl"
        alias.hardlink_to(store / "03.jsonl")
        duplicate = trace(binary, base)
        assert duplicate.returncode == 1 and hidden not in duplicate.stdout, duplicate.stdout
        assert visible in duplicate.stdout and "03.998.jsonl" in duplicate.stderr
        assert "03.jsonl" in duplicate.stderr and "same dated JSONL file" in duplicate.stderr
        alias.unlink()

    (receipts / "03.jsonl").write_text("broken json\n")
    result = trace(binary, base)
    assert result.returncode == 1 and "03.jsonl" in result.stderr, result.stderr
    assert "[receipt 2026-12/03.999.jsonl]" in result.stdout
    assert "[tool 03.jsonl]" in result.stdout
    # A failed inventory cannot prove the turn has no matching receipt.
    (receipts / "04.jsonl").symlink_to(receipts / "03.999.jsonl")
    result = trace(binary, base)
    assert result.returncode == 1 and "04.jsonl" in result.stderr, result.stderr
    assert "no receipt found" not in result.stderr and "[receipt " not in result.stdout
    assert "[tool 03.jsonl]" in result.stdout


def check_retained_manifests(binary, base):
    directory = base / ".masc/keepers/sample/runtime-manifests"

    def row(event, turn=17, keeper="sample"):
        return {"keeper_name": keeper, "keeper_turn_id": turn, "event": event,
                "status": "ok", "decision": {}}

    expected = [("first.jsonl.2", "runtime_completed"), ("trace.jsonl.10", "turn_started"),
                ("trace.jsonl.2", "runtime_failed"), ("trace.jsonl.1", "runtime_completed"),
                ("trace.jsonl", "turn_finished")]
    for name, event in reversed(expected):
        write_rows(directory / name, row(event, turn=18), row(event, keeper="other"), row(event))
    for name in ("trace.jsonl.01", "trace.jsonl.1.tmp", "trace.jsonl.0",
                 "trace.jsonl.+1", ".jsonl", ".jsonl.1"):
        write_rows(directory / name, row("decoy"))

    result = trace(binary, base)
    assert result.returncode == 0, result.stderr
    header, *events = result.stdout.splitlines()
    assert "manifest_rows=5" in header and "runtime_completed=2 runtime_failed=1" in header
    assert len(events) == len(expected), result.stdout
    for line, (name, event) in zip(events, expected):
        assert f"[manifest {name}] event={event} " in line, line

    incomplete = directory / "another.jsonl"
    incomplete.write_text("null\n")
    result = trace(binary, base)
    assert result.returncode == 1 and "scan_complete=false" in result.stdout
    assert "another.jsonl" in result.stderr and len(result.stdout.splitlines()) == 6
    incomplete.write_text('{"event":')
    result = trace(binary, base)
    assert result.returncode == 1 and "incomplete trailing" in result.stderr
    assert "manifest_rows=" not in result.stdout
    assert "no runtime manifest found" not in result.stderr

    incomplete.unlink()
    (directory / "other.jsonl.4").symlink_to(directory / "first.jsonl.2")
    result = trace(binary, base)
    assert result.returncode == 1 and "other.jsonl.4" in result.stderr, result.stderr
    assert "manifest_rows=" not in result.stdout and "no runtime manifest found" not in result.stderr


if __name__ == "__main__":
    executable = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as directory:
        check_dated_evidence(executable, Path(directory))
    with tempfile.TemporaryDirectory() as directory:
        check_retained_manifests(executable, Path(directory))
