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

A case must meet these conditions:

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

**Isolated server ports:** Never bind production ports `8935` (HTTP) or `8938` (HTTPS) when launching an isolated benchmark or campaign server. Pick an isolated port `>= 9400`.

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
Each `service:model`, such as `glm-coding:glm-5.4`, gets an order of its own in
the copied `config/runtime.toml`. `masc models connect` writes it, and connects
a service the copy has no account of by the key variable, the login or the local
server it finds on this computer. The run stops when it finds none. The step
states no effort, so the model thinks as much as its service has it by default.
A model that masc's catalog does not describe is taken to read 32,768 tokens and
to use tools. Run IDs hash
service, model, case, repeat index, experiment digest and memory mode; names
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

When the driver attempts to start a dedicated Keeper, it also takes
responsibility for requesting shutdown. Both the normal episode path and the
exit handler use the authenticated operator session and bind the request to
the invocation's workspace paths. On early failure the
exit handler requests shutdown before removing the session headers and
stopping the isolated server. A matching response is saved under
`live-*/keeper-shutdown/<keeper>.json`. It records the server's acceptance of
the shutdown request or an already absent Keeper. The server's durable
shutdown operation handles final cleanup.

Each run has an `evidence.json`, an `experiment_digest`, a `memory_mode` and
per-stage grading receipts containing the captured input hashes, image ID,
isolation declaration and exit code. The runner rebuilds `runs.jsonl` from
these experiment-bound receipts before reporting. The report separates
provider/model/memory-mode/experiment cohorts, then summarizes each case
through `Eval_harness.summarize_runs` (pass@k without replacement,
`min_runs_met` n>=5) into `REPORT.md` and `report.json`. Each case reports
`passed_runs` out of `runs` and the observed `run_pass_rate` alongside the
requested `k` and `pass_at_k`. One pass in five runs gives a run pass rate
of 20% and a 60% chance of including that pass in a sample of three. If
a case has fewer than `k` runs, its `pass_at_k` is null. The report still
shows the observed results for those runs. Missing cost remains
unknown for both total cost and cost per solved task; known partial cost and
coverage are reported separately, and failed-run spending remains included.
Each cohort reports measured Keeper input and output tokens per solved episode.
The denominator counts successful coding episodes under the case oracle,
including the regression check when the case declares one. The numerator
includes failed episodes. A missing
measurement or zero solves leaves the ratio unknown. For whole-episode usage, the run's dedicated
manual Keeper must have settled its admitted operation and committed a single
turn with accounted usage. Its tokens can be known even if the provider
omits the price or reports a cumulative price whose earlier value is missing.
An explicit null usage scope requires null token and USD fields. Earlier
receipts without a usage scope form their own `unscoped_keeper_snapshot`
cohorts. Their reported prices are preserved in `unscoped_snapshot_prices`.

An episode with incomplete usage can carry `observed_response_usage`. It counts
completed Agent Core responses whose per-request ledger rows name the admitted
operation and Keeper. A repeated reading of the same routing attempt and
response ordinal contributes once. The corpus report includes these tokens
in `known_input_tokens` and `known_output_tokens`. Its `partial_episodes`,
`partial_responses`, `partial_input_tokens` and `partial_output_tokens` show
how much came from incomplete episodes. A missing operation binding leaves
the partial measurement unknown.

The suite's episode cost and cost-per-solve metrics exclude those prices and
remain unknown wherever an episode lacks scoped spending. External system
calls are outside the Keeper measurement.
Quality, cost and confidence intervals are calculated per cohort. Provider/model
labels identify the configured request; they do not attest which provider
actually answered.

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

## SWE-bench Verified

The same driver accepts issues from a pinned revision of the public Verified
test split. Preparation reads the issue number, repository, base commit and
problem statement. The dataset viewer must attest the exact revision and
return complete worker fields. When it cannot, the preparation host opens a
Hugging Face Hub snapshot of the exact commit as a local dataset. The same
snapshot loader supplies the grading data and checks the test split. The grader's
reference patches, hints and test lists stay out of the prepared case.

For one reproducible example, set `study` to an absolute experiment directory.
The first command only prepares input. The example gives the Keeper 1,800
seconds to solve the issue from the time MASC acknowledges submission with
an operation ID. Total episode duration also includes Keeper setup and checkout.

