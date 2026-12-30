(** Keeper Hooks (AGENT_CORE bridge) — runtime telemetry, cost ledger, and
    pre-/post-tool observation factory.

    Bridges AGENT_CORE [Agent_core.Hooks] callbacks with MASC's keeper accounting:
    records AGENT_CORE-reported usage/cost with explicit unknowns, records
    Otel_metric_store metrics, and records tool timing without making an
    execution decision.
    Concrete provider/model identity remains AGENT_CORE-owned; keeper-facing
    projections use neutral runtime lanes.  The [make_hooks] entry point
    wires every callback used by the keeper runtime turn loop. *)

(** {1 Runtime-lane normalisation} *)

val resolve_after_turn_model :
  keeper_name:string -> response:Agent_core.Types.api_response -> string
(** Return the neutral runtime lane after a turn completes; emits quality
    metrics when AGENT_CORE omits [response.model] or returns a selector alias,
    without exposing concrete model identity. *)

(** {1 Usage-trust classification}

    Cost ledger trusts a usage record only when the provider, telemetry
    and counters are mutually consistent.  Anomalies (impossible token
    counts, missing fields) are demoted so downstream pricing and
    accounting can opt out of mis-reported numbers. *)

val classify_usage_trust :
  ?usage:Agent_core.Types.api_usage ->
  unit -> Keeper_usage_trust.t
(** Validate objective non-negative usage-counter invariants.  A usage
    record without any token evidence (e.g. cost-only) is [Usage_missing],
    as {!Keeper_hooks_agent_core_response.usage_missing_of_usage} says, and
    never [Usage_trusted]. *)

(** {1 Cost ledger}

    [cost_status] and its converters, the log lines and the label names. *)
include module type of Keeper_hooks_agent_core_types

(** {1 Tool execution summary}

    {!type:tool_execution_summary} and its builder come with the include above. *)

val record_keeper_tool_duration_metric :
  keeper_name:string -> tool_execution_summary -> unit
(** Emit the per-tool duration histogram for the summary. *)

(** {1 Cost emit source} *)

val cost_emit_source_metric : string
(** Otel_metric_store metric for the cost-emit source label. *)

val classify_cost_usd_source :
  usage_missing:bool -> cost_usd:float option -> string
(** Classify the source of the emitted cost number for telemetry.
    Invalid charges are unreported. Missing usage takes precedence. *)

val record_cost_emit_source : String.t -> unit
(** Bump the [cost_emit_source_metric] for the given source label. *)

val cache_miss_input_tokens :
  input_tokens:int ->
  cache_creation_input_tokens:int -> cache_read_input_tokens:int -> int
(** Input excluding cache reads and cache creation. Invalid negative counts
    remain observable; this is not total non-cached input. *)

type append_failure = Keeper_hooks_agent_core_cost_events.append_failure =
  | Append_declined
  | Append_raised of string

val emit_cost_event :
  masc_root:string ->
  agent_name:string ->
  task_id:string option ->
  trace_id:string ->
  keeper_turn_id:int ->
  agent_core_turn_ordinal:int ->
  model:string ->
  input_tokens:int ->
  output_tokens:int ->
  cost_usd:float option ->
  usage_projection:Cost_ledger.usage_projection ->
  ?operation_id:Keeper_operation_id.t ->
  ?response_id:string ->
  ?runtime_attempt:(string * string * int) ->
  ?conversation:(string * Keeper_usage_resolution.cumulative_position) ->
  ?spend_observation:Keeper_spend_observation.t ->
  ?vendor_total_tokens:int ->
  ?resolution_status:Keeper_usage_resolution.status ->
  ?cache_creation_input_tokens:int ->
  ?cache_read_input_tokens:int ->
  ?usage_missing:bool ->
  ?usage_trust:Keeper_usage_trust.t ->
  ?telemetry:Agent_core.Types.inference_telemetry -> unit -> (unit, append_failure) result
(** Append a structured cost-ledger event to [costs/YYYY-MM/DD.jsonl]. [Ok]
    means the row is in the file; a failure is logged and counted already. *)

val broadcast_resolved_turn_complete :
  keeper_name:string ->
  turn:int ->
  tool_calls_made:int ->
  total_turns:int ->
  usage_resolution:Keeper_usage_resolution.t ->
  wire_prompt_tokens:(int * int) option ->
  unit
(** [wire_prompt_tokens] is the turn's summed wire [(cache_n, prompt_n)]
    (llama-server, Ollama), [None] when no response reported both. It fills
    the event's [cache_n] / [prompt_n], so the turn line is whole even for a
    reader that joined mid-turn. *)


