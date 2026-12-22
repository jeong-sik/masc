# Tool Execution Production Hardening Design

## Intent

#60352–#60354 added proof-backed response admission, parallel planning and owned-job state decisions. The remaining risk is the gap between a supported capability and a capability active in the shipped product. This stack closes that gap without replacing the existing scheduler, durable recovery or provider codecs.

The work has three outcomes:

1. The Rocq theorems state the exact readiness relation their names imply.
2. Real OpenAI-compatible wire responses are exercised through canonical admission and the next request, rather than only synthetic content blocks.
3. The specification separates production guarantees, opt-in behavior, proof-model relations and explicitly unsupported behavior.

## Existing behavior to preserve

- `StopToolUse` is the only final response class that admits ToolUse. `EndTurn` and `UnmatchedToolCalls` can still reconcile to `StopToolUse` when complete blocks exist.
- Extracted batch planning preserves resource-conflict predecessors, value order and durable batch coordinates.
- Owned-job completion already has direct tests for durable result readiness, enqueue failure, restart recovery, original continuation routing, queue acknowledgement and resource cleanup (`test_keeper_owned_jobs.ml:865-1027`). Do not build a second recovery mechanism or duplicate that suite.
- Pending owned-job `Read_result` already returns `Owned_job_result_wait` without a backend effect. Ready results remain readable and a nonzero exit is still a result, not success.
- Eager `Resource_scoped.prepare`, Keeper Gate authority, invocation identity, effect disposition and raw provider traces remain unchanged.

## Goals and non-goals

### Goals

- Use direct production-adapter and wire-level tests, not only extracted-model tests.
- Make `ready_job_resolves_once` depend on the actual `result_ready current result` expression.
- Document exactly which concurrency and Deferred guarantees do and do not exist.

### Non-goals

- No global magic-number cap, process-wide semaphore, cross-batch limit or cross-turn scheduler.
- No exactly-once guarantee for arbitrary external effects. Unknown outcomes require their existing reconciliation path.
- No new generic Deferred runtime, second completion queue or eager-preparation redesign.
- No claim of live provider, real Docker or multi-OS verification. Those require separately identified runtime evidence.
- No new schema migration, provider response-schema change or durable journal-version change.
- No generated-output whitespace/tooling rewrite in this feature stack. The two known Coq-extraction trailing spaces remain explicitly disclosed rather than manually edited and breaking byte parity.

## Stack 1 — Exact Rocq and adapter contracts

### Readiness composition

Change `ready_job_resolves_once` so both conclusions use:

```coq
guarded_resolve (@A.result_ready H E current result)
```

Rewrite with the `result_ready = true` hypothesis. Keep the existing theorem count and clarify that this is a proof-model relation, not a production function named `guarded_resolve`.

The runtime evidence remains the existing owned-job queue/restart integration. Do not add an otherwise-unused production `guarded_resolve` merely to make the proof look connected.

### Adapter coverage

Add direct Store/adapter cases for every owned-job phase and output class, especially `Create_requested`, `Created`, `Start_requested`, `Running` and both cancellation phases. Verify the OCaml adapter cannot silently swap a constructor even though the extracted truth table is already exhaustive.

Keep descriptor `Async_composition_tool` classification as an explicit OCaml closed-action match. Do not describe that metadata decision as Rocq-extracted.

## Stack 2 — Provider wire replay and specification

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

Add a concise Tool execution specification linked from `docs/spec/SPEC-INDEX.md`, with three sections:

1. **Production guarantees:** stop-aware canonical admission, resource-ordered planning, owned-job state authority and pending Deferred reads.
2. **Proof-model relations:** exact readiness composition, plus the distinction between OCaml adapters and extracted decisions.
3. **Unsupported or unverified:** global/cross-turn caps, generic external exactly-once, readiness-as-success and real provider/Docker/multi-OS claims.

Also point to the existing owned-job completion/restart integration as the runtime Deferred recovery evidence. Do not duplicate it or imply the proof composition alone tests the production queue.

## Verification and review

- Watch new adapter tests fail for the missing interface before implementing them.
- Run focused prepared Edit, resource-scoped, owned-job, OpenAI codec and Keeper stream tests.
- Run `bash proofs/verify.sh --bless`, then independent `bash proofs/verify.sh --with-tests` and `bash proofs/verify.sh --composition` on the final head.
- Report the direct-readiness theorem counts exactly; do not claim generated whitespace is clean.
- Use independent current-head source review for every Native Stack layer. Do not self-approve or merge from the implementation session.
- PR evidence must distinguish focused tests, Rocq verification, source review, CI and real provider/Docker behavior.

## Builder choices not made by the user

- Deferred runtime work is limited to adapter coverage and specification; the already-strong recovery implementation remains intact.
- Provider work adds real wire characterization tests, not another codec or a live-provider claim.