```bash
revision=78f471bf655a3137b2e8a75af1501690ec009ec3
instance=astropy__astropy-12907
python3 scripts/harness/lib/coding_eval_swebench.py prepare \
  --revision "$revision" --row 0 --timeout-sec 1800 --cases "${study:?}/cases"
```

On an execution host, set `arm` to the desired `service:model`.
The driver rechecks the prepared input against the dataset, freezes the
selection, and fetches only the specified base commit into a fresh worktree.
The Docker Keeper receives the issue through the normal `masc_keeper_msg`
path. Its guest has networking disabled. It submits its staged Git diff to
`prediction.patch` in its private playground. The benchmark profile disables
native tools, attached tools, skills, web search, fetch and browser tools.

```bash
scripts/harness_coding_eval.sh --benchmark swebench-verified \
  --cases "$study/cases" --case-ids "$instance" --models "${arm:?}" \
  --repeats 1 --out "$study/run"
```

Each dispatched message retains its exact tool arguments. Episodes record
available admission, settlement and usage, including failed attempts. Every
planned instance has a prediction line. Successful patches, empty files,
unavailable files and failed episodes have separate submission counts. A run
directory left without a final receipt stops automatic redispatch, so its
original admission can be inspected. `swebench-predictions/index.json` is
published after every planned episode has a receipt and identifies a separate
JSONL and SHA-256 for each model and repeat. To regenerate the export from
retained receipts, run `python3 scripts/harness/lib/coding_eval_swebench.py
export --out "$study/run"`. This command only reads and writes artifacts.

### Grading and cost per resolved issue

Transfer the predictions directory, including each cohort's evidence digest
file, to a separate Linux grading host with
Docker, Hugging Face `datasets` and the dependencies of the official SWE-bench
grader. Set `pred` to the transferred directory, `grader` to an upstream Git
checkout containing commit `02e7a74ffd0b707aab73d203fe87bdc7c76afc8e` and
`grade` to a private output directory for this cohort. The example selects
the first model/repeat in the index. For an earlier export that lacks the
evidence digest files, rerun the file-only export from the original experiment
before transferring the directory.

```bash
file=$(jq -er '.cohorts[0].file' "${pred:?}/index.json")
python3 scripts/harness/lib/coding_eval_swebench_grade.py grade \
  --predictions "$pred/$file" --grader-checkout "${grader:?}" --out "${grade:?}" --max-workers 1
```

The command verifies the predictions, selects all planned instances from the
pinned dataset revision and runs the upstream evaluator from an archive of the
specified commit. Each attempt receives a fresh grading cache. A completed
retry reuses the published bundle. Private reference tests and full grading
logs stay on the grading host. The portable `bundle/` contains the upstream
`results.json` and a `grade.json` receipt identifying the grader, selected data,
predictions, ordered Keeper episode receipts and result digests. [Official report format](https://github.com/SWE-bench/SWE-bench/blob/02e7a74ffd0b707aab73d203fe87bdc7c76afc8e/swebench/harness/reporting.py)

Return those two files to the original experiment host. Set `bundle` to their
directory and run the file-only report.

```bash
python3 scripts/harness/lib/coding_eval_swebench_grade.py report \
  --out "$study/run" --grade "${bundle:?}"
```

The report verifies the original Keeper receipts and their prediction bytes.
It records a digest of the ordered episode IDs, statuses and measurements.
Its resolution rate uses every selected issue, including empty patches and
grading errors. For elapsed milliseconds, scoped Keeper input/output tokens and
USD, it sums all attempts and divides by the number the official grader
resolved. Each measure includes its known subtotal and measured-episode count.
For input and output tokens, `partial_subtotal` shows the part supplied by
completed responses from episodes with incomplete usage, when one was observed.
Partial coverage leaves its total and per-resolved value unknown. Zero solves
also leaves per-resolved values unknown. Elapsed time sums Keeper episode
durations. Grader compute and calls outside the Keeper episode have separate
costs. A one-instance result applies to that instance. [Evaluation guide](https://www.swebench.com/SWE-bench/guides/evaluation/)

The fixture suite exercises preparation, a two-commit checkout, a simulated
Keeper success and admission failure, patch capture and export through
`python3 scripts/tests/test_coding_eval_swebench.py`. It needs Python, Git,
Bash and jq.
