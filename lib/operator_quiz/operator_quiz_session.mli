(** Sessions: a fold of the log. Nothing else is stored about a session.
    Whether an answered session is graded is derived by
    {!Operator_quiz_grading} from its verdicts. *)

module Event = Operator_quiz_event

type ('answer, 'failure, 'name) state_of = ('answer, 'failure, 'name) Quiz_course_laws.state =
  | Writing
  | Asked
  | Answered of 'answer
  | Failed of 'failure
  | Superseded of 'name  (** by the session opened next, while this one was writing *)

type state = (Event.Answer_received.t, Operator_quiz_parts.Failure.t, string) state_of
(** How a session gets from one to the next is decided by the functions
    extracted from [proofs/quiz_course/QuizCourseLaws.v]. *)

type t = private {
  session_id : string;
  action_request_id : string;
  questions : int;
  grants : Addon_records.Grant.t list;
  language : string;
  opened_at : float;
  study : Operator_quiz_parts.Study.t option;
      (** The requested mode and the identity of each authorized source, if recorded. *)
  state : state;
  material : Event.Material_read.t list;
  requests : Event.Exact_requested.t list;
  rejected : Event.Draft_rejected.t list;
  posed : Event.Posed.t list;
  grading : Event.grading list;  (** in log order *)
  history_scope : Operator_quiz_parts.History_scope.t option;
      (** of the latest exact request, when its context was recorded; never
          read from the request's wire body *)
}
(** Every list is in log order. Only {!fold} makes one. *)

val fold : Event.t list -> (t list, [> Addon_records.Errors.log_error ]) result
(** Sessions in the order they were opened. History that contradicts
    itself, an event for a session that cannot take it, is refused in the
    0.6.x Python worker's words: the package wrote it, so a reader that
    skipped it would hide a fault. A new reading session supersedes the
    one still writing. A review uses the
    retained questions, leaving an active writer untouched.
    A choice answer to a question asked with a rubric is refused. *)

val state_name : state -> string
(** ["writing"], ["asked"], ["answered"], ["failed"] or ["superseded"]. *)

val answer : t -> Event.Answer_received.t option
val failure : t -> Operator_quiz_parts.Failure.t option
val superseded_by : t -> string option

val ask_id : t -> string option
(** The ask its questions were posed under, once one was posed. *)

val repeat : session_id:string -> number:int -> Event.Posed.t -> Event.Posed.t
(** A fresh ask and question identity, preserving the item, key and evidence. *)

val grading_of : t -> string -> Event.grading list
(** The grading events of one question, in log order. *)

val judgments_of : t -> string -> Event.Judged.t list
val disputes_of : t -> string -> Event.Disputed.t list

val unheard_dispute : t -> string -> Event.Disputed.t option
(** The last objection to the grade of a question, while no judgment has
    answered it. *)

val lines_of : t -> string -> string Quiz_grade_laws.line list
(** The grading events of one question as the proved rules read them,
    newest first. *)

val standing_of : t -> string -> string Quiz_grade_laws.standing
(** Where the question's grading stands, by {!Quiz_grade_laws.standing_of}. *)

val outstanding_grade : t -> string -> Event.Grade_requested.t option
(** The question's grade request that has no result yet. *)

type dispute_standing =
  | Disputable of { posed : Event.Posed.t; answer : Event.Answer_received.t }
      (** with what a grade request reads *)
  | Not_answered  (** the session has no answer, or did not pose the question *)
  | Grade_waiting of string  (** the request id with no result yet *)

val dispute_standing : t -> string -> dispute_standing
(** Whether the operator may dispute this question's grade. The flow takes
    a dispute and the projection offers one by this rule alone, so a row
    never offers a dispute the flow refuses. *)
