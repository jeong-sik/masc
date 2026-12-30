(** Keeper_unified_turn_types — pure helpers extracted from
    Keeper_unified_turn (3020 LoC godfile).

    Holds [unit -> Yojson] and JSON projection helpers used by the
    unified keeper turn loop. State-touching orchestration stays in
    Keeper_unified_turn. Re-included by it so existing callers continue
    to use [Keeper_unified_turn.<name>] unchanged. *)

(** One candidate the runtime walk attempted and that ended in an error.
    [runtime_id] is the candidate's own id as the walk named it, never the
    lane it was routed under. [dispatch] says whether the candidate's provider
    or client was invoked: a [Rejected_before_dispatch] entry is the walk's
    own refusal (a candidate missing from the runtime table, a tool surface
    the candidate cannot carry, a provider config it cannot dispatch under),
    and its error is not that candidate's answer. *)
type runtime_attempt_error =
  { runtime_id : string
  ; dispatch : Keeper_attempt_dispatch.t
  ; error : Agent_core.Error.t
  }

val last_dispatched_runtime : runtime_attempt_error list -> string option
(** The last candidate the walk actually called, or [None] when no call
    was dispatched. A refusal before dispatch cannot replace a prior call. *)

(** Immutable per-turn accumulator that replaces the casual [ref] cells
    previously threaded through [run_keeper_cycle] and the retry loop. *)
type turn_state =
  { manifest_seq : int
  ; last_execution : Keeper_turn_runtime_budget.runtime_execution option
  ; degraded_retry_settled : Keeper_agent_result.turn_settlement option
    (** The verdict this turn's receipt recorded, carried up so the decision
        record reports what the receipt reported instead of deciding again
        (#37376). Absent on a turn that never reached [finalize]. *)
  ; deferred_runtime_lane : Keeper_walk_order.deferred_runtime_lane option
  ; failure_reason : Keeper_turn_fsm.failure_reason option
  ; runtime_attempt_errors : runtime_attempt_error list
    (** Every candidate the runtime walk attempted and that ended in an
        error this turn, in walk order, each with its own error and dispatch
        disposition. [last_execution] and [deferred_runtime_lane] both name
        the lane the turn was budgeted under, whose walk can dispatch a
        different candidate first when the head rests; this list is the only
        record of which candidates the walk actually reached. Empty until a
        candidate errors. *)
  ; lane_terminal_error : Keeper_lane_walk.lane_terminal_error option
    (** The candidate error the runtime walk returned as the lane's error,
        with the candidate that produced it. [None] when the walk never
        returned a candidate's error (no candidate was walked, or the turn
        failed outside the walk). Its origin can differ from the last
        dispatched candidate: on an exhausted lane a typed context overflow
        observed earlier outranks a later recoverable error. *)
  }

val require_last_execution_for_finalize :
  keeper_name:string ->
  turn_state ->
  (Keeper_turn_runtime_budget.runtime_execution, Agent_core.Error.t) result

(** The runtime a "keeper cycle FAILED" report names. *)
type keeper_cycle_failed_runtime =
  | Dispatched_candidate of string
    (** The last candidate whose provider or client was invoked and that
        errored. Chosen only from [Dispatched] attempt errors; a refusal the
        walk made before dispatch never names a candidate here. *)
  | No_candidate_dispatched
    (** No candidate's provider or client was invoked, so there is no
        candidate to name. Rendered as ["none"]; the lane is still reported
        separately, and pre-dispatch refusals stay in the attempt list. *)

(** The candidate whose error the lane returned as its own. *)
type keeper_cycle_failed_terminal_origin =
  | Terminal_error_from of
      { runtime_id : string
      ; attempt : int
      }
    (** The walk returned this candidate's error. It can be an earlier
        candidate than the one the walk ended on. *)
  | Terminal_error_not_from_a_candidate
    (** The walk returned no candidate's error. Rendered as ["none"]. *)

(** Which runtime a "keeper cycle FAILED" report should name, the lane it
    was budgeted under, which candidate the reported error came from, and
    what the (possibly different) next-attempt hint is. See
    [keeper_cycle_failed_runtime_attribution]. *)
type keeper_cycle_failed_runtime_attribution =
  { reported_runtime : keeper_cycle_failed_runtime
    (** The last candidate that actually dispatched and failed this cycle,
        taken from the attempt list — never from the execution record and
        never from a pre-dispatch refusal. *)
  ; lane_runtime_id : string
    (** The assignment this cycle was budgeted under: the deferring
        assignment when the cycle took a deferred suffix, otherwise
        [execution.runtime_id]. Distinct fact from [reported_runtime]. *)
  ; deferred_next_runtime_id : string
    (** The runtime a same-turn deferral queued for the *next* cycle, or
        ["none"] when no deferral occurred. Distinct fact from
        [reported_runtime]; never conflate the two into one field. *)
  ; terminal_error_origin : keeper_cycle_failed_terminal_origin
    (** The candidate whose error the lane returned. Distinct fact from
        [reported_runtime]: the two differ when an earlier candidate's error
        outranked the last candidate's. *)
  ; attempts : runtime_attempt_error list
    (** Every candidate that errored, dispatched or refused, in walk
        order. *)
  }

val terminal_error_origin :
  Keeper_lane_walk.lane_terminal_error option -> keeper_cycle_failed_terminal_origin

(** [keeper_cycle_failed_runtime_attribution ~entry_deferred_runtime_lane
    ~deferred_runtime_lane ~lane_runtime_id ~runtime_attempt_errors
    ~lane_terminal_error] resolves the runtime a failure report should name.
    [entry_deferred_runtime_lane] is the suffix this cycle was started on, if
    any; its [assignment_id] is the reported lane, because the execution of
    such a cycle is keyed by the suffix's first runtime. Without one,
    [lane_runtime_id] (typically [execution.runtime_id]) names the assignment
    this cycle was budgeted under, not necessarily the concrete candidate
    [Keeper_lane_walk.run] actually dispatched: a lane keyed by one
    runtime id walks a different candidate first when the head rests or a
    deferred suffix starts elsewhere. The reported runtime is the last [Dispatched] entry of
    [runtime_attempt_errors]; with no dispatched entry it is
    [No_candidate_dispatched]. The lane id is never substituted for a
    candidate. [deferred_runtime_lane] only supplies
    [deferred_next_runtime_id]; [lane_terminal_error] only supplies
    [terminal_error_origin]. *)
val keeper_cycle_failed_runtime_attribution :
  entry_deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option ->
  deferred_runtime_lane:Keeper_walk_order.deferred_runtime_lane option ->
  lane_runtime_id:string ->
  runtime_attempt_errors:runtime_attempt_error list ->
  lane_terminal_error:Keeper_lane_walk.lane_terminal_error option ->
  keeper_cycle_failed_runtime_attribution

(** Log rendering of [keeper_cycle_failed_runtime]: the candidate id, or
    ["none"] for [No_candidate_dispatched]. *)
val keeper_cycle_failed_runtime_to_string : keeper_cycle_failed_runtime -> string

(** Log rendering of [keeper_cycle_failed_terminal_origin]:
    ["<runtime_id>#<attempt>"], or ["none"] for
    [Terminal_error_not_from_a_candidate]. *)
val keeper_cycle_failed_terminal_origin_to_string :
  keeper_cycle_failed_terminal_origin -> string

(** Log rendering of the attempt list:
    ["[<runtime_id>@<dispatch>=<error preview>, ...]"], in walk order, where
    [<dispatch>] is [Keeper_attempt_dispatch.to_string]. *)
val runtime_attempt_errors_to_string : runtime_attempt_error list -> string

(** What stands before the error text of a failed turn when its walk failed on
    more than one candidate: ["8 candidates failed (not_signed_in 7, no_quota
    1); the turn ended on: "], the causes by {!Keeper_request_failure.Failure_kind},
    the most frequent first. [""] when one candidate failed or none, and when
    the turn did not end on a candidate's error. *)
val walk_causes_prefix :
  lane_terminal_error:Keeper_lane_walk.lane_terminal_error option ->
  runtime_attempt_errors:runtime_attempt_error list ->
  string

val turn_event_bus_manifest_status :
  coverage:Turn_fsm_laws.ToolBus.coverage ->
  Keeper_turn_runtime_budget.turn_event_bus_summary -> string

val turn_event_bus_manifest_decision :
  coverage:Turn_fsm_laws.ToolBus.coverage ->
  Keeper_turn_runtime_budget.turn_event_bus_summary -> Yojson.Safe.t

(** [registry_failure_reason_of_terminal_reason terminal ~raw_error
    ~terminal_error_origin] maps a [Keeper_turn_terminal.t] disposition to
    the corresponding [Keeper_registry.failure_reason], or [None] for benign
    terminals. A typed effect keeps its review reason and original code.
    The display detail uses [Keeper_types_profile.short_preview]. Only the
    candidate named by [terminal_error_origin] is recorded as the runtime
    whose error ended the turn. *)
val registry_failure_reason_of_terminal_reason :
  ?core_error:Agent_core.Error.t ->
  Keeper_turn_terminal.t ->
  raw_error:string ->
  terminal_error_origin:keeper_cycle_failed_terminal_origin ->
  Keeper_registry.failure_reason option

(** Tracker for matching ToolCalled/ToolCompleted event pairs within a
    single keeper turn. The value is an immutable accumulator; every
    operation returns an updated tracker. *)
type turn_tool_event_tracker

val create_turn_tool_event_tracker : unit -> turn_tool_event_tracker
val turn_tool_event_integrity_error :
  turn_tool_event_tracker -> Agent_core.Error.t option
val turn_tool_completed_count : turn_tool_event_tracker -> int

(** Only a call or a matched completion advances the aggregate FSM.
    All completions remain counted for diagnostics. *)
val record_turn_tool_event :
  keeper_name:string ->
  turn_tool_event_tracker ->
  Agent_core.Event_bus.event ->
  turn_tool_event_tracker * Turn_fsm_laws.ToolBus.event option

