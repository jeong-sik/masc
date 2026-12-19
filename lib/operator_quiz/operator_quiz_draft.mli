(** A question the author output drafts, read as the author schema gives
    it, and the check that decides whether it is posed (RFC operator-quiz
    §4.9 Compose, step 3). The OCaml form of [check_draft] and the posing
    step of [_deliver_drafts] in [quiz_flow.py]. *)

module Event = Operator_quiz_event

type mode = Single | Multi | Text  (** [Text]: a question answered in words *)

type choice = { choice_id : string; label : string }

(** One source a draft cites, as the author wrote it. *)
type cited = { kind : string; source_id : string; pin : string; quote : string }

type t = {
  topic : string;
  header : string;
  prompt : string;
  mode : mode;
  choices : choice list;
  key : string list;
  rubric : string list;
  sources : cited list;
  reask_of : string option;  (** the item this question asks again *)
}

val of_json : Yojson.Safe.t -> (t, string) result
(** A draft with every field the author schema requires, of its type.
    Keys the schema does not name are ignored, as Python ignored them. The
    error is the detail of the shape refusal: a missing key in quotes, as
    Python's [KeyError] gave it, or the field and the type it lacks. *)

type checked = { sources : Addon_records.Source.t list; reask : string option }

val check :
  t ->
  material:Addon_records.Material.t list ->
  known:(string -> Operator_quiz_grading.item option) ->
  (checked, string) result
(** The checked sources and the item the draft asks again, or why it is
    dropped, in [quiz_flow.py]'s words and order: repeated choice ids, a
    blank text, the shape of its mode, a [reask_of] that names no item in
    [known], and each source. A source is the record of [material] it
    names by kind, grant and pin, whose text or title holds the quote as it
    stands; or, for a question asked again, one of that item's earlier
    sources with the same kind, grant, pin and quote. *)

val item_id : session_id:string -> index:int -> string
(** ["i-"] and the first 16 hex digits of the SHA-256 of
    [<session_id>/<index>]: the item a new question starts. *)

val posed :
  t ->
  session_id:string ->
  ask_id:string ->
  question_id:string ->
  item_id:string ->
  Addon_records.Source.t list ->
  Event.Posed.t
(** The question as the ask shows it, with its key. A choice question keeps
    its mode and choices and allows no free text. A text question is asked
    as [single] with no choices and allowed free text, because an ask has no
    text mode, and keeps its rubric as the key. *)
