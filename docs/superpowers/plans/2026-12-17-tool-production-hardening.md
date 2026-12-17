# Tool Execution Production Hardening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Activate finite Tool concurrency in the shipped Keeper path, make the Rocq contracts exact, and prove provider wire admission/replay while documenting the supported and unsupported behavior.

**Architecture:** Add fail-closed Tool TOML metadata and pass it through the existing Keeper descriptor adapters into the extracted batch scheduler. Keep the existing owned-job recovery queue intact, strengthen only its proof/adapter contracts, and test real OpenAI-compatible codecs through the existing canonical admission and stream seal.

**Tech Stack:** OCaml 5.5.2, Eio, Dune, Alcotest, Otoml, Rocq/Coq 8.20.1, existing pinned Docker `masc-rocq-verifier:debian-trixie-coq-8.20`.

**Spec:** `docs/superpowers/specs/2026-12-17-tool-production-hardening-design.md`

## Global Constraints

- Use `dune exec --root . ...` in this worktree; no local full Dune build and no CI watch/poll.
- Do not add a global cap, cross-batch scheduler, new completion queue, environment variable, dependency or durable schema migration.
- Undeclared Tools remain unbounded. Only `tool_edit_file` and `tool_write_file` initially declare `max_concurrency = 2`.
- Preserve `ordinary_descriptor_scoped`, eager `Resource_scoped.prepare`, Gate authority, invocation identity, effect disposition, raw traces, batch coordinates and provider reconciliation.
- Do not add an unused production `guarded_resolve` or duplicate the existing owned-job recovery tests at `test/test_keeper_owned_jobs.ml:865-1027`.
- Do not manually trim generated extraction whitespace. Byte-identical extraction takes precedence; disclose the two known trailing spaces rather than hiding them.
- Commit each task on its Native Stack branch and use `gh stack`; never merge main into a feature branch. Merge itself is outside this plan.
- PR evidence must distinguish focused tests, Rocq verification, independent source review, CI and real provider/Docker behavior.

## Review Focus

- **Three disjoint writes:** existing two-way overlap must remain deadlock-free while the third call waits and all calls settle (Task 1 Steps 3–6).
- **A misplaced or invalid declaration:** absent means unbounded; zero/negative/non-integer/misplaced values must fail closed rather than becoming a hidden cap (Task 1 Steps 1–2).
- **A small invented limit:** the proof must exclude a function that returns `Some 0` whenever a declaration exists (Task 2 Steps 1–4).
- **Provisional normal completion:** `EndTurn` and `UnmatchedToolCalls` with complete ToolUse must still execute after reconciliation (Task 3 Step 3).
- **Recovery versus readiness:** ready means readable evidence, including a nonzero exit, not job success or exactly-once external effects (Task 2 Step 5 and Task 3 Step 5).

---

### Task 1: Declared and Active Tool Concurrency

**Files:**
- Create: `lib/tool_surface/tool_concurrency_declarations.ml`
- Create: `test/test_tool_concurrency_declarations.ml`
- Create: `test/stanzas/test_tool_concurrency_declarations.inc`
- Modify: `lib/tool_surface/tool_definition_toml.ml:648-668,884-1034`
- Modify: `lib/tool_surface/tool_definition_toml.mli:70-151`
- Modify: `lib/keeper/keeper_tools_agent_core_bundle.ml:496-677`
- Modify: `config/tools/tool_edit_file.toml`
- Modify: `config/tools/tool_write_file.toml`
- Modify: `test/test_keeper_prepared_edit.ml:123-421`
- Modify: `test/dune:3242`
- Test: `packages/agent_core/test/test_resource_scoped_execution.ml`

**Interfaces:**
- Consumes: existing `Tool_definition_toml.loaded`, `Tool_loading_declarations`, `Keeper_tool_descriptor.t.internal_name`, `Agent_core.Tool.ordinary_descriptor`, `ordinary_descriptor_scoped_with_limit`, `Tool.of_schema`, `Tool.max_concurrency`.
- Produces:
  - `Tool_definition_toml.loaded.max_concurrency : int option`.
  - `Tool_concurrency_declarations.declared : string -> int option option` — `None` means no embedded declaration; `Some None` means declared Tool with no limit; `Some (Some n)` means a positive limit.
  - Actual public Edit/Write tools expose `Agent_core.Tool.max_concurrency = Some 2`.

- [ ] **Step 1: Write failing declaration and public-bundle tests**

In `test/test_tool_concurrency_declarations.ml`, cover:

