# Tool Execution Rocq Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** MASC의 응답 admission, 병렬 Tool 계획, owned-job 비동기 판정을 Rocq에서 추출한 실제 실행 결정기로 대체하고, dangling ToolUse와 무제한 동시 실행 가능성을 줄인다.

**Architecture:** 순수 결정은 Rocq suite가 소유하고 기존 OCaml 모듈은 total adapter와 효과 실행을 담당한다. 응답은 `stage_collect`에서 좁히고, 병렬 실행은 추출 DAG와 `Eio.Fiber.List.map ?max_fibers`를 사용하며, owned-job은 기존 durable journal 위에서 추출 상태 판정만 사용한다.

**Tech Stack:** Rocq/Coq 8.20.1, OCaml 5.5.2, Eio, Dune, Alcotest, 기존 `proofs/verify.sh` pinned Docker verifier.

**Spec:** `docs/superpowers/specs/2026-12-17-tool-execution-rocq-design.md`

## Global Constraints

- 제품이 사용하지 않는 증명 전용 모형을 완료로 간주하지 않는다.
- `Obj.magic`, 새 axiom, `admit`, 새 dependency, 전역 magic-number concurrency cap을 추가하지 않는다.
- `planned_index`, `batch_index`, `batch_size`, execution mode, journal wire schema와 raw trace 계약을 보존한다.
- non-executable ToolUse에 fake ToolResult를 만들지 않는다.
- `Resource_scoped.prepare`의 eager 의미와 Keeper Gate 권한 모델은 이번 스택에서 바꾸지 않는다.
- 미선언 Tool은 legacy unbounded이며, 모든 Tool이 bounded라고 보고하지 않는다.
- 로컬 full Dune build와 CI watch/poll은 하지 않는다. 짧은 대상 테스트와 pinned Rocq verifier만 실행한다.
- 사용자가 `go pr`로 승인했으므로 Task별 commit과 `gh stack` PR 생성까지 수행한다. merge와 main 통합은 별도 승인 절차를 따른다.
- 기준 브랜치는 `54c88c07b29`이며 작성 시 `origin/main`보다 11 commits behind다.

## Review Focus

- **기존 의도적 terminal ToolUse 보존 계약:** 새 계약에서는 raw trace와 no-effect recovery는 유지하되 canonical content와 다음 요청에는 ToolUse가 없어야 한다. Task 1 Step 1/6에서 기존 fixture를 migration하고 후속 직렬화를 검사한다.
- **같은 container의 다른 exit code:** `Exited(id, 0) -> Exited(id, 1)`은 거부하고 exact self-transition만 허용해야 한다. Task 3 Step 1/4에서 고정한다.
- **`max_concurrency=1`과 predecessor 대기:** 뒤 node가 앞 node를 가로질러 실행하거나 deadlock이 생기면 안 된다. Task 2 Step 1/7에서 최대 동시 effect와 완료 순서를 검사한다.
- **미선언 Tool과 mixed limits:** 선언값은 최소 한계를 적용하되 전부 미선언이면 기존 호출 형태를 유지해야 한다. Task 2 Step 1/6에서 `None`, mixed, invalid 0/-1을 검사한다.
- **Deferred readiness와 continuation의 차이:** ready가 success를 뜻하면 안 되며, false readiness는 receipt-wait를 resolve하지 않아야 한다. Task 3 Step 2/5에서 cross-suite 정리와 Read_result 테스트로 고정한다.

---

### Task 1: Stop-aware Response Admission

**Files:**
- Modify: `proofs/tool_dispatch/ToolDispatchLaws.v`
- Modify: `proofs/tool_dispatch/Extract.v`
- Modify: `proofs/tool_dispatch/Assumptions.v`
- Modify: `proofs/suites.tsv:13`
- Modify: `lib/tool_dispatch_laws/tool_dispatch_laws.ml{,i}` (only via `proofs/verify.sh --bless`)
- Modify: `packages/agent_core/lib/llm_provider/dune`
- Modify: `packages/agent_core/lib/llm_provider/stop_reason_wire.ml{,i}`
- Modify: `packages/agent_core/lib/agent/agent_tools.ml{,i}:258-327`
- Modify: `packages/agent_core/lib/pipeline/pipeline.ml:382-420`
- Test: `test/tool_dispatch_laws/test_tool_dispatch_laws.ml`
- Test: `packages/agent_core/test/test_agent_tools_index.ml`
- Test: `packages/agent_core/test/test_pipeline.ml:4757-4990`
- Test: `packages/agent_core/test/test_execution_projection.ml`