(** {1 Hook factory} *)

type tool_stream_observation =
  | Attempt_effect of Keeper_provider_attempt_effect.t
      (** The candidate's own effect reading before the host settles this
          turn. It carries no tool arguments or provider text. *)
  | Runtime_attempt_started of
      { runtime_id : string
      ; lane_attempt_index : int
      ; checkpoint_owner : Runtime_execution.checkpoint_owner
      }
      (** The turn driver resolved this exact lane candidate and is about to
          dispatch it. This is the attempt boundary for streamed occurrences;
          assignment ids and provider message ids are not substitutes. *)
  | Turn_collected of
      { turn : int
      ; tool_source_map : Agent_core.Hooks.admitted_tool_source_map
      }
      (** Agent Core retained the exact pre-admission mapping before tools run. *)
  | Turn_restored of
      { turn : int
      ; response : Agent_core.Types.api_response
      ; tool_source_map : Agent_core.Hooks.admitted_tool_source_map
      }
      (** A new process restored this turn from the durable execution journal
          before its tools run. [response] and [tool_source_map] are the
          journaled admitted response and admission; no streamed block backs
          them. *)
  | Client_reported of
      { attempt : Runtime_attempt.t
      ; event : Keeper_client_event.t
      }
      (** An official client's report, with the exact dispatch that made it.
          Consumers stamp the current stream scope on receipt. *)
  | Turn_closed_without_sources of { turn : int }
      (** A producer without a pre-admission sidecar completed the turn. Its
          calls without an explicit producer receipt stay delivery-only;
          no ordinal or provider-id guess may attach a canonical execution. *)

type tool_result_commit_policy = Require_commit | Observe_commit
(** A chat delivery requires its tool receipt. Autonomous visibility observes
    committed receipts without making a failed observation stop execution. *)

(** [observation_token] is captured for registry callbacks. Omission disables
    registry turn observation; it never adopts a currently active turn. *)
val make_hooks :
  ?operation_id:Keeper_operation_id.t ->
  ?preview:Keeper_turn_preview.writer ->
  ?tool_reach:(string -> Keeper_tool_reach.t option) ->
  ?observation_token:Keeper_turn_observation_token.t ->
  config:Workspace.config ->
  meta_ref:Keeper_meta_contract.keeper_meta ref ->
  turn_ctx_cell:Keeper_tool_call_log.turn_ctx_cell ->
  trace_id:string ->
  keeper_turn_id:int ->
  ?on_tool_stream_observation:(tool_stream_observation -> unit) ->
  ?current_runtime_attempt:(unit -> (string * string * int) option) ->
  ?current_attempt_usage:(unit -> Keeper_hooks_agent_core_response.attempt_usage option) ->
  ?on_after_turn_response:(response:Agent_core.Types.api_response -> unit) ->
  ?on_agent_core_response_usage:(task_id:string option -> response_id:string -> ordinal:int -> model:string ->
                                 Keeper_usage_resolution.sample option -> unit) ->
  ?attribute_tool_input:(tool_name:string -> Yojson.Safe.t -> Agent_observation.attribution) ->
  ?on_tool_executed:Keeper_hooks_agent_core_tool_call.on_executed ->
  ?tool_result_commit_required:(unit -> bool) ->
  ?on_tool_result_ready:Keeper_hooks_agent_core_tool_call.on_result_ready ->
  ?trajectory_acc:Trajectory.accumulator ->
  unit -> Agent_core.Hooks.hooks
(** Build the [Agent_core.Hooks.hooks] record used by the keeper turn loop:
    passive pre-tool timing, post-tool accounting, idle detection, and
    trajectory hooks wired together. [on_tool_stream_observation] reports an
    exact Agent Core admission mapping or an unavailable-sidecar turn close
    without conflating those states.
    [on_tool_executed] receives the same progress fingerprints used for
    persistence, computed before applying visibility rules to the observed
    output text.
    [attribute_tool_input] captures attribution once before the canonical tool
    row commits. Its presence makes that commit required; failure is propagated.
    The later observer receives the identical immutable observation. Omission
    means this factory caller has no attribution producer, not a pathless fact.
    [on_after_turn_response] observes each provider turn's assistant
    response right after the turn ordinal is recorded. [on_tool_result_ready]
    runs only after the exact tool-call log
    row is synchronously committed and carries the provider call id, Agent
    Core occurrence coordinates, and canonical execution id written to that
    row. [tool_result_commit_required] makes log-commit failure strict only for
    the active producer contract; official-client delivery-only attempts remain
    best effort. Cost remains part of post-turn observation. *)
