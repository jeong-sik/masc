(** The operator quiz's events, one JSON line each in its log. Events and
    their fields are closed sets: a line with an unknown event or field, or
    a field of another shape, is refused with the words [quiz_log.py] used.
    {!to_json} keeps the key order the Python worker wrote, so a line
    written here is byte for byte the Python line for the same event. *)

module Grant = Addon_records.Grant
module Source = Addon_records.Source
open Operator_quiz_parts

type fields = (string * Yojson.Safe.t) list
(** A JSON object's fields, in the order written. *)

module Session_opened : sig
  type t = {
    session_id : string;
    action_request_id : string;
    questions : int;  (** at least 1 *)
    grants : Grant.t list;  (** at least one, no source named twice *)
    language : string;
    opened_at : float;
  }
end

(** One delivered read result, kept whole under [pages/] by its digest. *)
module Material_read : sig
  type t = { session_id : string; request_id : string; digest : string }
end

(** An exact request; its body is kept under [requests/] by [digest]. *)
module Exact_requested : sig
  type t = { session_id : string; request_id : string; output : Exact_output.t; digest : string }
end

(** The history an author request was written with, apart from its wire body. *)
module Author_context_recorded : sig
  type t = { session_id : string; request_id : string; history_scope : History_scope.t }
end

module Posed : sig
  type t = {
    session_id : string;
    ask_id : string;
    question_id : string;
    item_id : string;
    topic : string;
    question : fields;  (** the Keeper question wire form, as asked *)
    key : Key.t;
    sources : Source.t list;
  }
end

module Draft_rejected : sig
  type t = { session_id : string; request_id : string; index : int; reason : string }
end

module Session_failed : sig
  type t = { session_id : string; reason : Failure.t }
end

module Answer_received : sig
  type t = { ask_id : string; answers : Answer.t list; responder : fields; answered_at : float }
end

(** A grade request for one answered question; its body is kept under
    [requests/] by [digest]. *)
module Grade_requested : sig
  type t = { ask_id : string; question_id : string; request_id : string; digest : string }
end

(** A judgment, brought by the grade request [request_id]. *)
module Judged : sig
  type t = { ask_id : string; question_id : string; judgment : Judgment.t; rationale : string; request_id : string }
end

module Grade_failed : sig
  type t = {
    ask_id : string;
    question_id : string;
    request_id : string;
    kind : Grade_failure.t;
    detail : string option;  (** non-blank when present *)
  }
end

(** The operator's words about a grade; the grade request it leads to is
    written with it. *)
module Disputed : sig
  type t = { ask_id : string; question_id : string; note : string; action_request_id : string }
end

(** The events about one answered question's grade, in log order. *)
type grading =
  | Grade_requested of Grade_requested.t
  | Judged of Judged.t
  | Grade_failed of Grade_failed.t
  | Disputed of Disputed.t

type t =
  | Session_opened of Session_opened.t
  | Material_read of Material_read.t
  | Exact_requested of Exact_requested.t
  | Author_context_recorded of Author_context_recorded.t
  | Posed of Posed.t
  | Draft_rejected of Draft_rejected.t
  | Session_failed of Session_failed.t
  | Answer_received of Answer_received.t
  | Grading of grading

val name : t -> string
(** The Python class name, as refusals name an event: ["SessionOpened"],
    ["GradeRequested"]. *)

val grading_name : grading -> string
val grading_ask_id : grading -> string
val grading_question_id : grading -> string

val to_json : t -> Yojson.Safe.t
(** [{"event": <name>, ...}] with the fields in [quiz_log.py]'s order. A
    grade failure without detail writes [detail] as [null]. *)

val of_json : Yojson.Safe.t -> (t, log_error) result
(** The event a line holds. Refused: a value that is not an object
    (["an event must be an object"]), an [event] this package does not write
    (["event 'x' is not an event of this package"]), and every field rule
    of [quiz_log.py]. Two rules are stricter than Python's: [output] must
    name an exact output of the package, where Python took any non-blank
    text, and an object naming a key twice is refused, where Python kept
    the last. *)

val equal : t -> t -> bool
(** Whether two events have the same JSON form. Object keys of [question]
    and [responder] compare without order, as Python's dicts did. *)
