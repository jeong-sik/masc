(** Workspace_task_id — Task ID parsing and archive management.

    Public surface for [workspace_task_id.ml].  Encapsulates the lock-protected
    archive read/merge/write sequence so callers cannot bypass it.
    See issue #10751 for the broader [workspace/] [.mli] coverage push. *)

open Masc_domain

(** Parse a [task-N] identifier into its integer suffix after trimming
    surrounding whitespace. A padded stored id still reserves its number.
    Returns [None] when the string does not match the [task-N] form
    (missing prefix, empty suffix, or non-integer suffix). *)
val task_id_to_int : string -> int option

(** Keep only candidates with one canonical row in this snapshot. A repeated
    ID or a padded alias excludes that ID regardless of owner or status.
    No storage read. The result is in ascending ID order. *)
val unique_task_ids_in : candidates:string list -> task list -> string list

(** Read every task id stored in [tasks-archive.json] under the
    config's base path.  Returns an empty list when the archive
    file does not exist. *)
val read_archive_task_ids : Workspace_utils_backend_setup.config -> int list

val read_archived_task_r :
  Workspace_utils_backend_setup.config -> task_id:string ->
  (Masc_domain.task option, string) result
(** Same exact immutable archive index and strict requested-row decoding as the
    status lookup. A unique positive may survive unrelated unidentified rows;
    a missing requested id with unidentified rows cannot prove absence. *)

val read_archived_task_status_r :
  Workspace_utils_backend_setup.config -> task_id:string ->
  (Masc_domain.task_status option, string) result
(** Exact read-only status lookup. An alias or repeated id field naming
    the requested identity also prevents a positive result.
    The immutable archive identity index shares
    the existing file-version cache policy and is invalidated by archive writes.
    Only the requested Task body is decoded. Duplicate requested identities,
    malformed requested rows and unreadable storage are errors. An unidentified
    row cannot prove absence; a known unique positive remains observable.
    [None] means not found in this archive snapshot, not deleted or completed. *)

(** Append [tasks] to [tasks-archive.json]. The tasks given are the current
    copies: each replaces the archive row with the same id, whatever that row
    holds (an older copy, or a row that does not decode as a task). Every other
    row stays as it is, rows with no id and repeated ids included.
    The read/merge/write sequence is wrapped in [with_file_lock] so
    concurrent callers cannot lose each other's archive entries.

    [Ok ()] means the archive now holds [tasks]. [Error] means the caller must
    not treat them as archived: the existing file could not be read, or the
    write failed, or a target id is blank, padded or ambiguous in either
    the incoming batch or the archive. A missing file is an empty archive;
    a file that is blank, does not parse, or lacks a unique [tasks] list
    is an [Error] and is left as it was.
    [Ok ()] without touching the file when [tasks] is empty. *)
val append_archive_tasks :
  Workspace_utils_backend_setup.config -> task list -> (unit, string) result

(** Non-terminal tasks currently sitting in [tasks-archive.json] — obligations a
    buggy GC pass stranded. An [AwaitingVerification] obligation must remain in
    the live backlog for an authority verdict. Read-only; pair with {!drop_archive_tasks}
    after the live backlog has been rewritten so a crash between the two cannot
    lose the task.  Unparseable entries are skipped. *)
val read_orphaned_nonterminal_tasks :
  Workspace_utils_backend_setup.config -> task list

type archive_gc_inputs =
  { orphan_candidates : task list
  ; live_task_ids : Workspace_backlog.Task_id_set.t
  ; blocked_task_ids : Workspace_backlog.Task_id_set.t
  ; withheld_open_ids : Workspace_backlog.Task_id_set.t
  }

(** Read non-terminal candidates and the set of identities GC must leave
    untouched, under the caller's backlog lock. [live_task_ids] contains
    the canonical ids in the backlog. [blocked_task_ids] uses trimmed keys.
    Repeated or invalid ids, deletion receipts and approvals awaiting
    delivery prevent a stale obligation from becoming active again.
    [withheld_open_ids] keeps every possible message reference on disputed
    open rows. A single canonical copy in each store is normal during
    crash recovery. *)
val read_archive_for_gc :
  Workspace_utils_backend_setup.config -> backlog:backlog ->
  (archive_gc_inputs, string) result

(** Remove archive entries whose task id is in [ids], under the archive lock.
    A blank, padded or ambiguous target is an [Error] before any drop.
    Entries without an [id] field are preserved (an unreadable line is never
    silently dropped).  A file that cannot be read, is blank, does not parse,
    or has no [tasks] list is an [Error] and is left as it was, never replaced
    by a new archive of the rows that could be read.  [Ok ()] without touching
    the file when [ids] is empty. *)
val drop_archive_tasks :
  Workspace_utils_backend_setup.config -> ids:string list -> (unit, string) result

(** Check the number range for [count] consecutive Tasks against a locked
    snapshot. Returns the first number without writing. Live and archived
    rows, Goal links, creation, deletion and verdict records, and durable events reserve
    their sequence numbers. Missing archive storage means no archived Tasks.
    An unreadable document, an unidentified archive row, a non-positive count
    or a range beyond [max_int] is an [Error]. The archive and the event files
    are read by one pool job. *)
val next_task_number_r :
  Workspace_utils_backend_setup.config -> backlog -> count:int -> (int, string) result

(** Same allocation as [next_task_number_r], preserving the link registry
    as a distinct failure source for the creation endpoints. *)
val allocate_for_creation_r :
  Workspace_utils.config -> backlog -> count:int ->
  (int, [ `Registry of string | `Numbers of string ]) result

(** Single-number lookup. Raises [Sys_error] when the range cannot be established. *)
val next_task_number :
  Workspace_utils_backend_setup.config -> backlog -> int
