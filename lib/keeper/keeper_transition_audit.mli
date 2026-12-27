(** Keeper Transition Audit — Structured audit trail.

    Records every decision point for observability and replay.

    All type definitions ([transition_record], [completed_turn_outcome], [completed_turn_record],
    [turn_fsm_transition_record]) and their pure converters live in
    {!Keeper_transition_audit_types}.  Re-exported here so callers can
    continue using [Keeper_transition_audit.transition_record] etc.
    without reaching into the types submodule. *)

(** {1 SSOT Types} *)
include module type of struct
  include Keeper_transition_audit_types
end

(** The outcome of a turn whose body raised. [Turn_cancelled] when the raise
    is a deliberate stop the owner or operator made (shutdown's
    [Keeper_owner_signals.Stop_active_child] or an operator interrupt, also
    inside Eio wrappers); [Turn_failed] for anything else, including a
    cancellation whose cause is unknown. *)
val completed_turn_outcome_of_raised : exn -> completed_turn_outcome

(** {1 In-memory Ring Buffer} *)

(** Record a transition in the per-keeper ring buffer (last 50). *)
val record_transition :
  keeper_name:string -> transition_record -> unit

(** Retrieve recent transitions for a keeper, newest first. *)
val recent_transitions :
  keeper_name:string -> limit:int -> transition_record list

(** {1 Transition log}

    [MASC_KEEPER_TRANSITION_LOG] names a file that receives one JSON line for
    every lifecycle transition, completed turn and turn state change. While it
    is unset, none of them is written to disk. *)

val record_completed_turn :
  keeper_name:string -> completed_turn_record -> unit

val record_turn_fsm_transition :
  keeper_name:string -> turn_fsm_transition_record -> unit

module For_testing : sig
  val reset_state : unit -> unit

  val observe_append_failure : site:string -> exn -> unit
end
