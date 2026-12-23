(** Verdicts and review items.

    A choice verdict is a pure function of the key and the answer, so it is
    computed whenever it is needed and never stored. A written answer waits
    for a judgment, which the grade output brings; until then it is
    [Awaiting_judgment]. The latest judgment of a question decides its
    verdict, over the key too, and a void one takes the question out of the
    attempts. A skip is a miss. All of this is decided by the functions
    extracted from [proofs/quiz_grades/QuizGradeLaws.v]. *)

module Event = Operator_quiz_event

type verdict = Quiz_grade_laws.verdict = Correct | Incorrect | Skipped | Awaiting_judgment | Void

val verdict_name : verdict -> string
(** ["correct"], ["incorrect"], ["skipped"], ["awaiting_judgment"], ["void"]. *)

val equal_verdict : verdict -> verdict -> bool

val is_miss : verdict -> bool
(** [Incorrect] and [Skipped]. *)

val is_graded : verdict -> bool
(** [Correct], [Incorrect] and [Skipped]: the verdicts that count in a score. *)

val by_key : Event.Posed.t -> Operator_quiz_parts.Response.t -> (verdict, [> Addon_records.Errors.log_error ]) result
(** The verdict before any judgment: chosen ids against the key's as sets,
    a skip, or a written answer awaiting judgment. A choice on a question
    asked with a rubric is refused (["<ask>/<question> has no choices to
    choose"]); the fold never yields one. *)

val verdict :
  Operator_quiz_session.t -> Event.Posed.t -> Operator_quiz_parts.Response.t ->
  (verdict, [> Addon_records.Errors.log_error ]) result
(** The last judgment's verdict in that session, or {!by_key} when there is
    none. *)

val changed_verdicts :
  Operator_quiz_session.t -> Event.Posed.t -> Operator_quiz_parts.Response.t ->
  (int, [> Addon_records.Errors.log_error ]) result
(** How many judgments changed a verdict the question already had, from its
    key or an earlier judgment. A first judgment of a written answer
    replaces no verdict. *)

val wants_a_grade : Operator_quiz_session.t -> string -> Operator_quiz_parts.Response.t -> bool
(** Whether this answer's grade is asked for now, by
    {!Quiz_grade_laws.wants_a_grade}: a written answer that has no grading
    yet, a grade that failed, or an objection whose request was never
    written. *)

val response_to : Event.Answer_received.t -> string -> Operator_quiz_parts.Response.t option
(** The response the answer gives a question: the last that names it. *)

type attempt = { session_id : string; question_id : string; answered_at : float; verdict : verdict }

type item = private {
  item_id : string;
  topic : string;  (** of the question that first posed it *)
  first_posed_at : float;  (** the opening time of the session that first posed it *)
  sources : Addon_records.Source.t list;  (** every source a question of this item was posed with, once each *)
  attempts : attempt list;  (** in the order answered *)
}

val latest : item -> verdict option
val correct_streak : item -> int
(** How many correct answers in a row end the history. *)

val open_debt : item -> bool
(** Whether the latest attempt is a miss. *)

val items : Operator_quiz_session.t list -> (item list, [> Addon_records.Errors.log_error ]) result
(** Every item the sessions posed, in the order first posed, with the
    attempts their answered questions made: the only way to build an item.
    A question judged void is no attempt. Attempts with the same answer
    time are in the order their sessions opened, then in the order their
    questions were posed, as Python's stable sort left them. *)
