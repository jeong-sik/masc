---
status: reference
---

# Tool Execution

## Problem Statement

Tool Calling has four different authorities that must not be conflated:

1. A provider response admits a ToolUse into canonical history and execution.
2. A producer declares execution resources and an optional per-batch concurrency limit.
3. An owned job has a durable phase and a readable terminal result.
4. Rocq proves pure decisions while OCaml adapters and Eio perform the actual effects.

A passing model-only test does not prove the shipped path, and an extracted function does not prove an external provider, Docker daemon or scheduler. This document separates those contracts.

## Non-Goals

- No global, cross-batch or cross-turn concurrency cap is implied.
- Undeclared tools do not acquire a hidden limit or a default of 1.
- There is no exactly-once guarantee for arbitrary external effects. `Effect_outcome_unknown` needs its owning reconciliation path.
- `result_ready` does not mean job success. A nonzero exit and unavailable output evidence are readable results.
- No second completion queue, eager `Resource_scoped.prepare` redesign, Gate-policy change or durable journal migration is part of this contract.
- Rocq does not certify real provider traffic, real Docker behavior, Eio scheduler timing or multi-OS behavior.

## Module Inventory

| Area | Authority |
|---|---|
| Response admission | `packages/agent_core/lib/agent/agent_tools.ml`, `llm_provider/stop_reason_wire.ml`, `pipeline/pipeline.ml` |
| Stop reconciliation | `packages/agent_core/lib/llm_provider/stop_reason_wire.ml` |
| Tool declaration | `config/tools/*.toml`, `lib/tool_surface/tool_definition_toml.ml` |
| Descriptor activation | `lib/keeper/keeper_tools_agent_core_bundle.ml`, `packages/agent_core/lib/base/tool.ml` |
| Batch planning and scheduling | `proofs/tool_batch`, `packages/agent_core/lib/agent/agent_tool_batch_plan.ml`, `agent_tools.ml` |
| Owned-job authority | `proofs/tool_async`, `lib/keeper/keeper_owned_job_store.ml`, `keeper_owned_job_runtime.ml` |
| Completion and recovery | `lib/keeper/keeper_owned_job_completion_wake.ml`, `lib/keeper/keeper_registry_event_queue.ml` |
| Provider wire evidence | `packages/agent_core/test/test_backend_openai_codec.ml`, `test/test_keeper_stream_tool_accum.ml` |

## Production Guarantees

### Response and stream admission

- Only a final `StopToolUse` response admits readable ToolUse into canonical history and replay. Other final stop classes retain non-tool content without creating fake ToolResults or source inventory.
- `EndTurn` and `UnmatchedToolCalls` are provisional: complete tool blocks reconcile them to `StopToolUse`, so they can execute. Applying final admission before this reconciliation would be incorrect.
- Definitive non-executable stop classes remove open and finalized tool occurrences from the Keeper stream collector and live bridge. Raw provider traces remain available.
- A synchronous OpenAI response with `finish_reason = "length"` becomes `MaxTokens`; its canonical assistant message cannot put a result-less `tool_calls` member in the next request.

### Resource-ordered planning

- The extracted planner preserves provider value order, conflict predecessors and durable batch coordinates. A successor cannot overtake a conflicting predecessor.
- An empty resource-scoped group creates no execution wave.
- `build_indexed_group` narrows the predecessor search with keys. Every
  conflicting pair must share a key that the earlier call publishes and
  the later call requests. `indexed_group_exact` proves equality with
  `build_scoped_group` under that premise, including predecessor order and
  wave membership. Repeated keys are allowed. Matching a key alone adds
  no edge. The producer's conflict predicate decides every candidate.
  Generic callers without a coverage argument use `build_scoped_group`.
- `Resource.keys_cover_conflicts` establishes that coverage for the
  producer's read and write claims. `plan_resources_exact` lifts the result
  to the full admission decision and all batch partitions. The host owns
  the identity projection, including the namespace and key, and must assign
  a stable slot and family to equal inputs within a plan. The proof permits
  collisions. Only families occupied in this scoped region can match an
  ancestor. `Resource.indexed_exact` proves that narrowing the search to
  those families preserves the plan, including its original resource claims.
