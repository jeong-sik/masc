(** Pure Turn FSM — the agent turn-cycle state machine, independent of Keeper.

    States, reasons, and the transition matrix only; no telemetry/audit/metrics
    emission (that glue lives in [Keeper_turn_fsm], which [include]s this module).
    Dependency direction is Keeper -> Turn, never the reverse.

    Formal contract: [proofs/turn_fsm/TurnFsmLaws.v], extracted to
    [Turn_fsm_laws]. State classification and the transition matrix delegate
    directly to the proved Rocq definitions without PPX preprocessing. *)

type cancel_reason =
  | Cancelled_supervisor_stop
      (** Operator/supervisor requested keeper shutdown. *)
  | Cancelled_external
      (** Parent fiber or enclosing switch cancelled the turn without a
          Keeper supervisor stop signal. *)
  | Cancelled_provider_timeout
      (** Underlying provider (CLI subprocess or HTTP) timed out
          past the cooperative-cancel deadline. *)
  | Cancelled_input_required
      (** Agent paused to request human input (InputRequired). *)

type failure_reason =
  | Failure_runtime_unavailable of {
      base : string;
      resolved : string option;
    }
  | Failure_provider_error of { kind : string; detail : string }
  | Failure_receipt_lost of {
      primary_error : string;
      fallback_path : string option;
    }
  | Failure_runtime_error of string
  | Failure_unexpected_exception of {
      exn : string;
      backtrace : string option;
    }

(** Turn FSM states.  See [docs/spec/04-turn-lifecycle.md]. *)
type _ turn_state =
  | Idle : [`Idle] turn_state
  | Phase_gating : [`Phase_gating] turn_state
  | Runtime_routing : [`Runtime_routing] turn_state
  | Awaiting_provider : [`Awaiting_provider] turn_state
  | Streaming : [`Streaming] turn_state
  | Awaiting_tool_result : [`Awaiting_tool_result] turn_state
  | Completing : [`Completing] turn_state
  | Done : [`Done] turn_state
  | Failed : failure_reason -> [`Failed] turn_state
  | Cancelled : cancel_reason -> [`Cancelled] turn_state

val cancel_reason_label : cancel_reason -> string
val failure_reason_label : failure_reason -> string
val to_tla_symbol : _ turn_state -> string
val turn_state_label : _ turn_state -> string

val pp_failure_reason : Format.formatter -> failure_reason -> unit
type transition_action =
  | StartTurn
  | PhaseGateSkip
  | PhaseGateOk
  | RuntimeRouted
  | RuntimeUnavailable
  | ProviderResponded
  | ProviderTimeout
  | StreamYieldsTool
  | ToolReturned
  | ToolTimeout
  | StreamComplete
  | FinishTurn
  | ReceiptLost
  | ProviderError
  | GenericFail
  | SupervisorRequestsStop
  | HonorStopSignal
  | TerminalStutter
(** Runtime image of the proved [Turn_fsm_laws.transition_action] set. *)

(** Every [transition_action] constructor, sourced from the proved
    [Turn_fsm_laws.all_transition_actions] enumeration;
    [transition_action_label] is exhaustive, so a new constructor fails to
    compile there before it can be missed here. *)
val all_transition_actions : transition_action list

val transition_action_label : transition_action -> string

type transition_context = {
  stop_signaled_before : bool;
  stop_signaled_after : bool;
}
(** Orthogonal stop-signal state for a transition.  Mirrors the
    [stop_signaled] state carried by [proofs/turn_fsm/TurnFsmLaws.v]. *)

type any_state = Any : _ turn_state -> any_state
val any_state_tla_symbol : any_state -> string

type transition_violation = {
  from_state : any_state;
  to_state : any_state;
}
(** An edge [classify_transition] finds no allowed action for. *)

val transition_violation_reason : string
(** The reason logs give for every [transition_violation]: the edge is not
    in the proved turn-FSM transition relation. *)

val classify_transition :
  ?ctx:transition_context ->
  from_state:_ turn_state ->
  to_state:_ turn_state ->
  unit ->
  transition_action option
(** Return the transition action represented by an OCaml state edge, if the
    edge is allowed by the keeper-turn FSM contract. *)

val assert_transition_allowed :
  ?ctx:transition_context ->
  from_state:_ turn_state ->
  to_state:_ turn_state ->
  unit ->
  (transition_action, transition_violation) result

val all_symbols : string list
val active_symbols : string list
val terminal_symbols : string list
val idle_symbols : string list

val is_active : _ turn_state -> bool
val is_terminal : _ turn_state -> bool
val is_idle : _ turn_state -> bool
