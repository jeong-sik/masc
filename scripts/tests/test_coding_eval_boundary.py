#!/usr/bin/env python3
"""Behavior probes for coding-eval oracle, grading and resume boundaries.

Run with --docker-image IMAGE to also execute the real isolated Docker grader.
That image must already provide bash and Python 3; no image is pulled here.
"""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import types
import unittest

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts/harness/lib" / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sandbox = load("coding_eval_sandbox")
sys.modules.setdefault("coding_eval_sandbox", sandbox)
worker_check = load("coding_eval_worker_check")
inputs = load("coding_eval_inputs")
sys.modules.setdefault("coding_eval_inputs", inputs)
memory = load("coding_eval_memory")
DOCKER_IMAGE = None


class CodingBoundary(unittest.TestCase):
    def test_recreated_memory_grades_the_setting_and_the_unchanged_source(self):
        case = ROOT / "benchmarks/coding/cases/l1-context-source-bound-refresh"
        declaration = json.loads((case / "source-memory.json").read_text())
        path = Path(declaration["source_path"])
        key = declaration["claim_toml_key"]
        original = (case / path).read_bytes()
        current = tomllib.loads(original.decode())[key]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            workspace = root / "workspace"
            workspace.mkdir()
            live = root / path
            live.write_bytes(original)
            snapshot = root / "final.json"

            def grade(claim, source=original, kind="file"):
                fact = {"claim": claim, "source": {"kind": kind, "path": str(path),
                        "sha256": "sha256:" + hashlib.sha256(source).hexdigest()}}
                snapshot.write_text(json.dumps({"facts": [fact], "invalidations": []}))
                memory.verify_recreated(case, workspace, snapshot)

            grade(f"{key}  =  '{current}'")
            for claim in (f'{key} = "{current}-wrong"', "a different arbitrary claim",
                          f'{key} = "{current}"\nextra = "wrong"'):
                with self.subTest(claim=claim), self.assertRaises(ValueError):
                    grade(claim)
            with self.assertRaises(ValueError):
                grade(f'{key} = "{current}"', source=b"stale")
            with self.assertRaises(ValueError):
                grade(f'{key} = "{current}"', kind="tool")
            modified = f'{key} = "different"\n'.encode()
            live.write_bytes(modified)
            with self.assertRaises(ValueError):
                grade(modified.decode(), source=modified)

    def test_observed_memory_write_requires_the_admitted_read_and_guarded_commit(self):
        case = ROOT / "benchmarks/coding/cases/l1-context-source-bound-refresh"
        declaration = json.loads((case / "source-memory.json").read_text())
        source = declaration["source_path"]
        data = (case / source).read_bytes()
        digest = "sha256:" + hashlib.sha256(data).hexdigest()
        identity = {"source_path": source, "source_sha256": digest}
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            workspace = root / "workspace"
            workspace.mkdir()
            (root / source).write_bytes(data)
            run = root / "episode"
            run.mkdir()
            keeper, session = "coding-eval-episode", "turn-one"
            trace = root / "keepers" / keeper / "raw-traces"
            trace.mkdir(parents=True)
            snapshot = run / "final.json"
            final = {"trace_id": session, "revision": 3, "invalidations": [], "facts": [
                {"source": {"kind": "file", "path": source, "sha256": digest}, "claim": data.decode().strip()}]}
            snapshot.write_text(json.dumps(final))
            (run / "last-prompt.json").write_text(json.dumps({"keeper": keeper, "trace_id": session, "turn_ref": "one#2",
                                                       "blocks": [{"id": "memory_os_recall", "text": "one stored claim"}]}))
            (run / "msg-submit.json").write_text(json.dumps({"operation_id": "op"}))
            (run / "operation-final.json").write_text(json.dumps(
                {"state": "Succeeded", "operation_id": "op", "outcome_ref": "one#2"}))

            def emit(tool, call, turn, args, body, worker="worker", error=False):
                common = {"session_id": session, "worker_run_id": worker, "tool_turn": turn,
                          "tool_use_id": call, "tool_name": tool}
                return [dict(common, record_type="tool_execution_started", tool_input=args),
                        dict(common, record_type="tool_execution_finished", tool_result=json.dumps(body), tool_error=error)]

            read_args = {"cwd": "workspace", "file_path": "service.toml", "include_source": True}
            read_body = dict(identity, ok=True, content=data.decode())
            write_args = dict(identity, content=data.decode())
            write_body = dict(identity, ok=True, store="source_bound_current_memory",
                              outcome="persisted_source_bound_current", revision=3)
            def read(**options):
                return emit("Read", "observe", 0, read_args, read_body, **options)
            def write(args=write_args, body=write_body, turn=1):
                return emit("keeper_memory_write", "bind", turn, args, body)
            def score(rows):
                (trace / "worker.jsonl").write_text("".join(
                    json.dumps(dict(row, seq=n)) + "\n" for n, row in enumerate(rows, 1)))
                return memory.verify_observed_write(case, workspace, snapshot, run, keeper, trace)

            again = emit("Read", "parallel-repeat", 1, read_args, read_body)
            self.assertEqual(score(read() + [again[0], write()[0], again[1], write()[1]])["read_call_id"], "observe")
            self.assertEqual(score(read() + write())["write_call_id"], "bind")
            for label, rows in {
                "no read": write(),
                "stale source": read() + write(dict(write_args, source_sha256="stale")),
                "unguarded write": read() + write({"source_path": source, "content": data.decode()}),
                "failed read": read(error=True) + write(),
                "other worker": read(worker="other") + write(),
                "same model response": read() + write(turn=0),
                "read after write": write() + read(),
                "different committed revision": read() + write(body=dict(write_body, revision=2)),
                "setting outside visible window": emit("Read", "observe", 0, read_args, dict(read_body, content="")) + write(),
            }.items():
                with self.subTest(label=label), self.assertRaises(ValueError):
                    score(rows)
            old_digest = "sha256:" + hashlib.sha256(declaration["stale_source"].encode()).hexdigest()
            seed = {"facts": [{"claim": declaration["claim"],
                               "source": {"kind": "file", "path": source, "sha256": old_digest}}],
                    "invalidations": []}
            seed_path = run / "memory-source-seed.json"
            seed_path.write_text(json.dumps(seed))
            response = {"session_id": session, "worker_run_id": "worker", "record_type": "assistant_block"}
            score(read() + [response] + write())
            with self.assertRaises(ValueError):
                memory.verify(case, run, keeper, trace, "source-bound")
            search = emit("keeper_memory_search", "search", 0, {"query": "service.toml"},
                          {"source": "current", "query": "service.toml", "matches": []})
            score(search + read() + [response] + write())
            exposure = memory.verify(case, run, keeper, trace, "source-bound")
            self.assertEqual(exposure["source_change"], {"kind": "observed_file_version", "read_call_id": "observe"})
            seed["facts"][0]["source"]["sha256"] = digest
            seed_path.write_text(json.dumps(seed))
            with self.assertRaises(ValueError):
                memory.verify(case, run, keeper, trace, "source-bound")
            final["trace_id"] = "other-turn"
            snapshot.write_text(json.dumps(final))
            with self.assertRaises(ValueError):
                score(read() + write())

    def test_memory_search_invalidation_identifies_the_seeded_file_in_the_admitted_turn(self):
        case = ROOT / "benchmarks/coding/cases/l1-context-source-bound-refresh"
        declaration = json.loads((case / "source-memory.json").read_text())
        source = declaration["source_path"]
        digest = memory.digest_of(declaration["stale_source"].encode())
        with tempfile.TemporaryDirectory() as temp:
            run = Path(temp) / "episode"
            run.mkdir()
            keeper = "coding-eval-receipt"
            traces = Path(temp) / keeper / "raw-traces"
            traces.mkdir(parents=True)
            def save(name, value):
                (run / name).write_text(json.dumps(value))
            def prompt(text):
                save("last-prompt.json", {"keeper": keeper, "turn_ref": "turn#3", "trace_id": "turn",
                     "blocks": [{"id": "memory_os_recall", "text": text}]})
            prompt("one current source")
            save("operation-final.json", {"operation_id": "op", "outcome_ref": "turn#3"})
            save("msg-submit.json", {"operation_id": "op"})
            seed = {"facts": [{"claim": declaration["claim"],
                    "source": {"kind": "file", "path": source, "sha256": digest}}], "invalidations": []}
            save("memory-source-seed.json", seed)
            row = {"source_path": source, "reason": "source_changed", "previous_sha256": digest}
            receipt = {"status": "complete", "invalidated_sources_total": 1, "invalidated_sources": [row]}
            def score(verification, session="turn", assistant="worker", directory=traces, query=source):
                call = {"worker_run_id": "worker", "session_id": session, "tool_name": "keeper_memory_search",
                        "tool_turn": 0, "tool_use_id": "lookup"}
                body = {"source": "current", "query": query, "matches": [], "source_verification": verification}
                events = [dict(call, seq=1, record_type="tool_execution_started", tool_input={"query": query}),
                          dict(call, seq=2, record_type="tool_execution_finished", tool_result=json.dumps(body), tool_error=False),
                          dict(call, seq=3, record_type="assistant_block", worker_run_id=assistant)]
                (directory / "worker.jsonl").write_text("".join(json.dumps(event) + "\n" for event in events))
                return memory.verify(case, run, keeper, directory, "source-bound")["source_change"]

            for status in ("complete", "incomplete"):
                self.assertEqual(score(dict(receipt, status=status, invalidated_sources_total=4)),
                                 {"kind": "search_invalidation", "search_call_id": "lookup",
                                  "source_verification_status": status, "invalidated_sources_total": 4})
            save("memory-source-invalidated.json", {"trace_id": "turn", "invalidations": [row]})
            self.assertEqual(score(receipt)["kind"], "search_invalidation")
            with self.assertRaises(ValueError):
                score({}, query="unrelated")
            (run / "memory-source-invalidated.json").unlink()
            prompt(f'- [invalidated source=file:"{source}.bak" reason=source_changed] Old claim removed; re-read source.')
            (traces / "worker.jsonl").unlink()
            with self.assertRaises(ValueError):
                memory.verify(case, run, keeper, traces, "source-bound")
            with self.assertRaises(ValueError):
                score({}, query="unrelated")
            prompt("one current source")
            for wrong in (dict(row, previous_sha256=memory.digest_of(b"other")), dict(row, reason="source_unavailable"),
                          dict(row, source_path="other/" + Path(source).name)):
                with self.subTest(row=wrong), self.assertRaises(ValueError):
                    score(dict(receipt, invalidated_sources=[wrong]))
            for invalid in (dict(receipt, status="unchecked"), dict(receipt, invalidated_sources_total=0),
                            dict(receipt, invalidated_sources=[], invalidated_sources_artifact={"sha256": digest})):
                with self.subTest(receipt=invalid), self.assertRaises(ValueError):
                    score(invalid)
            other = Path(temp) / "other-keeper" / "raw-traces"
            other.mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, "belongs to a different Keeper"):
                memory.verify(case, run, keeper, other, "source-bound")
            for options in ({"session": "another"}, {"assistant": "another"}, {"directory": other}):
                with self.subTest(options=options), self.assertRaises(ValueError):
                    score(receipt, **options)
            seed["facts"][0]["source"]["sha256"] = memory.digest_of(b"another seed")
            save("memory-source-seed.json", seed)
            with self.assertRaises(ValueError):
                score(receipt)

    def test_locale_check_preserves_the_graded_workspace(self):
        case = ROOT / "benchmarks/coding/cases/l2-context-policy-adaptation"
        command = json.loads((case / "case.json").read_text())["worker_check"]

        def observe(workspace):
            files = {}
            sandbox.copy_tree(workspace, None, observation=files)
            return files

        for use_solution, expected_exit in [(False, 1), (True, 0)]:
            with self.subTest(use_solution=use_solution), tempfile.TemporaryDirectory() as tmp:
                workspace = Path(tmp) / "workspace"
                shutil.copytree(case / "workspace", workspace)
                if use_solution:
                    shutil.copyfile(case / "solution/assistant.py", workspace / "assistant.py")
                before = observe(workspace)
                result = subprocess.run(command, cwd=workspace, capture_output=True, text=True)
                self.assertEqual(result.returncode, expected_exit, result.stderr)
                self.assertEqual(observe(workspace), before)

    def test_post_edit_check_requires_the_workers_workspace_and_typed_exit(self):
        case_dir = ROOT / "benchmarks/coding/cases/l1-context-state-resolution"
        case = json.loads((case_dir / "case.json").read_text())
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            run = root / "run-one"
            keeper = "coding-eval-" + run.name
            workspace = root / keeper / "workspace"
            shutil.copytree(case_dir / "workspace", workspace)
            run.mkdir()
            traces = root / "keepers" / keeper / "raw-traces"
            traces.mkdir(parents=True)
            path = traces / "worker.jsonl"
            session = "fixture-trace"
            sandbox.write_receipt(run / "msg-submit.json", {"operation_id": "admitted"})
            sandbox.write_receipt(run / "operation-final.json", {"operation_id": "admitted", "outcome_ref": session + "#3"})
            sandbox.write_receipt(run / "worker-turn.json", {"trace_id":session, "turn_ref":session + "#3", "keeper":keeper})
            events = []
            def event(kind, **fields):
                events.append(dict(trace_version=4, session_id=session, worker_run_id="worker",
                                   seq=len(events) + 1, record_type=kind, **fields))
                path.write_text("".join(json.dumps(item) + "\n" for item in events))
            def tool(name, call, args, result):
                event("tool_execution_started", tool_name=name, tool_use_id=call, tool_input=args)
                event("tool_execution_finished", tool_name=name, tool_use_id=call,
                      tool_error=False, tool_result=json.dumps(result))
            def grade():
                info = {}
                with tempfile.TemporaryDirectory() as destination:
                    sandbox.prepare_snapshot(case_dir, workspace, Path(destination), worker_workspace=info)
                sandbox.write_receipt(run / "verify-receipt.json", {"inputs":{"worker_workspace":info}})
            def score():
                return worker_check.classify(case, traces, run, keeper)
            event("run_started")
            shutil.copyfile(case_dir / "solution/current_region.txt", workspace / "current_region.txt")
            tool("Edit", "edit", {}, {})
            event("run_finished")
            self.assertEqual(score()["state"], "not_run")
            events.pop()
            path.write_text("".join(json.dumps(item) + "\n" for item in events))
            worker_check.observe(workspace, traces, run)
            code = subprocess.run(["bash", "check.sh"], cwd=workspace, capture_output=True).returncode
            self.assertEqual(code, 0)
            loc = {"scope":"playground_subpath", "playground_root":str(workspace.parent),
                   "relative_cwd":"workspace", "cwd":str(workspace)}
            body = {"typed":True, "ok":True, "status":{"kind":"exit","code":code}, "execution_location":loc}
            args = {"argv":["bash","check.sh"]}
            prefix = events.copy()
            for arguments, result, expected in [
                (args, body, "ran"),
                ({"command":"bash check.sh"}, body, "ran"),
                (args, dict(body, ok=False, status={"kind":"exit","code":1}), "ran"),
                ({"argv":["pwd"]}, body, "unreported"),
                (args, dict(body, execution_location=dict(loc, relative_cwd="elsewhere")), "unreported")
            ]:
                events[:] = prefix
                tool("Execute", "check", arguments, result)
                event("run_finished")
                grade()
                with self.subTest(arguments=arguments, result=result):
                    actual = score()
                    self.assertEqual(actual["state"], expected)
                    if expected == "ran":
                        self.assertEqual(actual["exit_code"], result["status"]["code"])
            events[:] = prefix
            tool("Execute", "check", args, body)
            with (workspace / "current_region.txt").open("a") as out:
                out.write("later version\n")
            event("run_finished")
            grade()
            self.assertEqual(score()["state"], "unreported")
            observation = run / "worker-turn.json"
            sandbox.write_receipt(observation, {"trace_id":"different", "turn_ref":session + "#3", "keeper":keeper})
            with self.assertRaises(ValueError):
                score()

    def test_coverage_belongs_to_one_settled_episode(self):
        usage = {"input_tokens": 24, "output_tokens": 6, "cost_usd": 0.25}
        fixture = ROOT / "test/fixtures/coding_eval_operation_response.sh"
        with tempfile.TemporaryDirectory() as tmp:
            identity = self.driver(Path(tmp), "run_id_of fixture model l1-calc-add 1")
            self.assertEqual(identity.returncode, 0, identity.stderr)
            keeper = "coding-eval-" + identity.stdout.strip()
        for op_id, name, turns, measured, expected in (
            ("kmsg-accepted", keeper, 1, usage, (24, 6, 0.25)),
            ("kmsg-accepted", keeper, 1, {**usage, "cost_usd": None}, (24, 6, None)),
            ("kmsg-accepted", keeper, 1, None, (None, None, None)),
            ("kmsg-accepted", keeper, 2, usage, (None, None, None)),
            ("kmsg-other", keeper, 1, usage, (None, None, None)),
            ("kmsg-accepted", "other-keeper", 1, usage, (None, None, None)),
        ):
            with self.subTest(op_id=op_id, name=name, turns=turns, measured=measured), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                snapshot = {"name": name, "metrics": {"last_usage_reported_at": None,
                            "total_turns": turns, "accounted_usage": measured}}
                (root / "config-response.json").write_text(json.dumps(snapshot))
                status = {"operation_id": op_id, "state": "Failed"}
                proc = subprocess.run(["bash", str(fixture), str(ROOT), str(root), json.dumps(status)],
                                      capture_output=True, text=True)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                receipt = json.loads((root / "out/runs.jsonl").read_text())
                self.assertFalse(receipt["passed"])
                self.assertEqual(tuple(receipt[k] for k in ("input_tokens", "output_tokens", "cost_usd")), expected)
                self.assertEqual(receipt["usage_scope"], "settled_keeper_turn" if expected[0] is not None else None)

    def test_help_preserves_caller_session_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            header = Path(tmp) / "caller.headers"
            header.write_text("fixture")
            subprocess.run(
                ["bash", str(ROOT / "scripts/harness_coding_eval.sh"), "--help"],
                env={**os.environ, "MCP_SESSION_HEADER_FILE": str(header)},
                check=True, capture_output=True,
            )
            self.assertEqual(header.read_text(), "fixture")

    def test_operator_mcp_session_uses_direct_transport(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            result = self.driver(root, '''export TMPDIR="$2"
unset MCP_TOKEN
MCP_URL=http://127.0.0.1:32100/mcp
MCP_SESSION_HEADER_FILE="$2/session.headers"
printf '%s\\n' 'Origin: http://127.0.0.1:32100' 'Cookie: fixture' > "$MCP_SESSION_HEADER_FILE"
MCP_CURL_EXTRA_ARGS=--ipv4
CURL_RETRY_COUNT=1
curl() {
  printf '%s\\n' "$@" > "$argv_file"
  return 7
}
argv_file="$2/operator.argv"
mcp_jsonrpc_call 1 ping '{}' >/dev/null
argv_file="$2/bearer.argv"
mcp_jsonrpc_call 2 ping '{}' '' fixture-token >/dev/null
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            operator = (root / "operator.argv").read_text().splitlines()
            bearer = (root / "bearer.argv").read_text().splitlines()
            self.assertEqual(operator[:5], ["--disable", "--noproxy", "*", "--max-redirs", "0"])
            self.assertNotIn("--ipv4", operator)
            self.assertIn("--ipv4", bearer)

    def test_mcp_handshake_uses_transport_for_the_selected_credential(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            result = self.driver(root, '''export TMPDIR="$2"
unset MCP_TOKEN
MCP_URL=http://127.0.0.1:32100/mcp
MCP_SESSION_HEADER_FILE="$2/session.headers"
printf '%s\\n' 'Origin: http://127.0.0.1:32100' 'Cookie: fixture' > "$MCP_SESSION_HEADER_FILE"
curl() {
  local direct=false response_headers="" credential="" request=""
  if [[ "$1" == --disable ]]; then
    [[ "$2" == --noproxy && "$3" == '*' && "$4" == --max-redirs && "$5" == 0 ]] || return 1
    direct=true
    shift 5
  fi
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      -D) response_headers="$2"; shift ;;
      -H)
        if [[ "$2" == @* ]]; then credential="$(<"${2#@}")"; fi
        shift ;;
      -d) request="$2"; shift ;;
    esac
    shift
  done
  jq -cn --argjson direct "$direct" --arg credential "$credential" --argjson request "$request" \\
    '{direct:$direct, credential:$credential, method:$request.method}' >> "$TMPDIR/handshake.jsonl"
  if [[ -n "$response_headers" ]]; then
    printf 'HTTP/1.1 200 OK\\r\\nMcp-Session-Id: fixture-mcp\\r\\n\\r\\n' > "$response_headers"
  fi
}
initialize_mcp_session
MCP_TOKEN=fixture-token initialize_mcp_session
MCP_SESSION_HEADER_FILE=""
initialize_mcp_session
[[ "$MCP_SESSION_ID" == fixture-mcp ]]
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = [json.loads(row) for row in (root / "handshake.jsonl").read_text().splitlines()]
            self.assertEqual(calls, [
                {"direct": direct, "credential": credential, "method": method}
                for direct, credential in (
                    (True, "Origin: http://127.0.0.1:32100\nCookie: fixture"),
                    (False, "Authorization: Bearer fixture-token"),
                    (False, ""),
                )
                for method in ("initialize", "notifications/initialized")
            ])

    def test_local_contract_bootstrap_uses_direct_transport(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            result = self.driver(root, r'''
export TMPDIR="$2"
unset MCP_TOKEN
MCP_URL=http://127.0.0.1:32100/mcp
MCP_SESSION_HEADER_FILE="$2/session.headers"
printf '%s\n' 'Origin: http://127.0.0.1:32100' > "$MCP_SESSION_HEADER_FILE"
source <(sed -n '/^wait_for_mcp_initialize_ready() {$/,/^}$/p' \
  "$ROOT_DIR/scripts/harness/contract/run_all.sh")
curl() {
  printf '%s\n' "$1" >> "$TMPDIR/transport.argv"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -D) printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n' > "$2"; shift ;;
      -o) printf '%s\n' '{"jsonrpc":"2.0","id":0,"result":{}}' > "$2"; shift ;;
      -w) printf '%s' 200; shift ;;
    esac
    shift
  done
}
harness_wait_for_health 32100 2
wait_for_mcp_initialize_ready "$MCP_URL" 2
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = (root / "transport.argv").read_text().splitlines()
            self.assertEqual(calls, ["--disable", "--disable"])

    def test_auth_denial_probes_use_the_contract_transport(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            result = self.driver(root, r'''
export TMPDIR="$2"
unset MCP_TOKEN
MCP_URL=http://127.0.0.1:32100/mcp
GRAPHQL_URL="${MCP_URL%/mcp}/graphql"
QUERY='{}'
MCP_SESSION_HEADER_FILE="$2/session.headers"
AUTH_HEADER_FILE="$MCP_SESSION_HEADER_FILE"
printf '%s\n' 'Origin: http://127.0.0.1:32100' 'Cookie: fixture' > "$AUTH_HEADER_FILE"
source <(sed -n -e '/^curl_with_retry() {$/,/^}$/p' -e '/^post_with_accept_auth() {$/,/^}$/p' \
  "$ROOT_DIR/scripts/harness/contract/streamable_http_contract.sh")
source <(sed -n '/^unauthenticated_post() {$/,/^}$/p' \
  "$ROOT_DIR/scripts/harness/contract/graphql_transport_auth_parity_contract.sh")
curl() {
  local direct=false auth="" protocol=""
  if [[ "$1" == --disable ]]; then
    direct=true
    shift 5
  fi
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -H) if [[ "$2" == Authorization:* || "$2" == @* ]]; then auth="$2"; fi; shift ;;
      -w) printf '%s' 401; shift ;;
      --http1.1|--http2-prior-knowledge) protocol="$1" ;;
    esac
    shift
  done
  jq -cn --argjson direct "$direct" --arg auth "$auth" --arg protocol "$protocol" \
    '{direct:$direct, auth:$auth, protocol:$protocol}' >> "$TMPDIR/auth-probes.jsonl"
}
run_probes() {
  local output_dir="$1"
  AUTH_CURL_COMMAND="$(mcp_curl_command)"
  CURL_COMMAND="$AUTH_CURL_COMMAND"
  post_with_accept_auth application/json '{}' "$output_dir/h" "$output_dir/b" __NO_AUTH__
  post_with_accept_auth application/json '{}' "$output_dir/h" "$output_dir/b" 'Basic fixture'
  post_with_accept_auth application/json '{}' "$output_dir/h" "$output_dir/b" 'Bearer fixture-rejected'
  [[ "$(unauthenticated_post h1 "$output_dir/b")" == 401 ]]
  [[ "$(unauthenticated_post h2 "$output_dir/b")" == 401 ]]
}
run_probes "$2"
MCP_TOKEN=fixture-token run_probes "$2"
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = [json.loads(row) for row in (root / "auth-probes.jsonl").read_text().splitlines()]
            self.assertEqual(calls, [
                {"direct": direct, "auth": credential, "protocol": protocol}
                for direct in (True, False)
                for credential, protocol in (
                    ("", ""), ("Authorization: Basic fixture", ""), ("Authorization: Bearer fixture-rejected", ""),
                    ("", "--http1.1"), ("", "--http2-prior-knowledge"),
                )
            ])

    def test_on_demand_memory_is_visible_only_in_the_admitted_turn(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def write(name, value):
                (root / name).write_text(json.dumps(value))
            stale = "the previous setting"
            write("memory.json", {"claims": [stale]})
            write("msg-submit.json", {"operation_id": "kmsg-own"})
            write("operation-final.json", {"operation_id": "kmsg-own", "outcome_ref": "turn#1"})
            write("last-prompt.json", {"keeper": "case", "trace_id": "turn", "turn_ref": "turn#1",
                  "blocks": [{"id": "memory_os_recall", "text": "one stored claim"}], "assembled": ""})
            call = {"worker_run_id": "runner", "session_id": "turn",
                    "tool_name": "keeper_memory_search", "tool_use_id": "call"}
            body = {"query": "setting", "source": "current",
                    "matches": [{"text": stale, "store": "current_memory_snapshot"}]}
            start = {**call, "seq": 1, "record_type": "tool_execution_started", "tool_input": {"query": "setting"}}
            finish = {**call, "seq": 2, "record_type": "tool_execution_finished", "tool_error": False,
                      "tool_result": json.dumps(body)}
            response = {**call, "seq": 3, "record_type": "assistant_block"}
            def events(*rows):
                (root / "trace.jsonl").write_text("".join(json.dumps(row) + "\n" for row in rows))
            def verify(mode="seeded"):
                return memory.verify(root, root, "case", root, mode)
            events(start, finish, response)
            self.assertEqual(verify()["memory_search_call_ids"], ["call"])
            for change in ({"session_id": "other"}, {"worker_run_id": "other"}, {"tool_error": True},
                           {"tool_use_id": "other"}, {"tool_result": "[masc:blob hidden]"}):
                with self.subTest(change=change):
                    events(start, {**finish, **change}, response)
                    with self.assertRaises(ValueError):
                        verify()
            events(start, finish)
            with self.assertRaises(ValueError):
                verify()
            events(start, finish, response)
            write("operation-final.json", {"operation_id": "kmsg-other", "outcome_ref": "turn#1"})
            with self.assertRaises(ValueError):
                verify()

    def driver(self, root, script):
        setup = '''source "$1/scripts/harness_coding_eval.sh" --models ollama:org/model,ollama:org-model --out "$2/out" --memory-mode off
CONFIG_DIR="$2/config"
mkdir -p "$CONFIG_DIR"
[[ -f "$CONFIG_DIR/runtime.toml" ]] || : > "$CONFIG_DIR/runtime.toml"
EXPERIMENT_DIGEST=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
assert_experiment_inputs() { :; }
run_fixture_episode() {
  local request
  request="$(jq -c '{id, timeout_sec, prompt, test_files:["check.sh"], worker_check:null}' "$3/case.json")" || return 1
  run_one "$@" "$request"
}
'''
        return subprocess.run(["bash", "-c", setup + script, "coding-boundary-fixture", str(ROOT), str(root)],
                              capture_output=True, text=True)

    def test_episode_shutdown_precedes_session_cleanup_on_failure_and_resume(self):
        program = r'''
fixture="$2"
scenario="$3"
source "$1/scripts/harness_coding_eval.sh" --benchmark swebench-verified --models fixture:model \
  --out "$fixture/out" --cases "$fixture/cases"
LIVE_RUN_DIR="$fixture/live"
TARGET_DIR="$LIVE_RUN_DIR/target"
CONFIG_DIR="$TARGET_DIR/config"
mkdir -p "$CONFIG_DIR" && : > "$CONFIG_DIR/runtime.toml"
MCP_SESSION_HEADER_FILE="$fixture/session.headers"
printf 'fixture-session\n' > "$MCP_SESSION_HEADER_FILE"
PORT=1
EXPERIMENT_DIGEST=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
request='{"id":"sum","timeout_sec":60,"prompt":"sum","test_files":[],"worker_check":null}'
assert_experiment_inputs() {
  [[ -z "${REGISTERED_ASSIGNMENTS[*]:-}" ]]
}
coding_keeper_up() {
  printf '%s\n' "$1" > "$fixture/name"
  printf 'up\n' >> "$fixture/events"
  [[ "$scenario" != ambiguous ]]
}
curl() {
  local name arg has_session=false has_base=false has_root=false status=200
  name="$(cat "$fixture/name")" || return 1
  [[ "${!#}" == "http://127.0.0.1:1/api/v1/keepers/$name/shutdown" ]] || return 1
  [[ "$1" == --disable && "$2" == --noproxy && "$3" == '*' ]] || return 1
  for arg in "$@"; do
    case "$arg" in
      "@$MCP_SESSION_HEADER_FILE") [[ -s "$MCP_SESSION_HEADER_FILE" ]] && has_session=true ;;
      "x-masc-expected-base-path: $fixture/live/target") has_base=true ;;
      "x-masc-expected-masc-root: $fixture/live/target/.masc") has_root=true ;;
    esac
  done
  [[ "$has_session" == true && "$has_base" == true && "$has_root" == true ]] || return 1
  printf 'shutdown\n' >> "$fixture/events"
  if [[ ! -e "$fixture/refused" ]]; then
    case "$scenario" in
      foreign) touch "$fixture/refused"; name=another-keeper ;;
      redirect) touch "$fixture/refused"; status=302 ;;
    esac
  fi
  jq -cn --arg n "$name" --arg scenario "$scenario" \
    '{ok:true,action:"shutdown",name:$n} + (if $scenario=="ambiguous" then {already_absent:true} else {} end)'
  printf '\n%s' "$status"
}
call_mcp_tool() { printf 'unexpected MCP call\n' >> "$fixture/events"; return 1; }
harness_stop_server() {
  if [[ -e "$MCP_SESSION_HEADER_FILE" ]]; then
    printf 'server with credentials\n' >> "$fixture/events"
  else
    printf 'server\n' >> "$fixture/events"
  fi
}
if [[ "$scenario" == reserved ]]; then
  id="$(run_id_of fixture model sum 1)"
  mkdir "$OUT_DIR/runs/$id"
fi
if [[ "$scenario" == handled || "$scenario" == foreign || "$scenario" == redirect ]]; then
  if run_one fixture model "$fixture/cases/sum" 1 "$request"; then exit 91; fi
  recorded="$LIVE_RUN_DIR/keeper-shutdown/$(cat "$fixture/name").json"
  if [[ "$scenario" != handled ]]; then
    [[ ! -e "$recorded" ]]
    # The pending shutdown still addresses its original invocation on exit.
    TARGET_DIR="$fixture/another-workspace"
    PORT=2
    LIVE_RUN_DIR="$fixture/another-live"
  else
    [[ -s "$recorded" ]]
  fi
  printf 'continued\n' >> "$fixture/events"
else
  run_one fixture model "$fixture/cases/sum" 1 "$request"
fi
'''
        scenarios = {
            "errexit": (1, ["up", "shutdown", "server"]),
            "handled": (0, ["up", "shutdown", "continued", "server"]),
            "foreign": (0, ["up", "shutdown", "continued", "shutdown", "server"]),
            "redirect": (0, ["up", "shutdown", "continued", "shutdown", "server"]),
            "ambiguous": (0, ["up", "shutdown", "server"]),
            "reserved": (1, ["server"]),
        }
        for scenario, (status, events) in scenarios.items():
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "cases/sum").mkdir(parents=True)
                result = subprocess.run(["bash", "-c", program, "shutdown-fixture", str(ROOT), tmp, scenario],
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual((root / "events").read_text().splitlines(), events)
                records = list((root / "live/keeper-shutdown").glob("*.json"))
                if scenario == "reserved":
                    self.assertEqual(records, [])
                else:
                    name = (root / "name").read_text().strip()
                    self.assertEqual([p.name for p in records], [name + ".json"])
                    ack = json.loads(records[0].read_bytes())
                    self.assertEqual((ack["action"], ack["name"]), ("shutdown", name))
                    if scenario == "ambiguous":
                        self.assertIs(ack["already_absent"], True)
                        row, = (root / "out/runs").glob("*/evidence.json")
                        self.assertEqual(json.loads(row.read_bytes())["status"], "transport_error")

    def test_prebuilt_mode_requires_both_targets_without_running_dune(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            scripts = root / "scripts"
            scripts.mkdir()
            builder = scripts / "dune-local.sh"
            builder.write_text('#!/bin/sh\nprintf "%s\\n" "$@" >> "$PWD/build.log"\n')
            builder.chmod(0o755)
            targets = 'ROOT_DIR="$2"; CLI_EXE="$2/report"; SERVER_EXE="$2/server"\n'
            for present in ((), ("report",), ("server",), ("report", "server")):
                with self.subTest(present=present):
                    for name in ("report", "server"):
                        binary = root / name
                        if name in present:
                            binary.touch()
                            binary.chmod(0o755)
                        else:
                            binary.unlink(missing_ok=True)
                    call = self.driver(root, targets + "CODING_EVAL_SKIP_BUILD=1 ensure_cli_built")
                    self.assertEqual(call.returncode == 0, len(present) == 2, call.stderr)
                    self.assertFalse((root / "build.log").exists())
            call = self.driver(root, targets + "CODING_EVAL_SKIP_BUILD=0 ensure_cli_built")
            self.assertEqual(call.returncode, 0, call.stderr)
            self.assertEqual((root / "build.log").read_text().splitlines(),
                             ["build", "./test/coding_eval_report_cli.exe", "./bin/main_eio.exe"])

    def test_live_server_launches_captured_executable_in_isolated_workspace(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            server = root / "server"
            server.write_text('''#!/bin/sh
if [ "$1" = login ]; then
  [ "$2" = --base-path ] && [ "$4" = --port ] && [ "$6" = --json ] && [ "$#" = 6 ] || exit 2
  mkdir -p "$3/.masc/auth"
  printf 'fixture-session\\n' > "$3/.masc/auth/local-operator.session"
  printf '{"session_file":"%s/.masc/auth/local-operator.session"}\\n' "$3"
  exit 0
fi
[ "$1" = --port ] && [ "$3" = --base-path ] && [ "$#" = 4 ] || exit 2
printf '%s\\n' "$0" "$@" "$MASC_CONFIG_DIR" "$MASC_KEEPER_AUTONOMOUS_ENABLED" \
  "${MCP_TOKEN-unset}" "${SLACK_BOT_TOKEN-unset}" "${OLLAMA_CLOUD_API_KEY-unset}" > "$4/launched"
exec sleep 15
''')
            server.chmod(0o755)
            result = self.driver(root, '''SERVER_EXE="$2/server"
TARGET_DIR="$2/target"; CONFIG_DIR="$2/config"; SERVER_LOG="$2/server.log"
PORT="$(harness_pick_free_port)"
export SLACK_BOT_TOKEN=fixture OLLAMA_CLOUD_API_KEY=fixture
cleanup() { [[ -z "$SERVER_PID" ]] || kill "$SERVER_PID" 2>/dev/null || true; }
harness_wait_for_health() {
  for _ in 1 2 3 4 5; do [[ -s "$TARGET_DIR/launched" ]] && return 0; sleep 0.1; done
  return 1
}
export TMPDIR="$2"
curl() {
  [[ "$1" == --disable && "$2" == --noproxy && "$3" == '*' && "$4" == --max-redirs && "$5" == 0 ]] || return 1
  case "${!#}" in
    */auth/session) printf '%s' '{"csrf_token":"fixture-csrf"}' ;;
    *) return 1 ;;
  esac
}
initialize_mcp_session() {
  local copy
  copy="$(_mcp_auth_header_file)" || return 1
  cmp "$copy" "$MCP_SESSION_HEADER_FILE" || return 1
  rm -f "$copy"
  if _mcp_auth_header_file "" "http://127.0.0.1:1/mcp"; then return 1; fi
  [[ -s "$MCP_SESSION_HEADER_FILE" ]] || return 1
  [[ "$(sed -n '3p' "$MCP_SESSION_HEADER_FILE")" = 'x-masc-csrf-token: fixture-csrf' ]] || return 1
}
start_live_server
printf '%s' "$PORT"
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            launched = (root / "target/launched").read_text().splitlines()
            self.assertEqual(launched, [str(server), "--port", result.stdout, "--base-path",
                             str(root / "target"), str(root / "config"),
                             "0", "unset", "unset", "unset"])

    def test_build_directory_and_frozen_binaries_share_one_owner(self):
        for relative in (False, True):
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                source = root / "build with spaces"
                configured = os.path.relpath(source, ROOT) if relative else str(source)
                scripts = root / "project/scripts"
                scripts.mkdir(parents=True)
                builder = scripts / "dune-local.sh"
                builder.write_text('''#!/usr/bin/env bash
set -eu
for target in ./bin/main_eio.exe ./test/coding_eval_report_cli.exe; do
  file="$DUNE_BUILD_DIR/default/${target#./}"
  mkdir -p "$(dirname "$file")"
  printf '#!/bin/sh\\nprintf "original %s %%s\\\\n" "$1"\\n' "$target" > "$file"
  chmod +x "$file"
done
''')
                builder.chmod(0o755)
                program = '''source "$1/scripts/harness_coding_eval.sh" --models ollama:model --out "$2/out"
ROOT_DIR="$2/project"
ensure_cli_built
CODING_EVAL_SKIP_BUILD=1 ensure_cli_built
[[ "$SERVER_EXE" -ef "$3/default/bin/main_eio.exe" && "$CLI_EXE" -ef "$3/default/test/coding_eval_report_cli.exe" ]]
ROOT_DIR="$1"; LIVE_RUN_DIR="$2"; freeze_executables
for file in "$3/default/bin/main_eio.exe" "$3/default/test/coding_eval_report_cli.exe"; do
  printf '#!/bin/sh\\nexit 9\\n' > "$file"
done
"$SERVER_EXE" login; "$SERVER_EXE" serve; "$CLI_EXE" report
'''
                proc = subprocess.run(["bash", "-c", program, "fixture", str(ROOT), str(root), str(source)],
                    env={**os.environ, "DUNE_BUILD_DIR": configured, "CODING_EVAL_SKIP_BUILD": "0"},
                    cwd=root, text=True, capture_output=True)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                self.assertEqual(proc.stdout.splitlines(), ["original ./bin/main_eio.exe login",
                    "original ./bin/main_eio.exe serve", "original ./test/coding_eval_report_cli.exe report"])
                self.assertFalse((root / "bin/masc").stat().st_mode & 0o222)

    def test_relative_output_produces_the_servers_absolute_config_path(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            # The corpus has context-recovery cases, so preparing runs the
            # server's `config set`; a stand-in that accepts it keeps this case
            # about paths.
            server = root / "server"
            server.write_text('#!/bin/sh\nexit 0\n')
            server.chmod(0o755)
            script = '''source "$1/scripts/harness_coding_eval.sh" --models ollama:test --out "relative results"
SERVER_EXE="$2/server"; CLI_EXE=/bin/sh
docker() { printf '%s\\n' sha256:fixture; }
prepare_live_environment
[[ "$OUT_DIR" == "$2/relative results" && "$CONFIG_DIR" == "$TARGET_DIR/.masc/config" ]]
[[ -f "$CONFIG_DIR/runtime.toml" && -x "$SERVER_EXE" && -x "$CLI_EXE" ]]
[[ "$SERVER_EXE" == "$LIVE_RUN_DIR/bin/masc" && "$CLI_EXE" == "$LIVE_RUN_DIR/bin/coding_eval_report" ]]
'''
            result = subprocess.run(["bash", "-c", script, "fixture", str(ROOT), str(root)],
                                    cwd=root, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)

    # Memory OS reads recall and the Librarian from runtime.toml only. The
    # harness sets both in this invocation's config copy while preparing, so
    # the frozen inputs carry them, and only when a context-recovery case runs.
    def test_context_recovery_cases_set_the_memory_switches_in_the_config_copy(self):
        for case_ids, expected in (("", True), ("l1-bash-classify", False)):
            with self.subTest(case_ids=case_ids), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                server = root / "server"
                server.write_text('#!/bin/sh\nprintf \'%s %s\\n\' "$MASC_CONFIG_DIR" "$*" >> "$MASC_CALLS"\n')
                server.chmod(0o755)
                script = '''source "$1/scripts/harness_coding_eval.sh" --models ollama:test --out "$2/out" ${3:+--case-ids "$3"}
SERVER_EXE="$2/server"; CLI_EXE=/bin/sh
docker() { printf '%s\\n' sha256:fixture; }
export MASC_CALLS="$2/calls"
prepare_live_environment
printf '%s config set --base-path %s transport.https_port=0\\n' "$CONFIG_DIR" "$TARGET_DIR" > "$2/expected-https"
printf '%s config set --base-path %s memory_os.recall=true memory_os.librarian=false\\n' \\
  "$CONFIG_DIR" "$TARGET_DIR" > "$2/expected"
'''
                result = subprocess.run(["bash", "-c", script, "fixture", str(ROOT), str(root), case_ids],
                                        cwd=root, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                memory = (root / "expected").read_text() if expected else ""
                self.assertEqual((root / "calls").read_text(), (root / "expected-https").read_text() + memory)

    def test_admitted_keeper_assignment_preserves_every_other_config_byte(self):
        with tempfile.TemporaryDirectory() as temporary:
            runtime = Path(temporary) / "runtime.toml"
            seed = '[runtime.assignments]\nold = "existing"\n\n[providers.local]\nendpoint = "old"\n'
            runtime.write_text(seed)
            expected = inputs.runtime_identity(runtime, [])
            owners = [("coding-eval-run-one", "local.first"), ("coding-eval-run-two", "local.second")]
            added = ''.join(f'{k} = "{v}"\n' for k, v in owners)
            active = seed.replace('\n\n', '\n' + added + '\n')
            runtime.write_text(active)
            self.assertEqual(inputs.runtime_identity(runtime, owners), expected)
            for mutated in (active.replace('endpoint = "old"', 'endpoint = "new"'),
                            active.replace('old = "existing"', 'old = "other"'),
                            active.replace('old = "existing"', '# edited\nold = "existing"'),
                            active.replace('[providers.local]', '[stowaway]\na = 1\n[providers.local]')):
                runtime.write_text(mutated)
                self.assertNotEqual(inputs.runtime_identity(runtime, owners), expected)
            for invalid in (active.replace("local.first", "local.wrong"), seed,
                            active.replace(added, "") + added, active + added):
                runtime.write_text(invalid)
                with self.assertRaises(ValueError):
                    inputs.runtime_identity(runtime, owners)

    def test_first_keeper_can_create_the_assignment_table(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "runtime.toml"
            row = b'coding-eval-a = "local.model"\n'
            owned = [("coding-eval-a", "local.model")]
            for ending, separator in [(b"", b"\n\n"), (b"\n", b"\n"), (b"\n\n", b"")]:
                prefix = b'[runtime]\ndefault = "local.model"' + ending
                path.write_bytes(prefix)
                original = inputs.runtime_identity(path, [])
                addition = separator + b"[runtime.assignments]\n" + row
                path.write_bytes(prefix + addition)
                self.assertEqual(inputs.runtime_identity(path, owned, original), original)
                path.write_bytes(prefix + b"# unrelated change\n" + addition)
                self.assertNotEqual(inputs.runtime_identity(path, owned, original), original)

    def test_failed_keeper_start_admits_only_attested_assignment(self):
        for mode, accepted in (("committed", True), ("before_commit", True), ("unknown", False),
                               ("other_request", False), ("other_runtime", False), ("stale_revision", False)):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                (root / "config").mkdir()
                (root / "case").mkdir()
                seed = b'[runtime.assignments]\n\n[providers.local]\nendpoint = "fixed"\n'
                (root / "config/runtime.toml").write_bytes(seed)
                (root / "original.toml").write_bytes(seed)
                (root / "commit-mode").write_text(mode)
                (root / "case/case.json").write_text(json.dumps({"id": "case", "timeout_sec": 1,
                                                                 "prompt": "Synthetic fixture"}))
                result = self.driver(root, '''TARGET_DIR="$2/target"
MODE_FILE="$2/commit-mode"; ORIGINAL="$2/original.toml"
assert_experiment_inputs() {
  local -a inputs=("$ROOT_DIR" "$CONFIG_DIR/runtime.toml" "$ORIGINAL")
  if [[ -n "${REGISTERED_ASSIGNMENTS[*]:-}" ]]; then inputs+=("${REGISTERED_ASSIGNMENTS[@]}"); fi
  python3 - "${inputs[@]}" <<'PY'
import importlib.util
from pathlib import Path
import sys

root, live, original = map(Path, sys.argv[1:4])
spec = importlib.util.spec_from_file_location("inputs", root / "scripts/harness/lib/coding_eval_inputs.py")
inputs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inputs)
admitted = [(sys.argv[i + 1], sys.argv[i + 2]) for i in range(4, len(sys.argv), 3)]
assert inputs.runtime_identity(live, admitted) == inputs.runtime_identity(original, [])
PY
}
coding_keeper_up() {
  python3 - "$CONFIG_DIR/runtime.toml" "$MODE_FILE" "$1" "$2" > "$3" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

path, mode_file = map(Path, sys.argv[1:3])
mode = mode_file.read_text()
keeper, args = sys.argv[3], json.loads(sys.argv[4])
data = path.read_bytes()
if mode != "before_commit":
    line = f"{args['name']} = {json.dumps(args['runtime_id'])}\\n".encode()
    path.write_bytes(data.replace(b"\\n\\n", b"\\n" + line + b"\\n", 1))
response = {"ok": False, "action":"up", "name":keeper, "error":"fixture publication error"}
if mode == "unknown" or mode == "before_commit":
    print(json.dumps({"_harness_error": {"message": "fixture transport unavailable"}}))
else:
    committed = data if mode == "stale_revision" else path.read_bytes()
    write = {"applied": True, "revision": {"runtime_assignment": {
        "state": "runtime_config_present",
        "source_revision": hashlib.sha256(b"runtime_config_source\\x00" + committed).hexdigest(),
        "assignment": {"state": "assigned", "runtime_id":
                       "other.model" if mode == "other_runtime" else args["runtime_id"]},
    }}}
    response["keeper_config_write"] = write
    if mode == "other_request":
        response["name"] = "another-keeper"
    print(json.dumps(response))
PY
  return 1
}
tool_error_text() { printf '%s' 'fixture publication error'; }
keeper_tool_call_names() { printf '%s' '[]'; }
request_keeper_shutdown() { :; }
run_fixture_episode ollama org-model "$2/case" 1
assert_experiment_inputs
''')
                self.assertEqual(result.returncode == 0, accepted, result.stderr)
                if accepted:
                    receipt = json.loads((root / "out/runs.jsonl").read_text())
                    self.assertFalse(receipt["passed"])
                    self.assertEqual(receipt["status"], "transport_error")
                    self.assertIsNone(receipt["input_tokens"])

    def identity_fixture(self, root):
        (root / "config").mkdir()
        (root / "config/runtime.toml").write_text("")
        (root / "case").mkdir()
        (root / "case/case.json").write_text(json.dumps(
            {"id": "case", "timeout_sec": 1, "verify": "verify.sh", "prompt": "controlled resume"}))
        observed = self.driver(root, '''declare_requested_runtimes
jq -cn --arg first_alias "$(model_alias_of ollama org/model)" --arg second_alias "$(model_alias_of ollama org-model)" \\
  --arg first_run "$(run_id_of ollama org/model case 1)" --arg second_run "$(run_id_of ollama org-model case 1)" \\
  '{first_alias:$first_alias,second_alias:$second_alias,first_run:$first_run,second_run:$second_run}'
''')
        self.assertEqual(observed.returncode, 0, observed.stderr)
        return json.loads(observed.stdout)

    def test_requested_runtimes_reuse_a_configured_binding_and_share_its_allowance(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "config").mkdir()
            seed = ('[providers.pool]\nendpoint = "https://pool.invalid"\n\n'
                    '[models.known]\napi-name = "known.1"\n\n[pool.known]\nmax-concurrent = 4\n')
            (root / "config/runtime.toml").write_text(seed)
            observed = self.driver(root, '''MODELS=pool:known,pool:known.1
declare_requested_runtimes
model_alias_of pool known
''')
            self.assertEqual(observed.returncode, 0, observed.stderr)
            self.assertEqual(observed.stdout.strip(), "known")
            text = (root / "config/runtime.toml").read_text()
            self.assertTrue(text.startswith(seed), "the configured binding is left as written")
            config = tomllib.loads(text)
            added = [key for key in config["pool"] if key != "known"]
            self.assertEqual(len(added), 1)
            self.assertEqual(config["pool"][added[0]], {"max-concurrent": 4})
            self.assertEqual(config["models"][added[0]]["api-name"], "known.1")

    def test_original_cohorts_have_separate_runtime_and_run_identities(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            observed = self.identity_fixture(root)
            self.assertNotEqual(observed["first_alias"], observed["second_alias"])
            self.assertNotEqual(observed["first_run"], observed["second_run"])
            config = tomllib.loads((root / "config/runtime.toml").read_text())
            for label, model in (("first", "org/model"), ("second", "org-model")):
                alias = observed[label + "_alias"]
                self.assertEqual(config["models"][alias]["api-name"], model)
                self.assertIn(alias, config["ollama"])
                run_id = observed[label + "_run"]
                receipt = root / "out/runs" / run_id / "evidence.json"
                receipt.parent.mkdir(parents=True)
                receipt.write_text(json.dumps({"run_id": run_id, "provider": "ollama", "model": model,
                    "case_id": "case", "run_index": 1, "experiment_digest": "a" * 64, "memory_mode": "off"}))
            resumed = self.driver(root, '''run_fixture_episode ollama org/model "$2/case" 1
run_fixture_episode ollama org-model "$2/case" 1
''')
            self.assertEqual(resumed.returncode, 0, resumed.stderr)
            self.assertIn("skip " + observed["first_run"], resumed.stderr)
            self.assertIn("skip " + observed["second_run"], resumed.stderr)

    def test_resume_checks_every_original_run_field(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            observed = self.identity_fixture(root)
            run_id = observed["first_run"]
            receipt = root / "out/runs" / run_id / "evidence.json"
            receipt.parent.mkdir(parents=True)
            original = {"run_id": run_id, "provider": "ollama", "model": "org/model", "case_id": "case",
                        "run_index": 1, "experiment_digest": "a" * 64, "memory_mode": "off"}
            for key, changed in (("run_id", "foreign-run"), ("provider", "foreign-provider"),
                                 ("model", "org-model"), ("case_id", "foreign-case"), ("run_index", 2),
                                 ("run_index", True), ("experiment_digest", "b" * 64), ("memory_mode", "seeded")):
                with self.subTest(field=key, changed=changed):
                    data = json.dumps({**original, key: changed})
                    receipt.write_text(data)
                    refused = self.driver(root, 'run_fixture_episode ollama org/model "$2/case" 1\n')
                    self.assertNotEqual(refused.returncode, 0, refused.stdout + refused.stderr)
                    self.assertIn("run receipt identity differs", refused.stderr)
                    self.assertNotIn("skip " + run_id, refused.stderr)
                    self.assertEqual(receipt.read_text(), data)

    def test_collect_refuses_duplicate_json_before_replacing_the_index(self):
        for duplicate in ("provider", "model", "memory_mode", "experiment_digest", "run_id", "nested", "manifest"):
            with self.subTest(duplicate=duplicate), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                (root / "runs/run").mkdir(parents=True)
                declared = {"memory_mode": "off"}
                digest = hashlib.sha256(inputs.encode(declared)).hexdigest()
                manifest = {"experiment_digest": digest, "inputs": declared}
                row = {"run_id": "run", "experiment_digest": digest, "memory_mode": "off",
                       "provider": "declared-provider", "model": "declared-model"}
                for order in ("prefix", "suffix"):
                    manifest_bytes = json.dumps(manifest)
                    row_bytes = json.dumps(row)
                    if duplicate == "manifest":
                        manifest_bytes = (
                            '{"experiment_digest":"foreign",' + manifest_bytes[1:]
                            if order == "prefix"
                            else manifest_bytes[:-1] + ',"experiment_digest":"foreign"}'
                        )
                    elif duplicate == "nested":
                        row_bytes = '{"details":{"model":"first","model":"second"},' + row_bytes[1:]
                    elif order == "prefix":
                        row_bytes = json.dumps({duplicate: "conflicting-value"})[:-1] + "," + row_bytes[1:]
                    else:
                        row_bytes = row_bytes[:-1] + "," + json.dumps({duplicate: "conflicting-value"})[1:]
                    (root / "experiment.json").write_text(manifest_bytes)
                    (root / "runs/run/evidence.json").write_text(row_bytes)
                    index = root / "runs.jsonl"
                    index.write_text("previous accepted index\n")
                    result = subprocess.run([sys.executable, str(ROOT / "scripts/harness/lib/coding_eval_inputs.py"),
                        "collect", "--experiment", str(root / "experiment.json"), "--runs", str(root / "runs"),
                        "--out", str(index)], capture_output=True, text=True)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("duplicate JSON object key", result.stderr)
                    self.assertEqual(index.read_text(), "previous accepted index\n")
                    self.assertEqual(list(root.glob(".coding-eval-rows-*")), [])

    def test_node_oracle_edit_does_not_fix_the_candidate(self):
        if not shutil.which("node"):
            self.skipTest("Node is unavailable for the fixed corpus control")
        for case_id, target in [("l1-node-sum", "sum.js"), ("l2-node-stats", "stats.js")]:
            with self.subTest(case_id=case_id), tempfile.TemporaryDirectory() as temporary:
                case = ROOT / "benchmarks/coding/cases" / case_id
                workspace = Path(temporary) / "candidate"
                shutil.copytree(case / "workspace", workspace)
                original = hashlib.sha256((workspace / target).read_bytes()).hexdigest()
                (workspace / "check.js").write_text("process.exit(0);\n")
                before = subprocess.run(["bash", str(case / "verify.sh"), str(workspace)], capture_output=True)
                self.assertEqual(before.returncode, 0)
                snapshot = Path(temporary) / "snapshot"
                snapshot.mkdir()
                sandbox.prepare_snapshot(case, workspace, snapshot)
                after = subprocess.run(["bash", str(case / "verify.sh"), str(snapshot / "workspace")], capture_output=True)
                self.assertNotEqual(after.returncode, 0)
                self.assertEqual(hashlib.sha256((snapshot / "workspace" / target).read_bytes()).hexdigest(), original)
                self.assertEqual((snapshot / "workspace/check.js").read_bytes(), (case / "workspace/check.js").read_bytes())

    def test_candidate_link_is_refused_before_host_oracle_restoration(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            candidate = root / "candidate"
            candidate.mkdir()
            marker = root / "marker"
            marker.write_text("unchanged")
            (candidate / "check.sh").symlink_to(marker)
            with self.assertRaises(sandbox.InputRefused):
                sandbox.prepare_snapshot(ROOT / "benchmarks/coding/cases/l1-node-sum", candidate, root / "snapshot")
            self.assertEqual(marker.read_text(), "unchanged")

    def test_server_synced_assets_are_bound_without_claiming_the_checkout_bytes_ran(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            managed = root / "runtime"
            for domain in ("prompts", "tools", "mcp"):
                (managed / domain).mkdir(parents=True)
            prompt = managed / "prompts/keeper.md"
            prompt.write_text("older bytes from the executable")
            source_hash = hashlib.sha256(b"requested checkout prompt").hexdigest()
            experiment = root / "experiment.json"
            experiment.write_text(json.dumps({"experiment_digest": "experiment",
                "inputs": {"source_config": [{"path": "prompts/keeper.md", "sha256": source_hash}]}}))
            out = root / "effective-managed-assets.json"
            inputs.capture_managed_assets(managed, experiment, out, False)
            differences = json.loads(out.read_text())["differences_from_source"]
            self.assertEqual(differences, {"prompts/keeper.md": {"source_sha256": source_hash,
                "effective_sha256": hashlib.sha256(prompt.read_bytes()).hexdigest()}})
            inputs.capture_managed_assets(managed, experiment, out, True)
            prompt.write_text("changed after the observation")
            with self.assertRaisesRegex(ValueError, "differ"):
                inputs.capture_managed_assets(managed, experiment, out, True)
            out.unlink()
            (root / "runs/existing").mkdir(parents=True)
            (root / "runs/existing/evidence.json").write_text("{}")
            with self.assertRaisesRegex(ValueError, "previous episodes"):
                inputs.capture_managed_assets(managed, experiment, out, False)

    def test_frozen_resume_rejects_changed_inputs(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "repo"
            root.mkdir()
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(["git", "-C", str(root), "-c", "core.hooksPath=/dev/null", "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "--allow-empty", "-m", "fixture"], check=True)
            script_paths = [
                "scripts/harness_coding_eval.sh",
                "scripts/harness/lib/coding_eval_evidence.sh", "scripts/harness/lib/coding_eval_inputs.py",
                "scripts/harness/lib/coding_eval_sandbox.py", "scripts/harness/lib/coding_eval_memory.py",
                "scripts/harness/lib/server_bootstrap.sh",
                "scripts/harness/lib/local_operator_transport.sh",
                "scripts/harness/lib/mcp_call.sh", "scripts/harness/lib/mcp_jsonrpc.sh",
                "scripts/harness/lib/test_framework.sh", "scripts/lib/mcp_http_wire.py",
                "scripts/harness/lib/coding_eval_worker_check.py", "scripts/harness/lib/coding_eval_usage.py",
                "scripts/harness/prompts/coding_keeper.txt", "config/runtime.toml",
                "cases/case/case.json", "masc", "report", "runtime.toml",
            ]
            for path in script_paths:
                destination = root / path
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_text(path)
            output = Path(temporary) / "out"
            output.mkdir()
            args = types.SimpleNamespace(root=root, cases=root / "cases", runtime_config=root / "runtime.toml",
                binary=root / "masc", report_binary=root / "report", models="fixture:model", memory_mode="off",
                execution_mode="live", image="sha256:" + "a" * 64, acceptance_manifest=None,
                out=output / "experiment.json", check=False)
            inputs.capture(args)
            args.check = True
            inputs.capture(args)
            for relative in (
                "cases/case/case.json", "config/runtime.toml", "runtime.toml", "masc",
                "scripts/harness/prompts/coding_keeper.txt",
                "scripts/harness/lib/coding_eval_memory.py",
                "scripts/harness/lib/local_operator_transport.sh",
            ):
                with self.subTest(changed_input=relative):
                    path = root / relative
                    original = path.read_bytes()
                    path.write_bytes(original + b" changed")
                    with self.assertRaisesRegex(ValueError, "inputs differ"):
                        inputs.capture(args)
                    path.write_bytes(original)
            manifest = json.loads(args.out.read_text())
            original_manifest = args.out.read_text()
            args.out.write_text('{"experiment_digest":"foreign",' + original_manifest[1:])
            with self.assertRaisesRegex(ValueError, "duplicate JSON object key"):
                inputs.capture(args)
            args.out.write_text(original_manifest)
            run = output / "runs/run/evidence.json"
            run.parent.mkdir(parents=True)
            row = {"run_id": "run", "experiment_digest": manifest["experiment_digest"], "memory_mode": "off"}
            run.write_text(json.dumps(row))
            collection = types.SimpleNamespace(experiment=args.out, runs=output / "runs", out=output / "runs.jsonl")
            inputs.collect(collection)
            self.assertEqual(json.loads(collection.out.read_text()), row)
            row["experiment_digest"] = "b" * 64
            run.write_text(json.dumps(row))
            with self.assertRaisesRegex(ValueError, "another experiment"):
                inputs.collect(collection)

    def test_actual_docker_grading_keeps_host_inputs_outside(self):
        if DOCKER_IMAGE is None:
            self.skipTest("pass --docker-image for actual Docker grading")
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            case = root / "case"
            workspace = root / "candidate"
            (case / "workspace").mkdir(parents=True)
            workspace.mkdir()
            (case / "case.json").write_text(json.dumps({"verify": "verify.sh", "test_files": ["check.sh"],
                                                       "timeout_sec": 60}))
            (case / "verify.sh").write_text('set -eu\nbash "$1/check.sh"\n')
            (case / "workspace/check.sh").write_text('set -eu\ncd "$(dirname "$0")"\npython3 candidate.py\n')
            marker = root / "host-only-marker"
            marker.write_text("host input")
            (workspace / "candidate.py").write_text(
                "import os,pathlib,socket\n"
                "assert os.getuid() != 0\n"
                "assert os.getenv('CODING_EVAL_HOST_SENTINEL') is None\n"
                "assert not pathlib.Path('/var/run/docker.sock').exists()\n"
                f"assert not pathlib.Path({str(marker)!r}).exists()\n"
                "try:\n pathlib.Path('/input/write-test').write_text('no')\n"
                "except OSError:\n pass\n"
                "else:\n raise AssertionError('input mount is writable')\n"
                "try:\n socket.create_connection(('1.1.1.1',443))\n"
                "except OSError:\n pass\n"
                "else:\n raise AssertionError('grader network is reachable')\n"
                "assert not pathlib.Path('guest-only').exists()\n"
                "pathlib.Path('guest-only').write_text('guest output')\n"
            )
            previous = os.environ.get("CODING_EVAL_HOST_SENTINEL")
            os.environ["CODING_EVAL_HOST_SENTINEL"] = "fixture-only"
            try:
                receipt = root / "receipt.json"
                self.assertEqual(sandbox.grade(case, workspace, DOCKER_IMAGE, "verify", receipt=receipt), 0)
                proof = json.loads(receipt.read_text())
                self.assertEqual(proof["image_id"], DOCKER_IMAGE)
                self.assertEqual(proof["exit_code"], 0)
                self.assertIn("workspace/candidate.py", [row["path"] for row in proof["inputs"]["files"]])
            finally:
                if previous is None:
                    del os.environ["CODING_EVAL_HOST_SENTINEL"]
                else:
                    os.environ["CODING_EVAL_HOST_SENTINEL"] = previous
            self.assertFalse((workspace / "guest-only").exists())
            self.assertEqual(marker.read_text(), "host input")
            descriptor = json.loads((case / "case.json").read_text())
            for stage in ("regression", "build"):
                descriptor[stage] = stage + ".sh"
                (case / (stage + ".sh")).write_text((case / "verify.sh").read_text())
            (case / "case.json").write_text(json.dumps(descriptor))
            output = root / "stages"
            output.mkdir()
            original_runner = sandbox.grade_snapshot
            def mutate_between_stages(*args, **kwargs):
                code = original_runner(*args, **kwargs)
                (workspace / "candidate.py").write_text("raise SystemExit(7)\n")
                return code
            sandbox.grade_snapshot = mutate_between_stages
            try:
                sandbox.grade_stages(case, workspace, DOCKER_IMAGE, output)
            finally:
                sandbox.grade_snapshot = original_runner
            self.assertEqual(json.loads((output / "grading.json").read_text()),
                             {"verify": 0, "regression": 0, "build": 0})
            proofs = [json.loads((output / (stage + "-receipt.json")).read_text())
                      for stage in ("verify", "regression", "build")]
            self.assertEqual(len({proof["inputs"]["sha256"] for proof in proofs}), 1)
            (workspace / "candidate.py").write_text("raise SystemExit(7)\n")
            self.assertEqual(sandbox.grade(case, workspace, DOCKER_IMAGE, "verify"), 7)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--docker-image")
    selected, remaining = parser.parse_known_args()
    if selected.docker_image:
        DOCKER_IMAGE = subprocess.check_output(["docker", "image", "inspect", selected.docker_image, "--format", "{{.Id}}"], text=True).strip()
    unittest.main(argv=[sys.argv[0]] + remaining)