**Interfaces:**
- Consumes: existing `Types.stop_reason`, `Agent_tools.admit_tool_use_names`, `Types.retain_response_content`, `Backend_openai_serialize`.
- Produces:
  - Rocq `response_stop_class`, `all_response_stop_classes`, `tool_execution_admitted : response_stop_class -> bool`.
  - `Stop_reason_wire.tool_execution_admitted : Types.stop_reason -> bool`.
  - `Agent_tools.admit_tool_use_names : stop_reason:Types.stop_reason -> unreadable_tool_uses:Types.unreadable_tool_use list -> tool_index -> Types.content_block list -> tool_use_admission`.
  - Non-`StopToolUse` admission retains only non-Tool content and exact original indices; `rejected_names=[]`, empty source map and empty effective unreadable inventory.

- [ ] **Step 1: Write the failing contract-migration tests**

Add direct admission tests for every `Types.stop_reason`: only `StopToolUse` retains a registered ToolUse; all other constructors retain text but no ToolUse, no unreadable and no synthetic rejected name. Include `Unknown "x"` and injected `EndTurn`.

Extend `test_terminal_stop_reason_owns_tool_content` expectations so accepted terminal responses keep their id/model/usage/stop reason and raw trace but `admitted_content` excludes every ToolUse. Add a replay-bearing response with `[Text; ToolUse; ReasoningDetails]` and assert `Types.retain_response_content` remaps exact source indices. Add a history/next-request test asserting `Backend_openai_serialize` emits no result-less `tool_calls`, while `StopToolUse` remains executable.

Expected current failure: terminal `admitted_response.content` still contains `must_not_execute`, and the next request contains an unmatched ToolUse.

- [ ] **Step 2: Run the focused tests to verify the new assertions fail**

Run:

```sh
dune exec packages/agent_core/test/test_agent_tools_index.exe
dune exec packages/agent_core/test/test_pipeline.exe
dune exec packages/agent_core/test/test_execution_projection.exe
```

Expected: FAIL on the new non-executable ToolUse/history assertions. Do not rewrite these assertions to the old behavior.

- [ ] **Step 3: Add the extracted stop decision and proofs**

In `ToolDispatchLaws.v`, define a closed `response_stop_class` covering all current `Types.stop_reason` constructors, with one payload-free `Unknown_stop`. Define `tool_execution_admitted` with true only for `Stop_tool_use`, plus exhaustive enumeration and `Print Assumptions` proofs for the true-iff-StopToolUse partition and every other class being false. Extract the class, enumeration and predicate; increase the registry theorem count by the exact number of new `Print Assumptions` lines.

Add exhaustive Alcotest rows for the extracted enumeration. Add `masc.tool_dispatch_laws` to `llm_provider` libraries and implement `Stop_reason_wire.tool_execution_admitted` through a total adapter to the extracted predicate.

- [ ] **Step 4: Verify and bless the extraction**

Run:

```sh
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --bless
bash proofs/verify.sh --with-tests
dune exec test/tool_dispatch_laws/test_tool_dispatch_laws.exe
```

Expected: all proofs are `Closed under the global context`; committed extraction is byte-identical; OCaml extraction compiles warning-free; exhaustive tests PASS.

- [ ] **Step 5: Connect stop admission at the existing canonical boundary**

Change `.mli` before `.ml`. Make `~stop_reason` required in `admit_tool_use_names`. If `Stop_reason_wire.tool_execution_admitted` is false, filter `ToolUse` while retaining every other block with its original index; return empty source inventory and no rejected names. Treat effective unreadable calls as empty in `stage_collect` so they cannot create refusal notes. If true, preserve current name recovery and unreadable ordinal behavior.

Pass `response.stop_reason` from `stage_collect`. Keep `trace_assistant_blocks` before admission and continue using `Types.retain_response_content` for both replay witnesses. Update comments that previously required terminal ToolUse retention.

- [ ] **Step 6: Migrate intentional legacy tests and verify behavior**

