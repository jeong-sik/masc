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

val awaiting_tasks : Masc_domain.backlog -> awaiting_task list
(** The request id each [AwaitingVerification] task names. A task
    re-submitted N times leaves N records in the store and waits on exactly one
    of them, so the queue joins on this id rather than matching on status. *)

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

(** Summary of immutable submissions: update time and total count only. *)
val summary_json : base_path:string -> unit -> Yojson.Safe.t
