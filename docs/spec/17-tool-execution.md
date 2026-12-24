---
status: reference
---

# Tool Execution

## Problem Statement

Tool Calling has three different authorities that must not be conflated:

1. A provider response admits a ToolUse into canonical history and execution.
2. A producer declares execution resources.
3. Rocq proves pure decisions while OCaml adapters and Eio perform the actual effects.

A passing model-only test does not prove the shipped path, and an extracted function does not prove an external provider or scheduler. This document separates those contracts.

## Non-Goals

- No per-batch, cross-batch, cross-turn or global concurrency cap is implied.
- There is no exactly-once guarantee for arbitrary external effects. `Effect_outcome_unknown` needs its owning reconciliation path.
- No eager `Resource_scoped.prepare` redesign, Gate-policy change or durable journal migration is part of this contract.
- Rocq does not certify real provider traffic, Eio scheduler timing or multi-OS behavior.

## Module Inventory

| Area | Authority |
|---|---|
| Response admission | `packages/agent_core/lib/agent/agent_tools.ml`, `llm_provider/stop_reason_wire.ml`, `pipeline/pipeline.ml` |
| Stop reconciliation | `packages/agent_core/lib/llm_provider/stop_reason_wire.ml` |
| Tool declaration | `config/tools/*.toml`, `lib/tool_surface/tool_definition_toml.ml` |
| Descriptor activation | `lib/keeper/keeper_tools_agent_core_bundle.ml`, `packages/agent_core/lib/base/tool.ml` |
| Batch planning and scheduling | `proofs/tool_batch`, `packages/agent_core/lib/agent/agent_tool_batch_plan.ml`, `agent_tools.ml` |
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
- Every call of a plain concurrent batch starts together. In a scoped batch a call waits only for its conflicting predecessors.

## Proof-Model Relations

- Extraction must remain zero-axiom and byte-identical to the committed OCaml. Generated trailing whitespace is not manually trimmed because that would break parity.

## Invariants

- **INV-TOOL-001:** Final response ToolUse admission is executable only at `StopToolUse`; provisional normal completion is reconciled before that decision.
- **INV-TOOL-002:** Resource-conflict predecessors preserve their order and coordinates regardless of concurrent execution.
- **INV-TOOL-003:** Non-executable canonical admission, stream occurrence inventory and the next provider request agree about removed ToolUse.
- **INV-TOOL-004:** After a restart a batch is finished only when every ToolUse of its response has a durable result. Otherwise the recorded results are returned and each ToolUse that was not started runs. If its tool must be called alone in the new process, only that ToolUse is refused. The run ends with an error, and the ToolUses that were not started do not run, when a started ToolUse cannot be settled: a terminal tool, a ToolUse of a run that is resumed without proof that the old process has exited, or one whose child run holds a started ToolUse without a result. A checkpoint that holds only some of the results of the response is refused.

## Failure Modes

- A known fatal failure blocks unstarted successors. The initial roots remain admitted and started calls settle under the switch, subject to cancellation. An unstarted successor has no fabricated result.
- A provider mislabels complete ToolUse as normal completion: reconciliation upgrades it instead of discarding executable work.

## Verification Boundaries

- `packages/agent_core/test/test_resource_scoped_execution.ml` establishes ordering and overlap on actual scheduled calls, not just planner output.
- Real OpenAI JSON/SSE fixtures establish parser-to-admission and next-request behavior. Synthetic fixtures remain useful for states a provider cannot emit.
- Rocq verification establishes pure decisions and composition, not provider availability or wall-clock scheduling.
- CI results, real provider behavior and multi-OS timing require their own evidence and are not asserted by this document.
