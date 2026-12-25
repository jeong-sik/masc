---
status: partial
updated: 2026-12-25
---

# Verification model identity observation

Runtime configuration keys do not establish which models emitted the
submitting tool call and accepted verdict call. The submitted request and the
calibration ledger therefore keep the provider/model identity captured from
the response beside the runtime key. A submitting-response identity does not
identify all models or collaborators that authored an artifact across earlier
turns. A provider/model identity does not prove different model weights or
statistical independence.

## Native capture and immutable binding

`Runtime_response_identity` in `masc_types` owns the validated immutable value:
a host execution ID, actor, actual runtime ID, SDK response correlation label, provider
ID, reported model ID, exact tool-use ID, provider-turn ordinal, and the
original ToolUse ordinal before name admission.

`response_id` copies SDK `api_response.id`. It does not attest a provider-native
or globally unique response ID. For example, the Ollama JSON parser uses the
wire model name (or its `ollama` fallback) as this label. It can repeat across
responses. Exact occurrence binding comes from the host execution, provider
turn and original ToolUse ordinal.

Capture coverage also depends on the SDK retaining response metadata. Native
Ollama streaming currently emits no `MessageStart` metadata into the response
accumulator, leaving its response ID and reported model empty. The Gemini JSON
parser also supplies an empty response ID. These paths remain unobserved under
the current capture contract, even when other output or wire metadata exists.
Neither configured labels nor invented provider IDs fill the gaps. Broader
capture needs an explicit producer-owned metadata contract; it is outside this
change.

`Runtime_agent.config.execution_actor` is supplied by the named-runtime
driver from the host-owned Keeper name. It is independent of the synthetic
`agent_core-<runtime>` agent name. Direct native callers without a supplied
actor remain unobserved.

`Runtime_response_identity_scope` installs an execution-local scope for each
native runtime call. Its `AfterTurn` hook receives the live provider response
before tools execute. Capture requires the materialized provider ID and the
typed reported-model fact stamped by the raw JSON parser or stream accumulator,
before presentation fallback. Request/canonical model metadata is insufficient.
The measured model ID is that retained reported value. No current catalog lookup or
`last_model_used` read substitutes for either fact.

Each tool handler freezes that response with its own exact invocation through
`Agent_core.Tool.map_handler`, which also preserves producer-prepared resource
handlers and terminal contracts. The frozen fiber binding survives nested
work without being overwritten by another provider response. A new native
scope and the named-runtime dispatch boundary mask the invoking tool's
identity. `Invocation.planned_index` selects its entry in Agent Core's existing
`AfterTurn.tool_source_map`, which retains `source_tool_use_ordinal` across
name admission. The identity stores that original ordinal: a rejected sibling
sharing the same wire ID cannot be confused with the admitted occurrence.
Missing or ambiguous mappings stay unknown. An uncaptured official-client execution cannot borrow its caller's
model.

The request that `Verification_protocol.prepare_submit_request` hands to the
Task commit names the current submitting invocation under
`output.producer_execution` only when its host actor equals the request worker.
It replaces any reserved field from the source output; model/tool arguments cannot supply that host value. Missing capture is
`null`. The captured value remains in the submitted request file; the
calibration policy below does not remove or rewrite it.
`Verification.producer_execution` diagnoses malformed, duplicate, and
worker-mismatched metadata. The completion authority treats such diagnostics
as unknown observation; they do not block Task review or approve/reject it.

The retained Task verifier original currently uses schema
`verifier_review_original/v4`. It freezes the submitting runtime name when
available, but does not bind the full `producer_execution` identity. A
request file read by a later wake is therefore not proof of the exact identity
associated with that original, even if its actor and runtime name match.
Every newly written Task calibration verdict row records
`producer_execution: null`, including a fresh review, to avoid assigning an
unbound identity. This is an observation loss for all such new rows, not a
claim that the original submission lacked an identity. The retained original's
`generator_runtime` and the request file's captured identity remain in place.
A durable binding of the full submitting identity has not been implemented.
v4 splits the earlier single digest into a question digest and a lookup
authority digest. Its next attempt also renders the prompt, instructions and
answer format again with the authority current at that attempt. Neither change
binds the submitting identity.

