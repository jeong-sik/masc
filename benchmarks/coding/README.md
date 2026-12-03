# Coding-outcome eval corpus

Each case is a self-contained coding task a Keeper is asked to finish. The
only pass verdict is deterministic: `verify.sh <workspace-dir>` exits 0.
No grader, score, or string match decides a pass.

## Case layout

```
benchmarks/coding/cases/<case-id>/
  case.json      # id, level, lang, timeout_sec, verify, prompt, description
  workspace/     # copied fresh per run; verify FAILS on this pristine state
  solution/      # reference fix; overlaying it onto workspace turns verify green
  verify.sh      # verify.sh <workspace-dir> — exit 0 iff the task is done
```

`case.json` fields:

| Field | Meaning |
|---|---|
| `id` | Case id; equals the directory name |
| `level` | `L1` single-file bug fix, `L2` small feature, `L3` multi-file change |
| `lang` | Language of the workspace (`python`, `typescript`, `ocaml`, ...) |
| `timeout_sec` | Per-run budget for the Keeper episode; the runner polls until this deadline |
| `verify` | Verify script path relative to the case directory |
| `prompt` | Task message sent to the Keeper; the runner names its relative workspace |
| `description` | One line for reports |
| `test_files` | Complete protected oracle file list, relative to `workspace/`; defaults to `check.sh` |
| `regression` | Optional case-relative PASS_TO_PASS script |
| `build` | Optional case-relative diagnostic build script |

Contracts enforced by `test/test_coding_eval_cases.ml` (no LLM involved):

1. Every `case.json` decodes.
2. `verify.sh` on a pristine workspace copy exits non-zero — the task starts red.
3. Overlaying `solution/` onto the workspace copy makes `verify.sh` exit 0 —
   the task is solvable and the verify script measures the right thing.

A case whose prompt asks the worker to run a check after editing declares
`worker_check` as the interpreter and a protected workspace file, for example
`["bash", "check.sh"]`. The independent grader still produces `passed`.
The report's `acceptance_with_worker_check` also requires a successful worker
Execute in the case workspace on the candidate captured by the grader. A
complete trace can show a skipped check. An unavailable trace, a compound
shell command, or a missing workspace observation leaves the check unreported.
Older rows for cases that require a check have unknown check coverage.
Token and price per accepted episode include the cost of unsuccessful tries.
The ratio is reported when the denominator and the corresponding usage are known.

## Running

The driver builds the server and report executable once before capturing their SHA-256 digests. Set `CODING_EVAL_SKIP_BUILD=1` to use existing executables at `_build/default/bin/main_eio.exe` and `_build/default/test/coding_eval_report_cli.exe`. A relative `DUNE_BUILD_DIR` resolves from the project root and an absolute one is used directly. Each invocation privately copies both executables before capturing their digests and uses those copies through scoring. The live runtime configuration must reproduce its original bytes after removing the exact per-episode assignments written by Keeper creation.

```bash
# Smoke: one case, n=2, one local model
CODING_EVAL_MODELS=ollama:qwen3-coder \
scripts/harness_coding_eval.sh --case-ids l1-calc-add --repeats 2

# Summarize an existing runs.jsonl without executing anything
scripts/dune-local.sh exec test/coding_eval_report_cli.exe -- \
  --cases benchmarks/coding/cases --runs <out-dir>/runs.jsonl --out <out-dir>
```

The live runner currently supports **Docker** Keepers and Docker grading.
Each run captures one private regular-file snapshot and restores every
declared oracle from the canonical corpus. Verify, regression and build each
run against those same captured bytes in a new unprivileged container. Its input mount and root filesystem are
read-only, its writable workspace is private, and its network is disabled.
No operator environment, credentials, runtime state, Docker socket or reference
solution is mounted. Candidate links and unsupported file kinds are refused
before any host-side restoration. Declare all oracle dependencies: the Node
cases protect both `check.sh` and `check.js`.

MicroVM and SSH execution are not selected by this driver. Adding either
backend requires an isolated grader owned by that backend; importing its
candidate code on the host would leave the same boundary gap. A fixed oracle
only measures the behavior its checks cover; it is not proof of arbitrary
candidate correctness.

The runner writes `experiment.json` before starting its server. Its digest
binds source and harness inputs, corpus (including prompt, oracle and reference
solution), effective runtime configuration, server/report binaries, requested
models, memory mode and the captured Docker image ID. The optional acceptance
manifest is included when supplied. The same `--out` can resume only those
unchanged inputs. Changed inputs, old unbound evidence or a foreign receipt
are refused; use a new output directory for a new experiment. Increasing the
repeat count with identical inputs adds new runs to the same experiment.
Runtime aliases hash the complete original provider/model pair. Run IDs hash
provider, model, case, repeat index, experiment digest and memory mode; names
that differ only in punctuation remain independent. A resumed receipt must
match every original identity field with the correct JSON type.

