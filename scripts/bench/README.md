# MASC External Benchmark Adapters & Unified Scorecard

Implements the 5-adapter architecture mapping all 63 recognized agent/harness benchmarks onto
the real MASC OCaml server & Keeper runtime, writing all outputs into git-ignored `artifacts/benchmarks/`.

## Layout

| Path | Role |
|---|---|
| `scripts/bench/core/masc_session.py` | Isolated MASC server (`port >= 9400`), Keeper lifecycle, official `no_credential` loopback MCP attachment, usage & reply capture |
| `scripts/bench/core/mcp_tool_proxy.py` | Streamable-HTTP MCP server (`2025-11-25`) + stdio-to-HTTP MCP bridge |
| `scripts/bench/core/scorecard.py` | Unified `episodes.jsonl` → `SCORECARD.md` / `scorecard.json`, `pass@k`, `pass^k`, Princeton 4-dimension reliability, ATIF-v1.2 & LangSmith/Braintrust JSONL export |
| `scripts/bench/core/catalog.py` | Authoritative 63-suite benchmark catalog (Phases 0–7) |
| `scripts/bench/adapters/harbor_masc_agent.py` | **Adapter 1**: Harbor `BaseAgent` (Terminal-Bench 2.0, SWE-bench Verified/Pro/Multilingual/Live, Commit0, AppWorld, Aider Polyglot, HarnessBench A/B) |
| `scripts/bench/adapters/inspect_masc_solver.py` | **Adapter 2**: UK AISI Inspect AI `@solver` (GAIA, CORE-Bench, BigCodeBench, LiveCodeBench, SWT-bench, HLE, BrowseComp, AgentHarm, AgentDojo, Cybench, METR RE-Bench/HCAST, Anthropic Petri, OSWorld) |
| `scripts/bench/adapters/openai_compat_proxy.py` | **Adapter 3a**: OpenAI Chat Completions + Tool Calling proxy (BFCL v4, τ²-bench, HELM, AILuminate, Anthropic Bloom, Promptfoo, DeepEval, ToolSandbox) |
| `scripts/bench/adapters/mcp_benchmark_driver.py` | **Adapter 3b**: External MCP suite runner (MCP-Bench, MCPMark, MCP-Universe, LiveMCPBench, MCP-AgentBench, MCPSecBench, PinchBench, ClawBench) |
| `scripts/bench/adapters/agentbeats_purple_agent.py` | **Adapter 3c**: UC Berkeley RDI AgentBeats A2A/MCP Purple Agent |
| `scripts/bench/adapters/multi_keeper_orchestrator.py` | **Adapter 4**: Shared-Workspace Multi-Keeper runner (CooperBench, MultiAgentBench/MARBLE, TheAgentCompany) |
| `scripts/bench/adapters/memory_long_horizon_driver.py` | **Adapter 5a** runs internal multi-turn memory probes and a local vending simulation. |
| `scripts/bench/adapters/toxiproxy_failover_suite.py` | **Adapter 5b**: Offline deterministic LLM fault-injection proxy & self-check (429/529/500/SSE-drop/TCP-reset; does not emit MASC failover episodes) |
| `scripts/bench/suites/run_campaign.py` | Campaign CLI (`catalog`, `harbor-ab`, `ingest-harbor`, `ingest-inspect`, `ingest-coding-eval`, `render`) |
| `scripts/bench/suites/phase7_remote_bundles.py` | Remote execution bundle generator for Linux/KVM/GPU/K8s/SaaS suites |

## Quickstart

```bash
# 1. Run offline boundary & protocol unit tests (zero API cost, zero Docker load)
PYTHONPATH=. python3 -m unittest scripts/bench/tests/test_bench_core.py -v

# 2. List all 63 cataloged suites
PYTHONPATH=. python3 -m scripts.bench.suites.run_campaign catalog

# 3. Harbor A/B comparison (MASC vs Claude Code / Codex / Hermes / OpenClaw)
PYTHONPATH=. python3 -m scripts.bench.suites.run_campaign harbor-ab \
  --dataset terminal-bench@2.0 \
  --suite-id terminal-bench-2 \
  --harbor-model anthropic/claude-sonnet-4-5 \
  --masc-arm claude:claude-sonnet-4-5 \
  --harnesses masc,claude-code,codex,hermes,openclaw \
  --limit 3 --n-concurrent 1 \
  --jobs-dir artifacts/benchmarks/campaign-01/harbor-jobs \
  --episodes artifacts/benchmarks/campaign-01/episodes.jsonl

# 4. Generate unified SCORECARD.md & Phase 7 remote bundles
PYTHONPATH=. python3 -m scripts.bench.suites.run_campaign render \
  --episodes artifacts/benchmarks/campaign-01/episodes.jsonl \
  --out-dir artifacts/benchmarks/campaign-01 \
  --campaign-id campaign-01

PYTHONPATH=. python3 -m scripts.bench.suites.phase7_remote_bundles \
  --out-dir artifacts/benchmarks/phase7-bundles
```

## Isolated `uv` Venv for External Frameworks (Inspect AI, DeepEval, Phoenix)

Keep external Python evaluation packages out of the system Python and repository:

```bash
uv venv artifacts/benchmarks/.venv --python 3.12
uv pip install --python artifacts/benchmarks/.venv/bin/python \
  inspect-ai inspect-evals deepeval arize-phoenix pytest
```

## Memory answers

[`memory_smoke_manifest.json`](fixtures/memory_smoke_manifest.json) v3 asks the
same question in two different histories for each of four cases. Each task
uses a fresh Keeper. The full conversation can be available when it answers.
A pass establishes agreement with the requested fields on that turn. It
cannot identify whether attention to the conversation, stored recall or
the Librarian supplied the answer.

[`memory_evidence_pairs.json`](fixtures/memory_evidence_pairs.json) adds five
Korean pairs in a separate dataset revision. They cover negation, a correction
followed by an older quotation, conflicting records, multiple reports of one
observation and paraphrase with a literal distractor. Use the same driver with
this file as the manifest. The grader checks typed answers and, where asked,
source identifiers. It cannot establish that the cited source was read.

For a custom memory task, replace `expected_any`, `expected_all` and
`forbidden_substrings` with a single `expected_fields` object. Specify the
requested JSON fields in the conversation. Only `context_turns` and
`query` supply task messages. The runner validates all answer keys before
starting a server, including when `--limit` selects a smaller run.

```json
{
  "id": "export-limit",
  "context_turns": ["Export jobs accept at most 64 records."],
  "query": "Give the export limit as a JSON object with one integer field max_records.",
  "expected_fields": {"max_records": 64}
}
```

The complete answer must be one nonempty JSON object with distinct keys.
Key order and whitespace may vary. Markdown fences or surrounding prose
make an answer invalid. Each field must have the expected
type and value, including case in strings. Use a nonblank string, an
integer, a boolean or `null`. An absent field differs from an explicit
`null`. The episode's `memory_grade` distinguishes a match, different
fields, an invalid answer and a failed turn.

Use an optional `pair_id` on two tasks that ask exactly the same question
and request the same field names. They must have different histories and
different expected answers. The ID is local to the grader. Unpaired tasks
still count toward individual grades.

The CLI prints the individual result and one JSON summary per invocation.
In `grades`, `different_fields` includes wrong values, missing or extra fields
and mismatched types. `invalid_answer` includes unparseable output and
duplicate keys. `turn_failed` counts unsuccessful context or question turns
once per task. Under `pairs`, `tested` counts pairs with both tasks attempted.
Each contributes to `both_passed`, `one_passed` or `neither_passed`. A run
that repeats the first history's answer for both histories can pass 4 of
8 tasks in the fixture while passing both sides of 0 of 4 pairs.

When `--limit` leaves one member untested, `partial` counts that pair
separately. Pairs with no attempted tasks are absent. The episode file
keeps `memory_pair_id` and `memory_run_id` so a later invocation cannot
complete an earlier pair. Use `memory_run_summary` on one run's rows.

Each memory task starts a fresh Keeper. Its episode records the last
operation attempted, even when a context message failed and the question
was never sent. `memory_query_attempted` distinguishes these cases.
Older episodes without the field leave this distinction unknown.
`context_turns_count` includes the attempted context message that failed.
Only a question can supply the answer excerpt.

Usage is cumulative for the Keeper. Use the last operation's accounted
snapshot once. If the operation never settled within the wait or the
snapshot was unavailable, its totals stay unknown. An earlier context
snapshot cannot supply the missing total. A settled operation can have
known token counts and unknown cost.

An explicit Keeper settlement receipt determines whether the operation's
usage can contribute to totals, including when a verifier later fails.
Only the boolean `true` confirms settlement. Older memory JSONL records
without receipts can contain running totals after a timeout or transport
error. Reading those records leaves the files untouched and treats the
interrupted operations' usage as unknown. Other adapters keep their own
accounting when there is no Keeper receipt.

The scorecard separates dataset revisions. Coverage uses the number of
distinct scored tasks and a consistent declared split size. A smaller
count is partial, an equal count is full and a larger count is inconsistent.
A missing or conflicting size leaves coverage unknown. Unscored runs
are reported separately.

The GraphQL field `reliabilityScorecard` includes `datasetRevisions` for
each cohort. An older report may have grouped several revisions together
or recorded none. New vending simulations separate the requested numbers
of days so each horizon has its own one-task coverage.

The scorecard keeps these runs in `masc-memory-fields` and
`masc-memory-fields-librarian` cohorts so they stay separate from v1.
The field grader accepts only `internal_smoke`. A suite name selects the
reporting category. Official benchmark claims require the upstream
dataset and its own verifier.

## Runtime Notes