Update `test_terminal_stop_reason_owns_tool_content` and related response/checkpoint fixtures to expect no canonical ToolUse for non-executable stops while retaining no-effect, raw identity, recovery and no-redispatch assertions. Run the Task 1 focused tests again.

Expected: PASS for all Task 1 tests; raw response identity and terminal recovery remain intact; no result-less ToolUse reaches the next request.

- [ ] **Step 7: Review the Task 1 diff and evidence**

Run `git diff --check` and inspect only Task 1 files. Confirm no parser-local divergent filter was introduced and no durable schema changed. Record the exact theorem count and commands actually run; do not commit.

### Task 2: Extracted Batch Planner and Declared Concurrency Limits

**Files:**
- Create: `proofs/tool_batch/ToolBatchLaws.v`
- Create: `proofs/tool_batch/Composition.v`
- Create: `proofs/tool_batch/Extract.v`
- Create: `proofs/tool_batch/Assumptions.v`
- Create: `lib/tool_batch_laws/dune`
- Create: `lib/tool_batch_laws/tool_batch_laws.ml{,i}` (only via verifier)
- Create: `test/tool_batch_laws/dune`
- Create: `test/tool_batch_laws/test_tool_batch_laws.ml`
- Modify: `proofs/suites.tsv`
- Modify: `packages/agent_core/lib/dune`
- Modify: `packages/agent_core/lib/agent/agent_tool_batch_plan.ml`
- Modify: `packages/agent_core/lib/base/tool.ml{,i}`
- Modify: `packages/agent_core/lib/agent/agent_tools.ml:1537-1591`
- Test: `packages/agent_core/test/test_resource_scoped_execution.ml`
- Test: `packages/agent_core/test/test_tool_execution.ml`

**Interfaces:**
- Consumes: Task 1 `Tool_dispatch_laws.tool_execution_admitted`, existing `Tool_contract.execution_mode`, `Resource_scope.conflicts`, `completion`, `scheduled_tool_use`.
- Produces:
  - `masc.tool_batch_laws` with extracted plan types and `create`, `scoped_group`, `execution_batches`, `effective_limit`.
  - Existing `Agent_tool_batch_plan.create` signature remains unchanged.
  - `Tool.max_concurrency : Tool.t -> int option`; descriptor constructors accept optional `?max_concurrency:int` and reject non-positive values.
  - `Agent_tools` applies `?max_fibers` without changing plan coordinates.

- [ ] **Step 1: Write planner equivalence and bounded-execution tests**

Pin the current planner on empty, serial, concurrent, scoped, terminal-single and terminal-mix inputs. Include disjoint nodes, ancestor/descendant conflicts and transitive conflicts; assert original values, predecessor indices and `[0;1;2;0]`-style offsets.

Add concurrency fixtures where handlers increment an atomic active count and wait on promises. Assert `max_concurrency=1` completes a DAG without overlap/deadlock, `2` is never exceeded, mixed limits choose the minimum, all-`None` preserves unbounded behavior, and 0/-1 are rejected. Assert schedule coordinates and result order are unchanged.

- [ ] **Step 2: Run the focused tests to establish the red limit case**

Run:

```sh
dune exec packages/agent_core/test/test_resource_scoped_execution.exe
dune exec packages/agent_core/test/test_tool_execution.exe
```

Expected: current planner equivalence fixtures PASS; new `max_concurrency` API/limit tests FAIL because the API and bound are absent.

- [ ] **Step 3: Implement and prove the pure planner**

Model the existing generic planner in `ToolBatchLaws.v`. Use `nat` for indices/offsets and `list (option nat)` for `effective_limit`; extraction follows the repository's checked `nat => int` pattern with `Nat.max`, `Nat.min`, `Nat.eqb`, `Nat.leb` and `List.length` mappings. Counts originate from OCaml lists and positive limits are validated before this boundary.

Prove terminal admission, value-order preservation, predecessor decreasing indices/acyclicity, conflict-edge completeness, offset/batch-size correctness, and `effective_limit` selecting the least declared limit or `None`. Add `Composition.v` combining `ToolDispatchLaws.tool_execution_admitted` with `ToolBatchLaws.create`: non-executable responses produce no admitted execution plan; `StopToolUse` returns exactly the underlying planner result.

