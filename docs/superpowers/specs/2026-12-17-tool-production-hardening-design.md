# Tool Execution Production Hardening Design

## Intent

#60352–#60354 added proof-backed response admission, parallel planning and owned-job state decisions. The remaining risk is the gap between a supported capability and a capability active in the shipped product. This stack closes that gap without replacing the existing scheduler, durable recovery or provider codecs.

The work has four outcomes:

1. A real shipped tool declares and preserves a finite per-batch concurrency limit.
2. The Rocq theorems state the exact readiness and least-limit relations their names imply.
3. Real OpenAI-compatible wire responses are exercised through canonical admission and the next request, rather than only synthetic content blocks.
4. The specification separates production guarantees, opt-in behavior, proof-model relations and explicitly unsupported behavior.

## Existing behavior to preserve

- `StopToolUse` is the only final response class that admits ToolUse. `EndTurn` and `UnmatchedToolCalls` can still reconcile to `StopToolUse` when complete blocks exist.
- Extracted batch planning preserves resource-conflict predecessors, value order and durable batch coordinates.
- `Eio.Fiber.List.map ?max_fibers` applies the smallest declared limit. Undeclared producers remain unbounded.
- Owned-job completion already has direct tests for durable result readiness, enqueue failure, restart recovery, original continuation routing, queue acknowledgement and resource cleanup (`test_keeper_owned_jobs.ml:865-1027`). Do not build a second recovery mechanism or duplicate that suite.
- Pending owned-job `Read_result` already returns `Owned_job_result_wait` without a backend effect. Ready results remain readable and a nonzero exit is still a result, not success.
- The scoped constructor `ordinary_descriptor_scoped` remains source-compatible. Bounded producers use `ordinary_descriptor_scoped_with_limit`.
- Eager `Resource_scoped.prepare`, Keeper Gate authority, invocation identity, effect disposition and raw provider traces remain unchanged.

## Goals and non-goals

### Goals

- Add a fail-closed `max_concurrency` declaration to the existing embedded Tool TOML vocabulary.
- Activate that declaration in actual Keeper descriptor construction, including reconstructed scoped Edit/Write descriptors.
- Use direct production-adapter and wire-level tests, not only extracted-model tests.
- Make `ready_job_resolves_once` depend on the actual `result_ready current result` expression.
- Prove that a nonempty `effective_limit` result is both a declared member and a lower bound.
- Document exactly which concurrency and Deferred guarantees do and do not exist.

### Non-goals

- No global magic-number cap, process-wide semaphore, cross-batch limit or cross-turn scheduler.
- No claim that every Tool is bounded. Undeclared Tools retain legacy unbounded behavior.
- No exactly-once guarantee for arbitrary external effects. Unknown outcomes require their existing reconciliation path.
- No new generic Deferred runtime, second completion queue or eager-preparation redesign.
- No claim of live provider, real Docker or multi-OS verification. Those require separately identified runtime evidence.
- No new schema migration, provider response-schema change or durable journal-version change.
- No generated-output whitespace/tooling rewrite in this feature stack. The two known Coq-extraction trailing spaces remain explicitly disclosed rather than manually edited and breaking byte parity.

## Stack 1 — Declared and active Tool concurrency

### Declaration contract

Extend `Tool_definition_toml.loaded` with `max_concurrency : int option`.

- The top-level key is optional. Absent means `None`, never an implicit cap.
- A present value must be a positive TOML integer. Zero, negative values and non-integer values are load errors.
- Unknown or misplaced keys remain errors; a declaration under `[[params]]` is not accepted as the Tool-level declaration.
- Add an eagerly decoded `Tool_concurrency_declarations` lookup, following `Tool_loading_declarations`' existing no-Lazy and fail-closed pattern. Lookup uses the descriptor's `internal_name`, not a public alias.
- Document the new key in `tool_definition_toml.mli` and add focused declaration tests for absence, a positive value, zero, negative and misplaced declarations.

The new declaration is execution metadata, not part of the provider's input JSON Schema.

### Production wiring

In `Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface`:

- Resolve the declaration once per descriptor and pass it to `ordinary_descriptor` for both Serial and Concurrent ordinary paths.
- Pass the same value to `ordinary_descriptor_scoped_with_limit` when rebuilding an Edit/Write descriptor. This removes the current possibility of dropping the limit during reconstruction.
- Keep `ordinary_descriptor_scoped` itself unchanged for existing external callers.

### First shipped declaration

Set `max_concurrency = 2` only for `tool_edit_file` and `tool_write_file`.

This is a deliberate initial external-effect boundary, not a claim that two is a universal optimum. Existing tests already establish safe two-way overlap for disjoint edits. The limit preserves that behavior while making a third write wait. Read tools and undeclared tools do not gain a cap. Cross-batch execution remains outside this declaration.

### Tests

- The real public bundle exposes `Some 2` through `Agent_core.Tool.max_concurrency` for both named tools.
- Existing two-way disjoint Edit tests still pass without deadlock.
- A new actual-public-bundle scenario with three disjoint writes observes no more than two active authorization/effect calls and completes all three. It must not fabricate a descriptor or call the extracted planner directly.
- Descriptor reconstruction retains the declaration through `of_schema`, `with_defaults` and `map_handler` where those existing wrappers are used.

