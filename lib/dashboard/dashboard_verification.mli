(** Dashboard projection for immutable verification submissions.

    Requests contain the submit-time completion contract and evidence envelope.
    Task status is the sole source of the pending obligation and terminal
    outcome. A page also carries the last observed automatic review attempt,
    joined by exact submission/Task identity at read time. That observation is
    neither Task state nor evidence that a recorded verdict was committed. *)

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
(** The typed form of {!requests_json}, read the same way. [Error] is the
    request directory itself failing to scan, where a projection would be
    inventing knowledge; one unreadable file is in [unreadable] instead. *)

val page_to_json : page -> Yojson.Safe.t

val requests_json :
  base_path:string ->
  ?task_id:string ->
  ?limit:int ->
  ?offset:int ->
  ?view:queue_view ->
  unit ->
  Yojson.Safe.t
(** Defaults to [All_requests] at [offset] 0, which is what callers predating
    the view parameter asked for. Carries [total], [offset], [returned] and
    [truncated] so a reader can page without deriving the boundary.
    Each row carries [required_artifacts_error] and [submitted_evidence_error].
    A null error means the corresponding list was read, including a known
    empty list. A string explains why that field could not be projected.

    [All_requests] walks the whole request store. [Awaiting_operator] opens
    only the request file each awaiting task names, so its [unreadable] lists
    the named files that could not be read and no other file in the store.
    An awaited id with no file is in [awaiting_unresolved]; one whose file
    cannot be read is in [unreadable].

    Paging is by offset into a newest-first list, so a submission that lands
    between two page reads shifts every later row down by one and the reader
    steps over exactly as many rows as arrived. Acceptable for someone
    pressing a key through history; not acceptable for a consumer that walks
    every page to build a record from it. Such a consumer needs a cursor, not
    this. *)