- [ ] **Step 4: Register and verify the new suite**

Create the zero-dependency `masc.tool_batch_laws` library and exhaustive extracted-law tests for the planner truth tables and limit selection. Add the suite to `proofs/suites.tsv` with the exact theorem count and `agent_core` dependency.

Run:

```sh
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --bless
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition
dune exec test/tool_batch_laws/test_tool_batch_laws.exe
```

Expected: proofs and byte parity PASS; `tool_batch` participates in cross-suite evidence and is absent from `uncovered`.

- [ ] **Step 5: Replace the handwritten planner with the extracted adapter**

Preserve `Agent_tool_batch_plan`’s existing types and signatures using type re-exports/record aliases and total conversions between `Tool_contract` and extracted enums. Pass `Resource_scope.conflicts` and a terminal predicate into extracted `create`. Do not retain a second handwritten DAG implementation and do not use `Obj.magic`.

Run the planner equivalence portion of `test_resource_scoped_execution` and `test_tool_execution`.

Expected: existing plan values, offsets and terminal outcomes are unchanged.

- [ ] **Step 6: Add producer-owned limit metadata**

Change `tool.mli` before `tool.ml`. Add optional `?max_concurrency:int` to ordinary descriptor constructors and `ordinary_descriptor_scoped_with_limit`, reject values `<= 0`, preserve the field through `map_handler` and `with_defaults`, and expose `Tool.max_concurrency`. Keep `ordinary_descriptor_scoped` as the compatibility wrapper with its original calling convention. Add direct constructor, compatibility and wrapper tests, including all-`None` and mixed-limit selection through extracted `effective_limit`.

- [ ] **Step 7: Apply the limit in real Eio execution**

Compute the minimum declared limit for each plain/scoped batch from the registered Tools and pass it as `Eio.Fiber.List.map ?max_fibers`. Keep root cohort, known-failure successor gate, observer settlement and schedule construction unchanged. Do not pass the limit to `hook_schedule_of_tool_use` or recompute `batch_size`.

Run:

```sh
dune exec packages/agent_core/test/test_resource_scoped_execution.exe
dune exec packages/agent_core/test/test_tool_execution.exe
dune exec packages/agent_core/test/test_agent_race.exe
```

Expected: active handlers never exceed the declared limit; no deadlock; original result order, conflict order, observer completion and replay coordinates PASS.

- [ ] **Step 8: Review Task 2 evidence**

Run `git diff --check`, inspect the planner for duplicate logic and report which Tools still have `None`. Do not claim global boundedness or commit.

### Task 3: Extracted Owned-job Decisions, Async Metadata and Receipt Composition

**Files:**
- Create: `proofs/tool_async/ToolAsyncLaws.v`
- Create: `proofs/tool_async/Composition.v`
- Create: `proofs/tool_async/Extract.v`
- Create: `proofs/tool_async/Assumptions.v`
- Create: `lib/tool_async_laws/dune`
- Create: `lib/tool_async_laws/tool_async_laws.ml{,i}` (only via verifier)
- Create: `test/tool_async_laws/dune`
- Create: `test/tool_async_laws/test_tool_async_laws.ml`
- Modify: `proofs/suites.tsv`
- Modify: `lib/dune`
- Modify: `lib/keeper/keeper_owned_job_store.ml{,i}`
- Modify: `lib/keeper/keeper_owned_job_runtime.ml:334-360`
- Modify: `lib/keeper/keeper_tool_descriptor.ml{,i}`
- Modify: `lib/keeper/keeper_tool_execution.mli` comments only if needed to distinguish deferred kinds
- Test: `test/test_keeper_owned_jobs.ml`
- Test: `test/test_keeper_tool_kind.ml`

**Interfaces:**
- Consumes: Task 1 extracted-stop discipline, existing `ReceiptWaitStateLaws.step`, `Keeper_owned_job_store.phase/outputs`, durable CAS and `deferred_owned_job_result`.
- Produces:
  - Extracted `phase H E`, `outputs`, `phase_equal`, `phase_transition`, `result_ready`, `decide_start`.
  - `Keeper_owned_job_store.start_action = Launch_prepared | Reconcile_existing`.
  - `Keeper_owned_job_store.start_action : phase -> cancel_requested:bool -> start_action`.
  - Existing `result_ready` behavior and `Read_result` deferred behavior remain unchanged.
  - Owned-job descriptors expose `Async_composition_tool` from closed `definition.action`; execution modes remain Start/Status/Cancel Serial and Read_result Concurrent.

