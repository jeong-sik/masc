(** The verification request list as typed values.

    Requests contain the submit-time completion contract and evidence envelope.
    Task status is the sole source of the pending obligation and terminal
    outcome. A page also carries the last observed automatic review attempt,
    joined by exact submission/Task identity at read time. That observation is
    neither Task state nor evidence that a recorded verdict was committed.

    The Dashboard's JSON ({!Dashboard_verification.requests_json}) and the
    GraphQL [Query.verificationRequests] are both written from {!read_page}. *)

(** Which question the caller asks of the request store. The store has no
    removal path, so reading it as one list answers "what was ever submitted"
    rather than "what is waiting". *)
type requested_view =
  | Ask_awaiting
  | Ask_all
[@@deriving enumerate]

val requested_view_to_string : requested_view -> string

val requested_view_of_string : string -> (requested_view, string) result
(** An unrecognised name is refused rather than defaulted to either view. *)

(** What the backlog is waiting on, read by the caller. [Backlog_unreadable]
    is distinct from an empty list: only one of them means there is no work. *)
(** One task the backlog is waiting on: the request it names. *)
type awaiting_task = { request_id : string }

type awaiting_join =
  | Backlog_read of { live : awaiting_task list }
  | Backlog_recovered of
      { live : awaiting_task list
      ; detail : string
      }
      (** The primary backlog did not read and a [.last-good] snapshot did.
          The queue is as old as that snapshot, so a task that submitted after
          it is absent. Reported rather than folded into [Backlog_read], which
          made a stale queue look current. *)
  | Backlog_unreadable of string

(** The view with everything needed to answer it. The queue cannot be resolved
    without the backlog, so the queue view carries the join. *)
type queue_view =
  | Awaiting_operator of awaiting_join
  | All_requests

val queue_view : config:Workspace.config -> requested_view -> queue_view
(** The view [requested] asks for, with the backlog join it needs read from
    [config]. An unreadable backlog and a queue computed from a [.last-good]
    snapshot are carried in the join, never replaced by the unfiltered store. *)

val awaiting_tasks : Masc_domain.backlog -> awaiting_task list
(** The request id each [AwaitingVerification] task names. A task
    re-submitted N times leaves N records in the store and waits on exactly one
    of them, so the queue joins on this id rather than matching on status. *)

(** One request as the projection shows it. The two list errors say why a
    list could not be read, and [evidence_projection_error] joins them. A
    [None] error means the list was read, including a known empty list. *)
type request =
  { request_id : string
  ; task_id : string
  ; task_title : string
  ; created_at : float
  ; submitted_by : string
  ; completion_contract : string list
  ; required_artifacts : string list
  ; submitted_evidence : string list
  ; required_artifacts_error : string option
  ; submitted_evidence_error : string option
  ; evidence_projection_error : string option
  }

(** What the last observed review attempt of a request says. *)
type review_state =
  | Review_unobserved
  | Review_running
  | Review_approved
  | Review_rejected
  | Review_unavailable
  | Review_not_reviewed
  | Review_commit_failed
  | Review_execution_pending
  | Review_execution_repair_required
  | Review_failed
  | Review_cancelled
  | Review_superseded
[@@deriving enumerate]

val review_state_to_string : review_state -> string

type review = { state : review_state; detail : string; actor : string }

val review_of_run_registry : task_id:string -> verification_id:string -> review
(** Read the last observed review attempt for one exact [(task_id, verification_id)]
    pair from the global {!Verification_run_registry}. Observation only. *)

type observed = { request : request; review : review }

(** What the awaiting view reports beside its rows. [unresolved] holds each id
    the backlog waits on that names no stored request. *)
type awaiting_report =
  { backlog_error : string option
  ; backlog_recovery : string option
  ; unresolved : string list
  }

(** One page, newest first. [awaiting] is [None] for the whole store.
    [unreadable] lists the files the read opened and could not parse. *)
type page =
  { view : requested_view
  ; limit : int
  ; total : int
  ; offset : int
  ; truncated : bool
  ; requests : observed list
  ; awaiting : awaiting_report option
  ; unreadable : Verification.unreadable_request list
  }

val read_page :
  base_path:string ->
  ?task_id:string ->
  ?limit:int ->
  ?offset:int ->
  ?view:queue_view ->
  unit ->
  (page, string) result
(** The page the Dashboard's JSON is written from. [Error] is the
    request directory itself failing to scan, where a projection would be
    inventing knowledge; one unreadable file is in [unreadable] instead. *)

val summary_counts :
  base_path:string -> (int * Verification.unreadable_request list, string) result
(** Count readable and unreadable requests using the same shared
    {!Verification.listing} as {!read_page} ([All_requests]), so summary and
    history views coalesce into one scan and never duplicate cold walks. *)
