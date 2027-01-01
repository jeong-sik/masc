(** What the operator quiz lists, and what it does with each result (RFC
    operator-quiz §4.4, §4.9, §5, §7), without the lesson the 0.6.x Python
    worker could follow.

    The listing is a function of the log and the bodies kept beside it, so
    a restarted worker lists the same requests with the same bodies. Every
    write happens while a result is consumed, and the result is answered
    accepted only after it: a package that dies first lists the request
    again and the host delivers the same retained result.

    A review repeats questions directly from the log. A session creating
    new questions reads grants one request at a time, from where the last
    asked session stopped. The author prepares notes, then receives only
    checked notes to write questions. The first request precedes the last read, so a
    write that is cut leaves a session that goes on. A refusal for size is
    answered with a request that leaves something out, until nothing is left
    to drop. A written answer is graded by the grade output; a final failure
    is asked again only at the next compose. Only a summary of each read
    stays in memory: record bodies and file contents are read again from disk
    when an author request is written, newest first, and only as far as one
    request can hold. *)

type t

type prompts = Operator_quiz_bodies.prompts = { notes : string; author : string; grade : string }

type error = Addon_records.Errors.t

val create : state:string -> prompts:prompts -> fits:(Yojson.Safe.t -> bool) -> t
(** The flow over the log and bodies under [<state>/operator-quiz/].
    [fits] says whether a listing that holds this one request fits the
    package's reply frame; a request that does not fit could never be
    listed. Nothing is read until used. *)

val with_writes : Addon_records.Writes.t -> t -> t
(** Record every log and body write of this action, sharing the same
    log reader and session cache. *)

val log_path : t -> string

val sessions : t -> (Operator_quiz_session.t list, [> error ]) result
(** The fold of the log, redone only when the log grew. *)

val load_grade :
  t -> Operator_quiz_event.Grade_requested.t -> (Operator_quiz_store.retained, [> error ]) result
(** The retained body of a grade request. Uses the same read as the host
    listing, without reconstructing a prompt or consuming the request. *)

(** {1 The binding} *)

val language_of_binding : (string * Yojson.Safe.t) list -> (string, [> Addon_records.Errors.invalid_binding ]) result
(** [binding.language], a string that is not blank. *)

val file_versions_of_binding :
  (string * Yojson.Safe.t) list ->
  (Operator_quiz_parts.Study.file_versions, [> Addon_records.Errors.invalid_binding ]) result
(** [binding.repository_file_versions] affects the note writer's input
    only. It neither grants a source nor changes its read cursor. *)

val no_sources : (string * Yojson.Safe.t) list -> (unit, [> Addon_records.Errors.invalid_binding ]) result
(** This package follows no other installation's output: [binding.sources]
    is an empty array, and [binding.since], which only a followed lesson
    gave, is absent. *)

(** {1 Actions} *)

type launch = Writing of string | Reviewing of string | Nothing_due

val compose :
  ?mode:unit Operator_quiz_parts.Study.mode ->
  t -> action_request_id:string -> questions:int -> binding:(string * Yojson.Safe.t) list -> opened_at:float ->
  (launch, [> error | `Review_refused of string ]) result
(** Starts a reading session or repeats eligible wrong and skipped items.
    The same action returns the same outcome and writes nothing. A review
    with no eligible items leaves both the score and the reader untouched.
    A reading session also retries grades under the same grants whose
    earlier request failed or never started. If a recovered
    opening is missing one of those requests, replay returns a log error
    without appending anything. *)

val dispute :
  scopes:Operator_quiz_parts.Study.scopes ->
  t -> action_request_id:string -> ask_id:string -> question_id:string -> note:string ->
  (string, [> error | `Dispute_refused of string ]) result
(** The operator's words about one answered question (§6.4): a [disputed]
    line and a new grade request with the note, the verdict it disputes and
    the records this package read for each source, in one write. Names the
    grade request. Replays also check the current grants. The same action
    writes nothing and names the same request if its two lines are complete
    and agree with the action. When the worker stopped before the request
    was written, it writes the request or names the one that a later quiz
    wrote for the same objection.
    Refused before anything is written: a blank note, a question
    no answered ask of this package posed, one whose grade request
    still waits, or one no longer covered by the current record grants. *)

(** {1 The host's requests} *)

val listing : scopes:Operator_quiz_parts.Study.scopes -> t -> (Yojson.Safe.t list, [> error ]) result
(** The writing session's request first (its next read, or its author
    request), then the grade requests of answered questions, then every
    open ask. An ask waits on the operator with no end, so nothing waits
    behind one. A retained request whose body cannot be verified stays
    pending. Independent requests can still run. If only broken requests
    remain, the listing returns the first error. The worker passes its
    current grant identities so only authorized requests are dispatched. *)

val deliver : scopes:Operator_quiz_parts.Study.scopes -> t -> request_id:string -> Yojson.Safe.t ->
  (bool, [> error ]) result
(** Consumes one delivered result; [Ok true] once what it comes to is in
    the log. [Ok false] when no request of the current listing has that
    id, as for a superseded session or a grade withheld under the current
    grants. A matching request with an unreadable or mismatched body returns
    an error and stays pending. A result this package cannot consume is an
    [`Invalid_result] and nothing is written. *)