```ocaml
(* Absent key: declared "fixture_tool" = Some None. *)
(* max_concurrency = 2: declared "fixture_tool" = Some (Some 2). *)
(* 0, -1, "two", and a key after [[params]]: Tool_definition_toml.load = Error. *)
```

In `test/test_keeper_prepared_edit.ml`, add a real-public-bundle assertion that both `tool_edit_file` and `tool_write_file` resolve to `Agent_core.Tool.max_concurrency = Some 2`, plus a three-disjoint-Edit scenario whose authorization hook records `active` and `peak` and whose expected peak is at most 2. Reuse `public_bundle`, `public_args` and `dispatch`; do not construct a test-only descriptor.

- [ ] **Step 2: Run the new tests to verify RED**

Run:

```sh
dune exec --root . test/test_tool_concurrency_declarations.exe
dune exec --root . test/test_keeper_prepared_edit.exe
```

Expected: the declaration test does not build because `max_concurrency` is absent, and the public-bundle assertion fails with `None` instead of `Some 2`. Existing two-way overlap tests must remain in the suite for the later GREEN run.

- [ ] **Step 3: Decode the positive optional declaration**

In `Tool_definition_toml`, add `max_concurrency : int option` to `loaded`, accept the top-level key only, and return an error for zero, negative and non-integer values. Update `.mli` and its accepted-key documentation.

Implement `Tool_concurrency_declarations` using an eagerly decoded `String_map`, matching `Tool_loading_declarations`' fail-closed behavior and no-Lazy rule. Register its focused test stanza in `test/dune`.

- [ ] **Step 4: Run declaration tests to verify GREEN**

Run: `dune exec --root . test/test_tool_concurrency_declarations.exe`
Expected: all absence, positive and invalid/misplaced declaration cases PASS.

- [ ] **Step 5: Propagate the declaration through actual descriptors and opt in Edit/Write**

Resolve `Tool_concurrency_declarations.declared descriptor.internal_name` once per descriptor in `keeper_tools_agent_core_bundle.ml`. Pass the inner `int option` to `ordinary_descriptor` and `ordinary_descriptor_scoped_with_limit` instead of dropping it during Edit/Write reconstruction.

Add `max_concurrency = 2` before the first `[[params]]` table in both `config/tools/tool_edit_file.toml` and `config/tools/tool_write_file.toml`. Do not change Read declarations or `ordinary_descriptor_scoped`.

- [ ] **Step 6: Run the actual public-bundle and scheduler regressions**

Run:

```sh
dune exec --root . test/test_keeper_prepared_edit.exe
dune exec --root . packages/agent_core/test/test_resource_scoped_execution.exe
```

Expected: both suites PASS, including the actual `Some 2` descriptor assertion, existing two-way overlap, and the new three-call `peak <= 2` observation. All three calls must complete; a deadlock is a failure, not an acceptable bound.

- [ ] **Step 7: Review the layer and commit**

Check that only the two shipped tools declare a limit, no other descriptor path lost the value, and the public constructor remains compatible. Run `git diff --check` and disclose rather than alter unrelated generated whitespace.

```sh
git add lib/tool_surface/tool_concurrency_declarations.ml lib/tool_surface/tool_definition_toml.ml lib/tool_surface/tool_definition_toml.mli lib/keeper/keeper_tools_agent_core_bundle.ml config/tools/tool_edit_file.toml config/tools/tool_write_file.toml test/test_tool_concurrency_declarations.ml test/stanzas/test_tool_concurrency_declarations.inc test/test_keeper_prepared_edit.ml test/dune
git commit -m "feat(keeper): activate declared concurrency for file writes"
gh stack init
```

### Task 2: Exact Rocq and Adapter Contracts

**Files:**
- Modify: `proofs/tool_async/Composition.v:19-24`
- Modify: `proofs/tool_batch/ToolBatchLaws.v:230-251`
- Modify: `proofs/tool_batch/Assumptions.v`
- Modify: `proofs/suites.tsv`
- Modify: `lib/keeper/keeper_owned_job_store.mli`
- Modify: `test/test_keeper_owned_jobs.ml`
- Modify: `test/dune:5520`
- Modify: `test/tool_batch_laws/test_tool_batch_laws.ml`
- Modify: `test/tool_async_laws/test_tool_async_laws.ml`
- Modify generated files only through the verifier: `lib/tool_batch_laws/*`, `lib/tool_async_laws/*`