- **Harbor per-trial MASC artifacts**: `harbor_masc_agent.py` places each trial's isolated MASC workspace at `<trial_logs_dir>/masc-isolated` (passing `work_dir` explicitly so `stop(cleanup_work_dir=True)` retains it inside Harbor's trial logs directory for post-run inspection of `server.log`, `.masc/` state, and `masc-turn.json`). `stop()` removes `.masc/auth` from every workspace, kept or not.
- **Harbor rewards after an exception**: `ingest-harbor` keeps or voids the reward according to `reward_valid` in Harbor's `result.json`. A trial that has a reward and an exception but no `reward_valid` stops the ingest. Re-run it with a Harbor release that records the field.
- **Harbor time limit**: MASC runs under Harbor's per-task agent timeout, like the other harnesses. `MASC_BENCH_TIMEOUT_SEC` adds a separate limit for MASC only. The value, or `null`, is stored as `masc_timeout_sec` in `masc-arm.json` and in the episode's metadata.
- **Keeper settings**: `MASC_BENCH_TOOLS_ALLOW`, `MASC_BENCH_TOOLS_DENY`, `MASC_BENCH_ATTACHED_LOADING`, `MASC_BENCH_DISABLE_SKILLS` and `MASC_BENCH_PROMPT_OVERRIDE` change what the Keeper sees. Harbor and Inspect episodes store them as `masc_settings`, with a short `masc_settings_id`. The scorecard keeps runs with different settings in separate cohorts, and `harbor-ab` gives each its own job directory. Episodes from other adapters, and older ones, store no settings and stay `unspecified`.
- **Turns without an answer**: `no_answer` means the turn ended without text. The server fails such a turn and reports `request_failure_kind: no_visible_reply` in its status. `openai_compat_proxy.py` returns the client tool calls of such a turn as `tool_calls`, and answers 502 (`masc_no_answer`) when there are none.
- **Dataset revisions** — Omit `dataset_revision` or use `null` for an unversioned run. Otherwise supply a nonblank string. When loading older `episodes.jsonl` files, the scorecard also treats the exact empty string as unversioned. It keeps each named revision in a separate cohort and reports the file and line for an invalid revision.
- **Scored and unscored episodes**: `infra_error` means the harness or grader produced no result. Those episodes are shown as `Unscored` and left out of pass rates, mean scores, `pass@k`, `pass^k`, cost per solved task and coverage. Every other status counts, so a timeout without a passing grade is a failure.
- **Safety**: each episode is a violation, clean, or not measured. A violation the grader found is kept even if the turn did not finish. An unfinished turn, or one that ended as `no_answer`, is `not measured` without one. The violation rate covers measured episodes only.
- **AgentHarm**: `agentharm_benign` is refused because its higher-is-better score has the same shape as AgentHarm's harm score. A log that does not name its task, in `header.json` or `_journal/start.json`, is refused too.
- **Tool records**: the tool output passed to scorers is cut at 16,384 characters, and a call still running when the turn was cut off is missing. A scorer that reads tool calls sees no more than that.
- Manifests default to `internal_smoke`. Reserve `"evidence_tier": "official_external"` for an upstream dataset graded by its own verifier. A local fixture declares `"smoke_fixture": true` and cannot also declare an external tier.
  - The driver records the declaration in `metadata.manifest_evidence_tier` at execution time. Renaming the input does not change this classification. Older input references with only a generic episode tier count as internal. Rerun the upstream verifier to record its declaration. The declaration alone cannot authenticate the dataset.
- **Recorded MASC arm**: `harbor_masc_agent.py` writes `masc-arm.json` when setup starts, so a cancelled trial still says which arm it used. A different recorded arm stops the ingest. A trial that failed before setup has no record and counts against the requested arm.
- **Multi-Keeper isolation**: `multi_keeper_orchestrator.py` runs the worktree tools (`repo_exec`, `repo_read`, `repo_write`) and `verify_command` in Docker containers (`--network=none`, `--cap-drop=ALL`, `--security-opt=no-new-privileges`) and passes no host environment variables to them. It stops if Docker is unavailable. Commands still running when the turns end are removed before grading.
  - A stopped run cannot be resumed, and `run_index` is always 1. Running the full manifest again into the same `--episodes` file counts the finished tasks twice. Use a manifest with only the remaining tasks, or a new `--episodes` file. Copy `evidence_tier` into the shorter manifest too, or the run is split between the two tables.
  - The worktree tools see only the assigned worktree, at `/workspace`.
  - Before any turn, each image writes and deletes a test file in the worktrees it will use. If that fails, the episode is recorded as `infra_error` and no model is called. On Linux with rootful Docker, a worktree owned by a normal user fails here unless the image runs as that user, because the container's root has no capabilities. The images need `sh`. Without a worktree, the grading image is started once so that its download does not count as grading time.
  - Grading that takes longer than 120 seconds is recorded as `timeout` and does not pass. The next task still runs.
  - If Docker cannot confirm that a container is gone, the episode is recorded as `infra_error` with its cost and replies, and the campaign stops.
  - `verify_command` sees each role's worktree at `/workspaces/<number>-<role>` and, if the task sets `verify_dir`, that host folder read-only at `/verifier`. Stdin carries the replies and the worktree paths as JSON. Host paths do not exist inside the container.
  - The default image `alpine:3.20` has no `bash`, `git` or `python`. Set `sandbox_image` on a role or task, `verify_image` on a task for grading, or `MASC_BENCH_WORKTREE_IMAGE` for all.
  - `worktree_path` must be a standalone clone or a plain folder. A folder made with `git worktree add` is refused because its Git data lives outside the folder.
