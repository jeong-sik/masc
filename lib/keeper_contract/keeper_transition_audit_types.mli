(** Structured transition audit record types and JSON serializers. *)

type transition_outcome =
  | Transition_applied

val transition_outcome_to_string : transition_outcome -> string
val transition_outcome_of_string : string -> transition_outcome option
(** Strict inverse of {!transition_outcome_to_string}; the timeline reader
    shows an undecodable stored word as unknown rather than applied. *)

type transition_record =
  { events_fired : Keeper_state_machine.event list
  ; selected_event : Keeper_state_machine.event
  ; prev_phase : Keeper_state_machine.phase
  ; new_phase : Keeper_state_machine.phase
  ; transition_outcome : transition_outcome
  ; wall_clock_at_decision : float
  }

val to_json : transition_record -> Yojson.Safe.t

type completed_turn_outcome =
  | Turn_substantive
  | Turn_deferred
  | Turn_rested
  | Turn_failed
  | Turn_cancelled
      (** Stopped on purpose before it ended: server shutdown or an operator
          interrupt. Not a failure of the turn. *)

val completed_turn_outcome_to_string : completed_turn_outcome -> string
(** Label shared by the audit record and the terminal turn span. *)

type turn_wake =
  | Proactive_tick
  | Woken of string list
  | Chat_request

val wake_kind_and_stimuli : turn_wake -> string * string list
(** The operator-facing kind and stimulus labels. [Woken []] records a wake
    whose source supplied no stimuli. *)

type completed_turn_record =
  { turn_id : int
  ; started_at : float
  ; ended_at : float
  ; outcome : completed_turn_outcome
  ; wake : turn_wake option
      (** [None] means the audit row has no decodable wake observation. *)
  }

type fsm_action =
  | Fsm_initial
  | Fsm_action of Turn_fsm.transition_action

val fsm_action_to_string : fsm_action -> string
val fsm_action_of_string : string -> fsm_action option
(** Strict inverse of {!fsm_action_to_string} over the turn FSM action
    enumeration plus the initial marker. *)

type turn_fsm_transition_record =
  { turn_fsm_turn_id : int
  ; turn_fsm_prev_state : string
  ; turn_fsm_new_state : string
  ; turn_fsm_action : fsm_action
  ; turn_fsm_stop_signaled_before : bool option
  ; turn_fsm_stop_signaled_after : bool option
  ; turn_fsm_wall_clock_at : float
  }

val completed_turn_to_json : completed_turn_record -> Yojson.Safe.t
val turn_fsm_transition_to_json : turn_fsm_transition_record -> Yojson.Safe.t
val turn_fsm_transition_of_json :
  Yojson.Safe.t -> (turn_fsm_transition_record, string) result
(** Strict inverse of {!turn_fsm_transition_to_json}. All current fields are
    required; duplicate, unknown, missing, or ill-typed fields fail closed. *)

val completed_turn_of_json : Yojson.Safe.t -> completed_turn_record option
