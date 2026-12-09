(** Goal document values, codecs and schema rejection, without store effects. *)

type goal = {
  id : string;
  criterion_revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
  due_date : string option;
  priority : int;
  phase : Goal_phase.t;
  last_review_note : string option;
  last_review_at : string option;
  created_at : string;
  updated_at : string;
}

type criterion = Criterion of {
  revision : string;
  title : string;
  measure : Goal_measure.t;
  procedure : string;
}

type actor_kind =
  | Actor_human
  | Actor_keeper
  | Actor_verification

type phase_cause =
  | Cause_criterion_edit
  | Cause_request_complete
  | Cause_proof_proven
  | Cause_proof_refuted
  | Cause_confirm_completion
  | Cause_drop
  | Cause_reopen
  | Cause_pause
  | Cause_resume
  | Cause_block
  | Cause_unblock

type event_kind =
  | Created
  | Updated
  | Phase
  | Edited
  | Proof_reopened
  | Criterion_reviewed
  | Measured

type pending_event = {
  event_id : string;
  goal_id : string;
  store_revision : int;
  recorded_at : string;
  kind : event_kind;
  payload : Yojson.Safe.t;
}

type state = {
  version : int;
  updated_at : string;
  goals : goal list;
  pending_events : pending_event list;
}

type schema_rejection = { field : string; detail : string }

val criterion_of_goal : goal -> criterion
val criterion_equal : criterion -> criterion -> bool
val criterion_to_yojson : criterion -> Yojson.Safe.t
val criterion_of_yojson : Yojson.Safe.t -> (criterion, string) result

val actor_kind_to_string : actor_kind -> string
val actor_kind_of_string : string -> (actor_kind, string) result

val phase_cause_of_action : Goal_phase.action -> phase_cause
val phase_cause_to_string : phase_cause -> string
val phase_cause_of_string : string -> (phase_cause, string) result

val phase_event_fields :
  previous:goal ->
  goal:goal ->
  actor:string ->
  actor_kind:actor_kind ->
  cause:phase_cause ->
  (string * Yojson.Safe.t) list
(** Canonical self-contained fields every [goal_phase] row carries:
    [phase], [resume_phase], [previous_phase], [previous_resume_phase],
    [criterion_revision], [actor], [actor_kind], and [cause]. *)

val event_kind_to_string : event_kind -> string
val pending_event_to_yojson : pending_event -> Yojson.Safe.t
val goal_to_yojson : goal -> Yojson.Safe.t

val state_to_yojson : state -> Yojson.Safe.t
val state_of_yojson : Yojson.Safe.t -> (state, schema_rejection) result
(** Decode Goals and pending events in order, retaining the first rejected
    member or containing location and its detail. *)

val validate_state_json : Yojson.Safe.t -> (unit, string) result
(** Render the same schema rejection for the public setup validator. *)

val min_priority : int
val max_priority : int

val priority_in_range : int -> bool
(** Whether an int is a Goal priority: {!min_priority} (listed first) to
    {!max_priority}. A decoded row and a store write outside it are refused. *)
