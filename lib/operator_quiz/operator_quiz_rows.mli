(** The rows of single sessions, questions, items and topics. A question has
    a row only once it is answered, so its key never shows early. *)

module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Session = Operator_quiz_session

type error = Addon_records.Errors.log_error

type attempt_state = Open | Verdict of Grading.verdict

val verdicts :
  Session.t -> Event.Answer_received.t ->
  ((Event.Posed.t * Operator_quiz_parts.Response.t * Grading.verdict) list, [> error ]) result
(** Each posed question of an answered session with its response and
    verdict, in the order posed. A question the answer gives no response to
    is refused, where Python raised a KeyError. *)

val attempt_states : Session.t -> ((Event.Posed.t * attempt_state) list, [> error ]) result
(** Each posed question with its state: [Open] in an asked session, the
    verdict in an answered one. A session that failed, was superseded or is
    writing has none. *)

val session_row : Session.t -> Operator_quiz_parts.History_scope.t option -> (Operator_quiz_row.t, [> error ]) result
(** The [quiz/sessions] row: the session's state, counts of each attempt
    state, its score over graded attempts and why it failed. A reading
    session with a repository grant reports its own file version policy. *)

type delivery_issue =
  | Exceeds_frame of { required_bytes : int; max_reply_bytes : int }
  | Body_unavailable
  | Grants_changed

type grade_delivery = Event.Grade_requested.t -> delivery_issue option

val lesson_fields : Event.Posed.t -> (string * Yojson.Safe.t) list
(** The explanation and open book for this particular answered question.
    The note's topic can differ from the item's original grouping. Older
    questions without a note do not acquire one from a later attempt. *)

val question_rows : ?grant_scopes:Operator_quiz_parts.Study.scopes -> ?grade_delivery:grade_delivery ->
  Session.t -> (Operator_quiz_row.t list, [> error ]) result
(** The [quiz/questions] row of each question of an answered session, with
    its key, verdict, judgments, waiting or failed grading, disputes and
    sources, and a [dispute] field exactly when the flow would take one.
    [grant_scopes] checks whether the records may still go to a grader.
    [grade_delivery] may describe why a pending request cannot be listed
    by this worker. A delivery issue never changes its verdict or state. A
    question without a header is refused, where Python raised a KeyError. *)

val item_row : Grading.item -> Operator_quiz_row.t
(** The [quiz/items] row. *)

val topic_rows : Grading.item list -> Operator_quiz_row.t list
(** One [quiz/topics] row per topic, in the order first seen: its items,
    attempts, misses and the items whose latest attempt is a miss. *)

val judgments_json : Event.Judged.t list -> Yojson.Safe.t
val sources : Addon_records.Source.t list -> Yojson.Safe.t

val python_max : float -> float list -> float
(** Python's [max] over the floats in order: the first of the greatest. *)
