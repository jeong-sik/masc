(** A question the author output drafts, read as the author schema gives
    it, and the check that decides whether it is posed (RFC operator-quiz
    §4.9 Compose, step 3). *)

module Event = Operator_quiz_event

type mode = Single | Multi | Text  (** [Text]: a question answered in words *)

type choice = { choice_id : string; label : string }

type t = {
  note_id : string;
  header : string;
  prompt : string;
  explanation : string;  (** The teaching note kept with the key, never in the ask. *)
  mode : mode;
  choices : choice list;
  key : string list;
  rubric : string list;
}

val of_json : Yojson.Safe.t -> (t, string) result
(** A question may name a note. It cannot supply its own topic, evidence
    or review item. *)

val check :
  t ->
  notes:Operator_quiz_note.t list ->
  eligible:(string -> bool) ->
  (Operator_quiz_note.t, string) result
(** Check the format and resolve the question to a note from this request.
    A re-ask must still be eligible at delivery. *)

val item_id : session_id:string -> index:int -> string
(** ["i-"] and the first 16 hex digits of the SHA-256 of
    [<session_id>/<index>]: the item a new question starts. *)

val posed :
  t ->
  session_id:string ->
  ask_id:string ->
  question_id:string ->
  item_id:string ->
  Operator_quiz_note.t ->
  Event.Posed.t
(** The question as the ask shows it, with its key. A choice question keeps
    its mode and choices and allows no free text. A text question is asked
    as [single] with no choices and allowed free text, because an ask has no
    text mode, and keeps its rubric as the key. *)
