(** One appraisal that the server asks for: the grade of a finished goal, how
    much one of its tasks belongs to it, or the weights of its tasks. *)

type t = private {
  id : string;
  mark : string;  (** The digest of all that was sent. *)
  sent : Yojson.Safe.t;  (** As it was sent, kept until it is judged. *)
  listed : Yojson.Safe.t;
      (** The request to the host's model: the prompt, the stage it answers
          and the schema of the answer. The goal, the task and the input stay
          out of it. *)
  bytes : int;  (** Of [listed], as the listing writes it. *)
}

val read : Yojson.Safe.t -> (t, string) result
(** Refused: a missing, unknown or repeated field, a blank text, a [task_id]
    on another stage than [relation], and what {!kept_text} refuses. *)

val record : Yojson.Safe.t -> Yojson.Safe.t
(** What is kept of a waiting request, from what was sent. *)

val fields :
  ?optional:string list -> string -> string list -> Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result
(** [fields ~optional label required value]: the fields of a closed object. *)

val text : (string * Yojson.Safe.t) list -> string -> (string, string) result
(** The non-blank text of a field. *)

val kept_text : Yojson.Safe.t -> (string, string) result
(** The text of a record. Refused when it would not read back, so that a
    worker started later can read all that this one kept. *)
