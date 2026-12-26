(** A question the author output drafts, read as the author schema gives
    it, and the check that decides whether it is posed (RFC operator-quiz
    §4.9 Compose, step 3). *)

module Event = Operator_quiz_event

type mode = Single | Multi | Text  (** [Text]: a question answered in words *)

type choice = { choice_id : string; label : string }

(** One source a draft cites, as the author wrote it. *)
type cited = { kind : string; source_id : string; pin : string; quote : string }

type t = {
  topic : string;
  header : string;
  prompt : string;
  explanation : string;  (** The teaching note kept with the key, never in the ask. *)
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
(** Check the choices, text, mode, membership of [reask_of] in [known]
    and every citation. A draft needs a teaching note and at least one
    source. A record in [material] must match the kind, grant and pin,
    and contain the exact quote in its title or text. A repeated question
    may instead cite one of the item's earlier sources with the same
    kind, grant, pin and quote. *)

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