- The generated `Posting` functions operate on newest-first lists from a
  single ordered history. A given local index must denote the same node
  across both inputs of `Posting.combine`. Start a new index at each
  scoped region. The high-level planner handles this boundary.
- The scoped public constructor remains source-compatible. Bounded producers use `ordinary_descriptor_scoped_with_limit`.

### Owned jobs

- Only an uncancelled `Prepared` record launches. Every other phase reconciles instead of relaunching.
- Durable phase transitions preserve container handles and exact exit codes. An exit-code-changing self-transition is rejected.
- Unfinished `Read_result` returns `Owned_job_result_wait` with the original job id and no backend effect.
- Completion recovery uses the existing durable event queue and original continuation channel. Enqueue failure, restart, acknowledgement and cleanup are covered by `test_completion_delivery_failure_and_restart` and `test_completion_consumed_before_producer_ack` in `test/test_keeper_owned_jobs.ml`; no proof-only `guarded_resolve` is a production entry point.

## Concurrency Limits

Agent Core accepts an optional positive `max_concurrency` on an ordinary descriptor (`Agent_core.Tool.ordinary_descriptor`, `ordinary_descriptor_scoped_with_limit`). The scheduler applies the smallest limit declared in one plain or scoped batch.

- A nonpositive limit raises `Invalid_argument` when the descriptor is built.
- The limit applies per plain or scoped batch. It is not a cross-batch, cross-turn or process-wide bound.
- No Keeper tool declares a limit, and Tool TOML has no key for one. Every shipped tool runs unbounded within its batch; calls that touch the same resource still wait for their conflicting predecessor.

## Proof-Model Relations

- `ready_job_resolves_once` applies `guarded_resolve` to the actual `@result_ready H E current result` expression. The theorem is a model relation; production recovery is established separately by the queue integration above.
- `effective_limit_some_least` gives the lower bound, `effective_limit_some_member` proves the chosen value is one of the declarations, and `effective_limit_some_positive` proves positivity under:

```coq
Forall
  (fun limit =>
     match limit with
     | Some value => 0 < value
     | None => True
     end)
  limits
```

Member-and-least alone cannot exclude `Some 0`. OCaml rejects nonpositive declarations before scheduling, while Rocq proves positivity for inputs satisfying this explicit hypothesis.

- Store adapters map every durable phase and output constructor to the extracted representation. Async descriptor kind is a separate OCaml closed-action match and is not described as a Rocq-extracted decision.
- Extraction must remain zero-axiom and byte-identical to the committed OCaml. Generated trailing whitespace is not manually trimmed because that would break parity.

## Invariants

- **INV-TOOL-001:** Final response ToolUse admission is executable only at `StopToolUse`; provisional normal completion is reconciled before that decision.
- **INV-TOOL-002:** Resource-conflict predecessors preserve their order and coordinates regardless of declared concurrency.
- **INV-TOOL-003:** A declared limit is positive and is the least declared member. Absence never creates an implicit cap.
- **INV-TOOL-004:** Only an uncancelled `Prepared` owned job can launch; terminal handles and exit codes cannot be rewritten.
- **INV-TOOL-005:** A pending owned-job read defers with its original identity and no backend effect. Readiness is readable evidence, not success.
- **INV-TOOL-006:** Non-executable canonical admission, stream occurrence inventory and the next provider request agree about removed ToolUse.

## Failure Modes

- Only ready scoped calls occupy the declared capacity through settlement. A known fatal failure blocks unstarted successors. The initial roots remain admitted and started calls settle under the switch, subject to cancellation. An unstarted successor has no fabricated result.
- A proof chooses an invented lower value: membership and positivity reject that contract for valid declarations.
- A provider mislabels complete ToolUse as normal completion: reconciliation upgrades it instead of discarding executable work.
- A result is ready but the job failed: the original exit code and artifacts remain readable; success is not inferred.

## Verification Boundaries

- `packages/agent_core/test/test_resource_scoped_execution.ml` establishes declared limits on actual scheduled calls, not just planner output.
- Real OpenAI JSON/SSE fixtures establish parser-to-admission and next-request behavior. Synthetic fixtures remain useful for states a provider cannot emit.
- Rocq verification establishes pure decisions and composition, not Docker/provider availability or wall-clock scheduling.
- CI results, real provider behavior, real Docker behavior and multi-OS timing require their own evidence and are not asserted by this document.