**Interfaces:**
- Consumes: Task 1's activated descriptor behavior, existing extracted `result_ready`, `effective_limit`, `ReceiptWaitStateLaws.step`, Store phase/output adapters.
- Produces:
  - `ready_job_resolves_once` over `guarded_resolve (@A.result_ready H E current result)`.
  - `effective_limit_some_member : effective_limit limits = Some chosen -> In (Some chosen) limits`.
  - `effective_limit_some_positive` under `Forall (fun limit => match limit with Some value => 0 < value | None => True end) limits`.
  - Registry count `tool_batch = 26`; `tool_async = 12`.

- [ ] **Step 1: Pin the exact contract and adapter gaps**

Change the async theorem's two conclusions to use `guarded_resolve (@A.result_ready H E current result)` and rewrite with `Hready`. Add `effective_limit_some_member` and `effective_limit_some_positive` with their `Print Assumptions` lines; set the registry count to 26. Positivity takes an explicit `Forall` hypothesis that every declared value is positive.

In `test/test_keeper_owned_jobs.ml`, add direct adapter coverage for every `Store.phase` and `Store.outputs` class, including nonterminal and both cancellation phases. Keep the existing Deferred and completion/restart tests unchanged. In `test/tool_batch_laws/test_tool_batch_laws.ml`, assert the extracted effective limit is a member of the declarations for mixed, duplicate and `None`-containing inputs.

- [ ] **Step 2: Run the focused proof checks to verify RED**

Run:

```sh
bash proofs/verify.sh --with-tests
dune exec --root . test/tool_async_laws/test_tool_async_laws.exe
dune exec --root . test/tool_batch_laws/test_tool_batch_laws.exe
```

Expected: composition or registry verification fails on the new member and positivity theorems until their proofs exist; any incomplete adapter case fails against the intended exhaustive table. Do not weaken the new assertion to match the old lower-bound-only theorem.

- [ ] **Step 3: Prove membership and positivity without changing the extracted implementation**

Prove `effective_limit_some_member` by induction over `limits`, using `effective_limit_none_iff_all_none` for the tail-`None` case. Derive `effective_limit_some_positive` from that member theorem and `Forall_forall`; member-and-least alone cannot exclude `Some 0`. Keep `Nat.min`/`Nat.max` and all scheduler functions unchanged. Run the focused Alcotest tables and full standard blessing:

```sh
dune exec --root . test/tool_async_laws/test_tool_async_laws.exe
dune exec --root . test/tool_batch_laws/test_tool_batch_laws.exe
dune exec --root . test/test_keeper_owned_jobs.exe
bash proofs/verify.sh --bless
```

Expected: all focused tests PASS and the full verifier installs only verifier-generated extraction changes.

- [ ] **Step 4: Verify exact proof counts and composition**

Run:

```sh
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition
```

Expected: `tool_async` has 12 listed theorems, `tool_batch` has 26, all declarations are closed with zero axioms, extraction is byte-identical, and `uncovered: []` includes the new member and positivity theorems' suite.

- [ ] **Step 5: Check the supported/unsupported boundary and commit**

Confirm that async metadata remains an OCaml closed-action decision, readiness still means readable evidence rather than success, and the existing completion/restart recovery implementation was not duplicated.

```sh
git checkout -b feat/tool-production-proofs
gh stack add feat/tool-production-proofs
git add proofs/tool_async/Composition.v proofs/tool_batch/ToolBatchLaws.v proofs/tool_batch/Assumptions.v proofs/suites.tsv test/test_keeper_owned_jobs.ml test/tool_batch_laws/test_tool_batch_laws.ml test/tool_async_laws/test_tool_async_laws.ml lib/tool_batch_laws lib/tool_async_laws
git commit -m "feat(proofs): state exact readiness and least-limit contracts"
```

### Task 3: Provider Wire Replay and Supported Specification

**Files:**
- Create: `docs/spec/17-tool-execution.md`
- Modify: `docs/spec/SPEC-INDEX.md:32-52,78-96`
- Modify: `packages/agent_core/test/test_backend_openai_codec.ml`
- Modify: `test/test_keeper_stream_tool_accum.ml`
- Modify: `test/dune:2416`

**Interfaces:**
- Consumes: Task 1/2 production behavior and proof contracts, `Backend_openai_parse.parse_openai_response_result`, `Agent_tools.admit_tool_use_names`, `Backend_openai_serialize.openai_messages_of_message`, `Openai_wire.parse_openai_sse_chunk`, `Streaming.openai_sse_parse_result_to_events`, `Complete_stream_acc`, `Keeper_stream_tool_accum.seal_turn`.
- Produces: wire-level synchronous and streaming replay tests plus a spec separating production guarantees, opt-in behavior, proof-model relations and unsupported/unverified behavior.

