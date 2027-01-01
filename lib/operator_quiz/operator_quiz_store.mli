(** The quiz's kept state and the requests written from it: the log, the
    read results under [pages/] and the request bodies under [requests/],
    a summary of each session's reads, and the author and grade requests
    whose bodies are kept before the events that name them. The flow
    ({!Operator_quiz_flow}) decides when each is written. *)

module Event = Operator_quiz_event
module Session = Operator_quiz_session

type t

type error = Addon_records.Errors.t

val create : state:string -> prompts:Operator_quiz_bodies.prompts -> fits:(Yojson.Safe.t -> bool) -> t
val with_writes : Addon_records.Writes.t -> t -> t
(** Record every log and body write of this action, sharing the same
    log reader and session cache. *)

val log_path : t -> string
val fits : t -> Yojson.Safe.t -> bool

val events : t -> (Event.t list, [> error ]) result
(** Every event of the log, oldest first. *)

val snapshot : t -> (Event.t list * Session.t list, [> error ]) result
(** The original event order and the sessions folded from the same read. *)

val confirm : t -> (unit, [> error ]) result
(** Re-establish durability before answering an action from the log. *)

val sessions : t -> (Session.t list, [> error ]) result
(** The fold of the log, redone only when the log grew. *)

val append : t -> Event.t list -> (unit, [> error ]) result
(** One write of the events, as [Operator_quiz_log.append]. *)

val digest : Yojson.Safe.t -> (string, [> Addon_records.Errors.log_error ]) result
(** [Addon_records.Json.digest]; a value it refuses is a [`Log_error]. *)

val keep_page : t -> Yojson.Safe.t -> (string, [> error ]) result
(** Keeps a delivered read under [pages/] and names its digest. *)

type retained

val load_grade : t -> Event.Grade_requested.t -> (retained, [> error ]) result
(** Read the stored bytes and keep their expected identity from the log. *)

val identity : retained -> string * string * string
(** The recorded digest and request ID plus the fingerprint of the bytes
    read. A grade measurement belongs to all three. *)

val verified_body : retained -> (Yojson.Safe.t, [> error ]) result
(** Decode and check the canonical body digest, request ID and output
    against the event before dispatch, delivery or replay. Only the
    canonical digest check is reusable, for the same raw bytes under the
    same log key. A new log revision drops those checks. *)

val read_author : t -> Event.Exact_requested.t -> (Yojson.Safe.t, [> error ]) result
(** A verified author request, under the same checks as a grade. *)

val reads : t -> Session.t -> (Addon_records.Read.t list, [> error ]) result
(** The session's reads, each with what the listing keeps of its result. *)

val authorized_history :
  Operator_quiz_parts.Study.scopes -> Session.t list -> (Operator_quiz_grading.item list, [> error ]) result
(** Graded items safe to ask again under the given record grants, excluding
    those under appeal and those already awaiting an answer. *)

val history : Session.t -> Session.t list -> (Operator_quiz_grading.item list, [> error ]) result
(** The review items the other sessions posed, without those that an open
    question is about ({!Quiz_course_laws.free_to_ask}). Only a session that
    was asked and has no answer yet has open questions. A failed one has none,
    also when the host still lists what it had shown before it refused. *)

val next_read_id : Session.t -> string
(** Identifies the next possible read even if a cursor page is unavailable.
    Only [next_read] decides whether a read is still needed. *)

val next_read : t -> Session.t -> Session.t list -> (Addon_records.Request.t option, [> error ]) result
(** The session's next read, or [None] when everything is read. A grant's
    first page starts after the cursor the last earlier session that posed
    questions left on it, skipping a cursor the host refused, or else at
    the earliest requested start under that exact grant. A review neither
    opens a read window nor changes any cursor. *)

val material :
  t -> Session.t -> history:Operator_quiz_grading.item list -> (Addon_records.Material.t list, [> error ]) result
(** The records of a session that has read everything, in the order read.
    With [Last_read] only the last file read for each source and path is
    eligible. A missing or binary last file contributes no earlier text.
    Earlier versions consume no room in the author request.
    The oldest records are left out once the rest no longer fits one request.
    Reads are taken again from disk from the last one back, and the fit is
    checked each time the material doubles, so older reads are not loaded
    once the request is full. *)

val request_notes :
  t -> Session.t -> history:Operator_quiz_grading.item list -> scope:Operator_quiz_parts.History_scope.t ->
  on_empty:Operator_quiz_parts.Failure.t -> Addon_records.Material.t list ->
  (Event.t Quiz_course_laws.once_read, [> error ]) result
(** Keeps the body of the session's next author request and returns the
    [exact_requested] and [author_context_recorded] lines that name it.
    [on_empty] distinguishes a read that found nothing from a refused
    history-only request that would lose its last item on retry.
    When a request exceeds the frame, first remove mastered items, then
    keep the newer half of the records as after a provider refusal. If no
    smaller request fits, write [session_failed] with the reason. *)

val request_questions :
  t -> Session.t -> scope:Operator_quiz_parts.History_scope.t ->
  Operator_quiz_note.t list -> (Event.t Quiz_course_laws.once_read, [> error ]) result
(** Retain the checked notes before dispatch. An oversized request can
    only be reduced to a smaller set of those same notes. *)

val request_grade :
  t -> Session.t -> Event.Posed.t -> Operator_quiz_parts.Response.t ->
  dispute:Operator_quiz_bodies.dispute option -> (Event.t list, [> error ]) result
(** Keeps the body of a grade request for one answered question and
    returns the [grade_requested] line; one that would not fit the frame
    could never be listed, so a [grade_failed] of [request_exceeds_frame]
    follows it at once. *)

val record_texts :
  t -> Session.t list -> Addon_records.Source.t list -> (Addon_records.Material.t list, [> error ]) result
(** The records the sources were checked against, one for each source
    whose record a read still holds, in the sources' order. Only the pages
    the sources cite are read back from disk. *)

val readable_record_texts :
  t -> Session.t list -> Addon_records.Source.t list -> (Addon_records.Material.t list, [> error ]) result
(** {!record_texts} without the records whose pages cannot be read back, for
    a request that a missing page must not stop. {!Operator_quiz_bodies.grade_body}
    names the sources that have no record. *)