## Stack 2 — Exact Rocq and adapter contracts

### Readiness composition

Change `ready_job_resolves_once` so both conclusions use:

```coq
guarded_resolve (@A.result_ready H E current result)
```

Rewrite with the `result_ready = true` hypothesis. Keep the existing theorem count and clarify that this is a proof-model relation, not a production function named `guarded_resolve`.

The runtime evidence remains the existing owned-job queue/restart integration. Do not add an otherwise-unused production `guarded_resolve` merely to make the proof look connected.

### Least declared limit

Add `effective_limit_some_member` proving:

```coq
effective_limit limits = Some chosen -> In (Some chosen) limits
```

Also add `effective_limit_some_positive`:

```coq
Forall (fun limit => match limit with Some value => 0 < value | None => True end) limits ->
effective_limit limits = Some chosen -> 0 < chosen
```

Member-and-least alone cannot exclude `Some 0`: `effective_limit [Some 0] = Some 0` satisfies both. OCaml validation rejects nonpositive declarations before scheduling, while Rocq proves positivity for inputs satisfying the explicit `Forall` hypothesis. Increase the registry count exactly and add `Print Assumptions` for both new theorems. Preserve the extracted implementation and the constant-time `Nat.min`/`Nat.max` mapping.

### Adapter coverage

Add direct Store/adapter cases for every owned-job phase and output class, especially `Create_requested`, `Created`, `Start_requested`, `Running` and both cancellation phases. Verify the OCaml adapter cannot silently swap a constructor even though the extracted truth table is already exhaustive.

Keep descriptor `Async_composition_tool` classification as an explicit OCaml closed-action match. Do not describe that metadata decision as Rocq-extracted.

## Stack 3 — Provider wire replay and specification

### Synchronous OpenAI-compatible response

Add a test in `test_backend_openai_codec` that starts with a real response containing text, a complete `tool_calls` entry and `finish_reason = "length"`, then runs:

`parse_openai_response_result` → `admit_tool_use_names` → assistant message → `Backend_openai_serialize.openai_messages_of_message`.

Assert:

- parsed stop reason is `MaxTokens`;
- canonical admission retains text and no ToolUse or source inventory;
- the next request contains no result-less `tool_calls`;
- the executable `StopToolUse` control still serializes the call.

### Streaming OpenAI-compatible response

Extend the Keeper stream integration with a real OpenAI SSE fixture through `Openai_wire.parse_openai_sse_chunk`, `Streaming.openai_sse_parse_result_to_events` and `Complete_stream_acc`, rather than constructing `MessageDelta` alone.

For definitive non-executable stops, assert the actual response admission and `seal_turn` agree and the live bridge quarantines the ToolUse while retaining text. Keep `EndTurn`/`UnmatchedToolCalls` controls executable. Reuse the existing production adapters; do not build a parallel test-only admission implementation.

These are characterization tests for behavior already merged. A passing baseline is expected and must be reported as such; no artificial production change is needed to make them fail.

### Specification split

Add a concise Tool execution specification linked from `docs/spec/SPEC-INDEX.md`, with four sections:

1. **Production guarantees:** stop-aware canonical admission, resource-ordered planning, owned-job state authority and pending Deferred reads.
2. **Opt-in behavior:** positive per-tool per-batch limits; only Edit/Write initially declare 2; undeclared tools remain unbounded.
3. **Proof-model relations:** exact readiness composition and member-and-least limit, plus the distinction between OCaml adapters and extracted decisions.
4. **Unsupported or unverified:** global/cross-turn caps, generic external exactly-once, readiness-as-success, real provider/Docker/multi-OS claims and any universal boundedness claim.

Also point to the existing owned-job completion/restart integration as the runtime Deferred recovery evidence. Do not duplicate it or imply the proof composition alone tests the production queue.

## Verification and review

- Watch new declaration and adapter tests fail for the missing interface before implementing them.
- Run existing two-way Edit overlap tests to prove the new limit does not deadlock them.
- Run focused declaration, prepared Edit, resource-scoped, owned-job, OpenAI codec and Keeper stream tests.
- Run `bash proofs/verify.sh --bless`, then independent `bash proofs/verify.sh --with-tests` and `bash proofs/verify.sh --composition` on the final head.
- Report the new member and positivity theorems and unchanged direct-readiness theorem counts exactly; do not claim generated whitespace is clean.
- Use independent current-head source review for every Native Stack layer. Do not self-approve or merge from the implementation session.
- PR evidence must distinguish focused tests, Rocq verification, source review, CI and real provider/Docker behavior.

## Builder choices not made by the user

- The first activated tools are Edit/Write, with a declared limit of 2 to preserve already-tested two-way disjoint behavior while bounding subsequent work.
- Declaration is embedded Tool TOML metadata, not a new environment variable or a global scheduler setting.
- Deferred runtime work is limited to adapter coverage and specification; the already-strong recovery implementation remains intact.
- Provider work adds real wire characterization tests, not another codec or a live-provider claim.