For a memory case the isolated Keeper imports the stale ordinary snapshot before
its first boot. The fixture uses the production Memory OS fact constructor and
codec. A filtered run imports the replacement computed with that same codec.
The task asks the Keeper to retrieve previous memory about the setting and
compare it with the live file. The runner checks the admitted turn's recall
block or actual current-memory search response. A digest, tool name, failed
read, or opaque blob reference cannot establish exposure. Source-bound
verification also requires an observed change for the declared source and a
new claim bound to the current file digest.

At startup the server synchronizes managed prompts and tool definitions from its
binary. `effective-managed-assets.json` records the on-disk asset hashes after
that synchronization, any differences from the requested source configuration,
and the experiment digest. The driver checks it during admission, grading,
reporting and resume.

Each run has an `evidence.json`, an `experiment_digest`, a `memory_mode` and
per-stage grading receipts containing the captured input hashes, image ID,
isolation declaration and exit code. The runner rebuilds `runs.jsonl` from
these experiment-bound receipts before reporting. The report separates
provider/model/memory-mode/experiment cohorts, then summarizes each case
through `Eval_harness.summarize_runs` (pass@k without replacement,
`min_runs_met` n>=5) into `REPORT.md` and `report.json`. Missing cost remains
unknown for both total cost and cost per solved task; known partial cost and
coverage are reported separately, and failed-run spending remains included.
Each cohort reports measured Keeper input and output tokens per solved episode.
The denominator counts successful coding episodes under the case oracle,
including the regression check when the case declares one. The numerator
includes failed episodes. A missing
measurement or zero solves leaves the ratio unknown. The run's dedicated
manual Keeper must have settled its admitted operation and committed a single
turn with accounted usage. Its tokens can be known even if the provider
omits the price or reports a cumulative price whose earlier value is missing.
An explicit null usage scope requires null token and USD fields. Earlier
receipts without a usage scope form their own `unscoped_keeper_snapshot`
cohorts. Their reported prices are preserved in `unscoped_snapshot_prices`.
The suite's episode cost and cost-per-solve metrics exclude those prices and
remain unknown wherever an episode lacks scoped spending. External system
calls are outside the Keeper measurement.
Quality, cost and confidence intervals are calculated per cohort. Provider/model
labels identify the configured request; they do not attest which provider a
failover actually selected.

Within each cohort, `acceptance_with_worker_check` counts episodes that passed
artifact grading and any check the case asked the worker to run after its edit.
Both reports show elapsed milliseconds, Keeper input and output tokens, and USD
per accepted episode. Each numerator includes every recorded attempt. Zero
accepted episodes or unknown check outcomes leave all four ratios unknown.
Missing token or price coverage leaves the corresponding ratio unknown.

`total_episode_ms` sums individual durations, including overlapping attempts.
The driver measures elapsed time on a monotonic clock from before memory
seeding and Keeper registration through grading and the stop request. The same
clock governs the case polling deadline. The driver records wall-clock timestamps
separately. Earlier receipts used the system clock. If it moved backwards,
the report retains the episode's grading, token and cost evidence and counts its
elapsed time as unknown. In that cohort `total_episode_ms` and time per accepted
episode are null. `known_episode_ms` and `unmeasured_duration_episodes` show
the available subtotal and the number of missing measurements.
Server startup, gaps between runs, and interrupted attempts without a receipt
are outside this sum.

Focused boundary probes, without a model or MASC build:

```bash
python3 scripts/tests/test_coding_eval_boundary.py
# Also exercise the actual grader with an already installed bash/Python image:
python3 scripts/tests/test_coding_eval_boundary.py --docker-image python:3.12-slim
```

`runs.jsonl` contains the coding report's measured fields. It does not create
Task, provider-attempt or independent-verdict IDs, and a model name is
not an artifact revision. The report reader consumes the same row producer as
the harness. These coding results alone cannot qualify the reliable-change G1
acceptance contract. The optional `--manifest` checker invocation does not fill
the missing joins; G1 needs observations from the actual runtime and verifier
producers. `--execution-mode matrix` does not supply controlled provider
responses or turn a live coding episode into a G1 matrix fixture.

The row's `operation_id` is copied from the actual `masc_keeper_msg` admission
response saved in `runs/<run-id>/msg-submit.json`. It identifies the same
durable chat operation the harness polls. It remains attached when later
verification fails or the episode times out; it is null when no accepted
identity was observed. The report validates it with the runtime's canonical
operation-ID type. This observation does not claim a Task or verification ID.

Every status response must explicitly identify that admitted operation before
its state can settle the episode. A foreign, absent or malformed identity is
recorded as a transport error, with the original normalized MCP envelope retained in
`runs/<run-id>/operation-invalid.json`. Prepared artifacts are still graded for
diagnostics, but a contradictory response cannot qualify the episode as passed.

An episode whose Keeper setup fails before workspace preparation still records
its failure. Verification runs only against a workspace prepared by that
episode, including timed-out episodes; a directory left by an interrupted
earlier run is not graded after a new admission failure.