- [ ] **Step 1: Add the synchronous real-wire replay**

In `test_backend_openai_codec.ml`, build a response with text, one complete `tool_calls` item and `finish_reason = "length"`. Run the real parser → real admission → assistant message → OpenAI serializer. Assert `MaxTokens`, retained text, zero ToolUse/source inventory and no result-less `tool_calls`. Keep the `StopToolUse` control with one serialized call.

Run: `dune exec --root . packages/agent_core/test/test_backend_openai_codec.exe`
Expected: PASS as characterization of the already-merged admission behavior; record that no artificial production change was needed.

- [ ] **Step 2: Add the streaming real-wire replay**

In `test/test_keeper_stream_tool_accum.ml`, feed a real OpenAI SSE sequence through `Openai_wire.parse_openai_sse_chunk` and `Streaming.openai_sse_parse_result_to_events` into `Complete_stream_acc`, the Keeper accumulator and the live bridge.

Cover a definitive non-executable stop and the two reconcilable controls. Use actual `admit_tool_use_names` and `seal_turn`, asserting zero inventory and quarantine for the definitive stop versus executable ToolUse for `EndTurn`/`UnmatchedToolCalls`.

Run: `dune exec --root . test/test_keeper_stream_tool_accum.exe`
Expected: PASS as characterization of the current production fix. A parser/fixture failure must be fixed in the test harness, not by changing production behavior to fit a synthetic event shape.

- [ ] **Step 3: Write the supported specification**

Create `docs/spec/17-tool-execution.md` with the spec's four-way split:

1. Production guarantees: canonical stop admission, resource-ordered planning, owned-job state authority and pending Deferred reads.
2. Opt-in behavior: positive per-tool per-batch limits; Edit/Write declare 2; undeclared tools and cross-batch/turn execution remain unbounded.
3. Proof-model relations: actual readiness composition, member-and-least limit with positivity under an explicit `Forall` hypothesis, and OCaml-versus-Rocq responsibilities.
4. Unsupported/unverified: global caps, generic exactly-once, readiness-as-success, live provider/Docker/multi-OS claims and universal boundedness.

Link the existing completion/restart integration at `test/test_keeper_owned_jobs.ml:865-1027` as the runtime recovery evidence. Do not claim the proof-only `guarded_resolve` is a production function.

Add the spec to `SPEC-INDEX.md` and add `INV-TOOL` to its prefix table only if the new spec declares `INV-TOOL-*` invariants.

- [ ] **Step 4: Run the full focused and proof verification**

Run:

```sh
dune exec --root . test/test_tool_concurrency_declarations.exe
dune exec --root . test/test_keeper_prepared_edit.exe
dune exec --root . packages/agent_core/test/test_resource_scoped_execution.exe
dune exec --root . packages/agent_core/test/test_backend_openai_codec.exe
dune exec --root . test/test_keeper_stream_tool_accum.exe
dune exec --root . test/test_keeper_owned_jobs.exe
dune exec --root . test/tool_async_laws/test_tool_async_laws.exe
dune exec --root . test/tool_batch_laws/test_tool_batch_laws.exe
bash proofs/verify.sh --with-tests
bash proofs/verify.sh --composition
git diff --check
git status --short --branch
```

Expected: every executed behavior/proof check passes. Report any generated trailing-space warning separately instead of manually trimming extraction files or claiming unrelated style cleanup. Do not claim CI or real provider/Docker behavior.

- [ ] **Step 5: Independent review, issue and PR preparation**

Link the complete Native Stack to issue #60412. Request independent current-head source review for every layer, especially the three-write bound, invalid TOML, provisional reconciliation, proof membership and actual SSE controls.

Create draft PRs with `gh stack submit --auto`, apply the repository PR template and actual evidence, then add one `changelog.d/<PR-number>.md` per layer. Do not self-approve or merge.

- [ ] **Step 6: Commit the final layer**

```sh
git checkout -b feat/tool-production-wire-spec
gh stack add feat/tool-production-wire-spec
git add docs/spec/17-tool-execution.md docs/spec/SPEC-INDEX.md packages/agent_core/test/test_backend_openai_codec.ml test/test_keeper_stream_tool_accum.ml
git commit -m "test(keeper): prove provider replay and document tool contracts"
```
