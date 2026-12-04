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


if __name__ == "__main__":
    executable = str(Path(sys.argv[1]).resolve())
    with tempfile.TemporaryDirectory() as directory:
        check_dated_evidence(executable, Path(directory))