- [ ] **Step 1: Pin the existing state table and failing async metadata test**

Add exhaustive readiness rows for every phase/output combination and transition rows for allowed edges, rejected terminal exits, `Exited(id,0) -> Exited(id,0)` accepted and `Exited(id,0) -> Exited(id,1)` rejected. Pin `Launch_prepared` iff `Prepared && not cancel_requested`.

Change `test_keeper_tool_kind` so exactly the four closed owned-job definitions expect `Async_composition_tool` in descriptor, route evidence and discovery; every other descriptor remains Atomic.

Run:

```sh
dune exec test/test_keeper_owned_jobs.exe
dune exec test/test_keeper_tool_kind.exe
```

Expected: state characterization establishes current behavior; async metadata test FAILS because descriptors are Atomic.

- [ ] **Step 2: Implement the pure owned-job model and cross-suite proofs**

Define `phase H E` with `Exited H E`, output classes, `phase_equal`, `phase_transition`, `result_ready` and `decide_start`. Prove the exact launch iff, no terminal relaunch, readiness truth table, exact self-transition, allowed-edge and handle/exit-code preservation laws under explicit equality hypotheses.

In `Composition.v`, combine actual `ToolAsyncLaws.result_ready` with `ReceiptWaitStateLaws.step`: false readiness cannot release `Tk_waiting`; true readiness maps it through `Ev_resolve` to `Tk_ready`; repeated resolve creates no claim; terminal receipt states cannot be reclaimed. State in comments that ready is not job success.

- [ ] **Step 3: Register, extract and test the suite**

Create zero-dependency `masc.tool_async_laws`, add it to `lib/dune`, add exhaustive Alcotest tables, and register exact theorem counts.

Run:

```sh
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --bless
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition
dune exec test/tool_async_laws/test_tool_async_laws.exe
```

Expected: zero-axiom proofs, byte parity and composition PASS; `tool_async` is absent from `uncovered`.

- [ ] **Step 4: Connect Store and runtime to the extracted decisions**

Keep all phase/output adapters inside `Keeper_owned_job_store`. Map backend handles to `string`, exit codes to `int`, and use `String.equal`/`Int.equal`. Replace the handwritten `phase_transition` and `result_ready` bodies with extracted decisions. Expose the domain `start_action` wrapper and use it in `Keeper_owned_job_runtime` instead of matching raw `Prepared`.

Preserve CAS, sequence, output/cancel/completion monotonicity, cleanup gates, backend reconciliation and journal schemas. Run `test_keeper_owned_jobs` and confirm the complete state table passes with special attention to exit-code-changing self-transitions.

- [ ] **Step 5: Declare async metadata and preserve Deferred semantics**

Update `.mli` documentation first. Exhaustively map Start/Status/Cancel/Read_result to `Async_composition_tool`; do not inspect tool names or widen generic dispatch. Keep the execution-mode/read-only axes unchanged.

Verify `Read_result`: ready returns the original result; not-ready returns `deferred_owned_job_result ~job_id`; Start/Status/Cancel never acquire that deferred kind. Update `test_keeper_tool_kind` and owned-job recovery/deferred tests.

- [ ] **Step 6: Run final focused verification**

Run:

```sh
dune exec test/test_keeper_owned_jobs.exe
dune exec test/test_keeper_tool_kind.exe
dune exec test/tool_async_laws/test_tool_async_laws.exe
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition
git diff --check
git status --short --branch
```

Expected: all executed checks PASS; every registered suite participates in composition or any remaining `uncovered` is reported as pre-existing; no generated logs/test output are left as untracked files.

- [ ] **Step 7: Whole-branch adversarial self-review and final report**

Re-read the complete diff against the spec and Review Focus. Confirm extracted functions are called at each named production site, no old planner/state decision duplicate remains, no terminal exit-code relaxation exists, and legacy unbounded Tools are explicitly listed. Report changed files, exact theorem counts, executed/unexecuted checks and remaining external-effect assumptions. Do not commit or claim CI passed.
