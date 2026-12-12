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
  measurement_revision_bound : int option;
}

type schema_rejection = { field : string; detail : string }

val criterion_of_goal : goal -> criterion
val criterion_equal : criterion -> criterion -> bool
val criterion_to_yojson : criterion -> Yojson.Safe.t
val criterion_of_yojson : Yojson.Safe.t -> (criterion, string) result

val event_kind_to_string : event_kind -> string
val pending_event_to_yojson : pending_event -> Yojson.Safe.t
val pending_event_of_yojson : Yojson.Safe.t -> (pending_event, schema_rejection) result

val is_pending_event_id : string -> bool
(** Whether a string may stand as a pending event's [event_id] or [goal_id]:
    it is not empty. {!pending_event_of_yojson} reads these ids by it, and a
    reader that keeps them must take back every id it was given. *)

val goal_fields : goal -> (string * Yojson.Safe.t) list
(** The members of {!goal_to_yojson}, in order. *)

val goal_to_yojson : goal -> Yojson.Safe.t
val goal_of_yojson : Yojson.Safe.t -> (goal, schema_rejection) result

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
