(** The model settings request as JSON. Both screens send it, and a save
    answers with the changes that take it back in the same spelling. *)

val changes_of_yojson : Yojson.Safe.t -> (Runtime_models_edit.change list, string) result
(** Read the list. A key a change does not have is refused, so a misspelt one
    is never taken as left out. *)

val change_to_yojson : Runtime_models_edit.change -> Yojson.Safe.t
(** {!changes_of_yojson} reads it back. *)

val job_to_yojson : Runtime_models_edit.job -> Yojson.Safe.t
(** What the file says of a job, with the keys and values of the change that
    states it. *)

val job_of_yojson : Yojson.Safe.t -> (Runtime_models_edit.job, string) result
(** Reads {!job_to_yojson} back. Every key has to be there. *)

val steps_field : Yojson.Safe.t -> string -> (Runtime_schema.order_step list, string) result
(** The steps an object lists under a key, each as a change writes it. *)

val step_to_yojson : Runtime_schema.order_step -> Yojson.Safe.t
(** One of the {!steps_field}. *)

val request_value_to_yojson : Runtime_schema.request_value -> Yojson.Safe.t
(** A value of a step's [request], as {!changes_of_yojson} takes it. *)

val refusal_to_yojson : Runtime_models_edit.refusal -> Yojson.Safe.t
(** What was refused and where, as typed fields. A step counts from 0. *)

val step_refusal_to_yojson : Runtime_models_edit.refusal -> Yojson.Safe.t
(** {!refusal_to_yojson} without the place, for a step that stands nowhere in
    the file. *)

val places_fields : Runtime_schema.step_place list -> (string * Yojson.Safe.t) list
(** [orders], [jobs] and [seats], each with the names of its own. *)

val refusal_text : Runtime_models_edit.refusal -> string
(** One English line for a log or a plain error field. *)