The reviewer hook in `workspace_metric_hooks.ml` freezes
`evaluator_execution` exactly when `report_review_verdict` records its single
accepted verdict. It does not use the final response of the review, which can
arrive after that tool call. On the ordinary response path, the winning reply
carries the same immutable identity through `Anti_rationalization.review_result`,
review notes, and the calibration ledger. In `Dispatch_pending` journal recovery,
the reconstructed result sets `evaluator_execution` to `None`, so the evaluator
is also unobserved. Goal proof review shares the result type; its completion and
person-confirmation policies are unchanged.

## Measurements

`distinctRuntimeCount` and nullable `distinctRuntimeRate` are diagnostic
comparisons of recorded runtime keys. They make no model-independence claim,
and the runtime-name comparison is not a substitute for model identity. No
count or rate is computed from the captured identities.

The ledger records an evaluator identity only when its runtime is the
evaluator runtime of the same row; otherwise the row holds `null`. Earlier
rows are not rewritten and can still hold a producer identity. The dashboard
exports no raw provider/model identity in its overview.

The ledger is not a census of attempts or judgments: a result without a verdict
writes no row, and already-Judged or commit recovery does not backfill a row
missed before recovery. Counts describe the rows actually present.

## Remaining boundaries

Official clients do not yet provide an equally strong response-to-tool binding
through this native capture. Their submissions and verdicts remain unknown;
this implementation does not infer an identity from an assigned runtime, a
CLI configuration, a final turn summary, or mutable Keeper metadata. A later
implementation must extend each official-client's own pre-tool response
boundary with actual provider/model and invocation evidence before it records
an identity.

Raw parsers retain explicit missing/blank model evidence separately from
uncaptured evidence. `patch_telemetry` preserves this fact even when it fills
`api_response.model` from the configured request model. Repatching and cache
readback cannot promote that fallback into a reported model.

Provider model names can alias the same underlying weights across providers.
A captured identity is what the provider reported, not evidence of weight
independence, model-family independence, or reviewer correctness. No new
approval gate is introduced: note-only Task judgment and Goal proof/person
confirmation remain as configured.

## Build source consumption

The changed parser sources are tracked in this repository.
`packages/agent_core/lib/llm_provider/dune` declares the local public library
`masc.agent_core.llm_provider`, and `packages/agent_core/lib/dune` declares
`masc.agent_core` with a dependency on that local `llm_provider` library.
`lib/runtime/dune` and `lib/dune` depend on those exact public names.
The root Dune directory selection includes `packages`; `dune-project` states
that Agent execution is built from `packages/agent_core`, and `masc.opam`
declares no external Agent Core dependency or pin.

The candidate build paths use this workspace: `linux-x64-probe.yml` builds
`bin/main_eio.exe`.
These source declarations establish which implementation the build selects;
they are not a claim that the changed candidate has built or run.

## Validation scope

Standalone checks compile and execute the actual pure identity module against
its interface: validation, strict JSON roundtrip, duplicate/negative input
rejection, and original-ordinal validation and readback. This is actual-source
pure behavior evidence; it does not link the MASC runtime.

Authored native tests exercise the real provider/tool loop on fresh,
cooperative, and checkpoint entries; exact submitting response and invocation;
synthetic agent name versus host actor; missing actor; blank reported model
through presentation fallback; nested identity masking; a real pipeline with
registered and rejected ToolUse siblings sharing one ID and retained original
source ordinal;
immutable submit/reload; duplicate metadata without a review gate; actual
winning reviewer reply; and the evaluator identity a calibration row reads
back. OCaml syntax and whitespace checks are local source evidence. Native
linked tests, CI, installed binaries, and live producer/judge readback remain
unproved here.
