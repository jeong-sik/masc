(** The public part of a study note, bound to one question in an operator
    ask. A quiz can cite multiple records in the same note. *)
type t = {
  question_id : string;
  topic : string;
  summary : string;
  quotes : string list;
}

val fields : t list -> (string * Yojson.Safe.t) list
(** An empty list omits [study_notes] so an ordinary ask keeps its identity. *)

val validate : question_ids:string list -> t list -> (unit, string) result
(** A nonempty book must supply a topic, summary and evidence for each question. *)

val read : question_ids:string list -> Yojson.Safe.t -> (t list, string) result
(** Read an ask's optional [study_notes]. If present, every question must
    have a section in question order. Fields are closed. *)
