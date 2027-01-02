(** A derived read index over the keeper tool-call ledger.

    The ledger is the authority. This holds only where each row lives and the
    fields the reads filter on, and it can be deleted at any time: the
    next read rebuilds it from the ledger. Hidden continuity records at the
    ledger root own generations independently of SQLite and are retired after
    the corresponding data file disappears. Changed/cold files verify their
    prefix content in the blocking worker without locking out appenders.
    A file that grew since this process last read it is verified from the last
    row it scanned then, so an ordinary append costs the rows it added. A file
    this process has not scanned, or one that changed without growing, costs
    O(existing prefix bytes). The check runs at most once per advance, and
    again only when the file's inode/size/mtime/ctime changed during the scan.
    The observation a read verified is also written beside its continuity
    record, without fsync, so a later process skips the proof for a file that
    still reads exactly so against exactly that continuity; a missing or stale
    one means the prefix is read again. That post-scan check and the
    unchanged-observation fast path both assume the filesystem
    reports external modification of ledger and continuity files in
    inode/size/mtime/ctime; neither is byte
    proof against metadata-preserving raw edits. Nor is the check of a file
    that grew proof against an edit that leaves the last scanned row where and
    as it was: the ledger is append-only. A row read back must still have the
    length, Keeper, ts and execution id its index entry names. A missed edit
    is found when a later process reads the whole prefix, and every row of the
    file is then indexed again. Storage ownership optimization is separate.

    There is no gate. Each read advances the index to the ledger's
    current end before it queries, so "is the index current" is not a
    question the caller can ask. An index that cannot be opened, or whose
    schema version differs, is deleted and rebuilt rather than fallen back
    from, so there is one read path rather than two. A day file that leaves
    its path while a read is under way, rotated out by the writer or removed
    by retention, makes that read list the day files again. A second
    change during the fresh pass returns [Error]. Both paths keep the index. *)

val database_path : ledger_dir:string -> string
(** Where the index for the ledger rooted at [ledger_dir] lives. *)

val latest_by_keeper :
  store:Dated_jsonl.t ->
  keeper_names:string list ->
  project:(Yojson.Safe.t -> 'a) ->
  ((keeper_name:string -> 'a option), string) result
(** Read the newest row of each requested Keeper under one ledger
    observation, in the order used by [recent_rows]. The returned lookup
    is immutable. It only holds the projected values. [project] must be
    pure and non-blocking, runs in the index worker and may run again on
    retry. A storage failure applies to the whole observation. Projector
    exceptions propagate without invalidating the index. Use a result value
    to represent a failure specific to one Keeper. *)

val turn_identity : Yojson.Safe.t -> (string option * int) option
(** Recorded trace, when present, and the absolute Keeper turn of a named tool. *)

type turn_range =
  | All_turns
  | After_clear of { first_trace : string; first_turn : int; running_trace : string }

val recent_turn_rows :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  max_turns:int ->
  range:turn_range ->
  holds:(trace:string option -> turn:int -> bool) ->
  ((int * Yojson.Safe.t) list, string) result
(** The latest whole turns by first call, in ledger order. [holds] is the
    caller's pure conversation predicate. [range] narrows the search to
    possible turns after a clear without assuming their timestamps are ordered. Positions retain gaps between rows
    even when an intervening turn is excluded. A trace joins interleaved
    calls, while equal numbers without a trace join only consecutive rows.
    The selection and its payloads come from one index read. *)

val recent_rows :
  store:Dated_jsonl.t ->
  ?keeper_name:string ->
  n:int ->
  unit ->
  (Yojson.Safe.t list, string) result
(** The [n] most recent rows, oldest first, optionally only one keeper's.

    Unlike a tail scan this returns [n] rows whenever the ledger holds [n]
    for that keeper, so a short answer means the ledger is short - not that
    the read stopped early.

    Advances the index over what the ledger gained since the last call, then
    reads and validates the rows it names back out of the ledger. A file that
    was replaced or cut below what was read is reindexed in full. One that
    changed without growing since the last read began is checked in full, and
    reindexed when what was read is no longer there. In one that grew, an edit
    of an earlier line is not looked for while the last row read is where it
    was, whichever came first: the ledger is append-only.

    Reads take turns. An Eio caller waits for its turn as a suspended fiber:
    the wait takes no system thread, and no pool worker beyond the caller's
    own pool job. The turn's work then runs in a system thread. An invalid
    index can be discarded and rebuilt. If day files move, a reader retries
    with a fresh listing. A second move or an unavailable continuity proof
    returns [Error] without deleting the index. *)

type window =
  { entries : Yojson.Safe.t list  (** Oldest first, each read back from the ledger. *)
  ; truncated : bool  (** More rows fell in the window than [limit]; the oldest were left out. *)
  ; ledger_from : float option
  (** The [ts] of the oldest row the index holds for any Keeper, [None] when
      it holds none. Later than [from] means the ledger holds no row before
      it: retention removed the older day files, or no row was written yet.
      Retention removes whole days, so inside the oldest kept day the time
      between its start and this row is held, and empty. *)
  }

val rows_for_turn :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  trace_id:string ->
  keeper_turn_id:int ->
  limit:int ->
  (window, string) result
(** Select this Keeper's exact turn even when its calls were interleaved
    or persisted after the turn ended. Recheck the identity on the ledger. *)

val tool_rows_for_turn :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  trace_id:string ->
  keeper_turn_id:int ->
  tool:string ->
  (window, string) result
(** All rows for one tool of an exact turn, oldest first. Only the locations
    belonging to this turn are visited. A display page of unrelated calls
    cannot evict a dispatch. [truncated] is false. [ledger_from] describes
    the same read. Callers must still check the record kind. *)

val rows_between :
  store:Dated_jsonl.t ->
  ?keeper_name:string ->
  from:float ->
  until:float ->
  limit:int ->
  unit ->
  (window, string) result
(** The rows whose [ts] is in [[from, until)], optionally only one keeper's,
    chosen by the [(keeper_name, ts)] or [(ts)] index rather than by reading
    day files. At most [limit] rows come back: the newest ones, oldest first.
    An empty window ([until = from]) is [Ok] with no rows and still names
    [ledger_from]. A window that ends before it starts, a non-positive
    [limit] or a bound that is not finite is [Error]. Reads take turns and advance
    the index exactly as {!recent_rows} does. *)

type span =
  { keeper_name : string
  ; from : float
  ; until : float
  }

val fold_spans :
  store:Dated_jsonl.t ->
  start:(ledger_from:float option -> span list * 'a) ->
  wants:(keeper_name:string -> tool:string -> bool) ->
  f:('a -> keeper_name:string -> Yojson.Safe.t -> 'a) ->
  ('a, string) result
(** Fold the rows of several Keepers in one read of the ledger. [start] gives
    the windows and what the fold starts from. It is told {!window.ledger_from}
    of the same read, so windows that depend on it need no read of their own.
    For each window in turn, its Keeper's rows with [ts] in [[from, until)],
    oldest first, chosen as {!rows_between} chooses them and with the same
    refusals of a window. Every read first checks each file the ledger holds,
    so one read for all of them costs one such check. There is no row limit:
    the windows are the caller's bound. Each body is dropped before the next
    row is read, so a caller that keeps a few facts of each row holds only
    those.

    A row whose tool [wants] refuses does not reach [f], and is parsed no
    further than the tool's name when that stands near the start of the row. A
    row that names no tool reaches [f].

    [start], [wants] and [f] run in the blocking worker while the other readers
    wait, and are run again from [start] when the ledger moves under the read:
    keep the accumulator immutable and use no Eio or other effects.
    A caller exception propagates without invalidating the index.
    A step that can refuse a row carries the refusal in its accumulator. *)

val by_execution_ids :
  store:Dated_jsonl.t ->
  keeper_name:string ->
  execution_ids:string list ->
  (Yojson.Safe.t list, string) result
(** Read every authoritative row matching the keeper and requested execution
    identities across the complete ledger, independent of the recent-row tail.
    Missing identities return no row. Repeated request IDs do not duplicate
    results, but multiple ledger rows with one execution ID are all returned;
    callers must reject ambiguous execution evidence rather than pick a row.

    Advances the index once for the batch, then validates each selected row's
    keeper, timestamp, and execution ID against its indexed identity. Uses the
    same rebuild and read-failure handling as {!recent_rows}. *)

val fold_by_execution_ids :
  store:Dated_jsonl.t -> keeper_name:string -> execution_ids:string list ->
  init:'a -> f:('a -> Yojson.Safe.t -> ('a, string) result) -> ('a, string) result
(** Fold the same authoritative selection as {!by_execution_ids}, including
    ambiguous identities, without retaining full Tool bodies between callbacks.
    Every selected row is still read and validated. Callbacks follow the index's
    blocking policy, including its synchronous non-Eio fallback. They may be
    replayed after a source/index failure or a rotated snapshot. Use an immutable,
    restartable accumulator and only compute it, without Eio or external effects.
    A callback's semantic error is returned without rebuilding the index. *)

val addressed_rows :
  store:Dated_jsonl.t -> codebase:string -> keeper_names:string list ->
  limit:int -> offset:int -> (Yojson.Safe.t list, string) result
(** Exact newest-first page of the named Keepers' producer-addressed canonical
    tool rows; no name selects no row. Filtering precedes pagination, so [limit]
    and [offset] count no row of a Keeper that [keeper_names] leaves out. It
    uses immutable journal metadata, never current Git.
    Invalid observation metadata or ambiguous execution identity is an error.
    These refusals preserve the derived index. Rebuilding it would observe
    the same invalid or ambiguous ledger rows. *)

val fold_by_answer_source :
  store:Dated_jsonl.t -> keeper_name:string -> source_id:string ->
  init:'a -> f:('a -> Yojson.Safe.t -> ('a, string) result) -> ('a, string) result
(** Fold every authoritative Tool row carrying this exact answer input identity,
    independently of time windows or recent tails. An answer input row
    need not have an execution ID. The derived source index is
    rebuilt with the ledger and selected rows are revalidated. The callback runs
    in the blocking worker and must perform no Eio effects. No Tool bodies are
    retained between callback calls. This proves input membership, not causation. *)

type file_activity =
  { calls_in_window : int
  ; changes : Keeper_tool_call_file_change.t list
  ; incomplete_over_budget : int
  ; incomplete_malformed : int
  ; unattributed_over_budget : int
  ; unattributed_malformed : int
  }

val file_activity :
  store:Dated_jsonl.t ->
  codebase:string ->
  repo_id:string ->
  file_path:string ->
  from:float ->
  until:float ->
  (file_activity, string) result
(** Indexed file-change activity for one file of [repo_id] (whose catalog URL
    has canonical form [codebase]) over [[from, until)].

    Uses the covering [rows_ts] index for [calls_in_window], the partial
    file-change indexes ([rows_fc_codebase_file_ts] / [rows_fc_repo_file_ts])
    to select and read back only matching changes from the authoritative JSONL
    ledger in chronological order, and the covering partial index
    [rows_fc_unreadable_ts] for the four incomplete/unattributed counters
    (matching {!Keeper_tool_call_file_change.classify_all} semantics). *)

type repository_activity =
  { changes : Keeper_tool_call_file_change.t list
  ; incomplete : int
  ; unattributed : int
  }

val repository_activity :
  store:Dated_jsonl.t ->
  repo_id:string ->
  codebase:string option ->
  from:float ->
  until:float ->
  (repository_activity, string) result
(** Indexed file-change activity for [repo_id] (and optional canonical
    [codebase]) over [[from, until)], in chronological order. Each returned
    change is read back from the authoritative JSONL ledger and placed via
    {!Keeper_tool_call_file_change.in_repository}. *)

val forget_for_ledger : ledger_dir:string -> unit
(** Drop the open handle for this ledger. The file stays; the next read
    reopens it. For a caller that has just removed or replaced the ledger
    directory. *)

module For_testing : sig
  val schema_version : int
  (** The schema this reader installs and accepts on reopen. *)

  val select_execution_sql : string
  (** Exact query used by the batch reader, for query-plan regression checks. *)

  val calls_in_window_sql : string
  val keeperless_calls_in_window_sql : string
  val file_activity_changes_sql : string
  val file_activity_unreadable_counters_sql : string
  val file_activity_keeperless_unreadable_counters_sql : string
  val repository_activity_changes_with_codebase_sql : string
  val repository_activity_changes_without_codebase_sql : string
  val repository_activity_unreadable_counters_with_codebase_sql : string
  val repository_activity_unreadable_counters_without_codebase_sql : string
  val repository_activity_keeperless_unreadable_counters_sql : string
  (** Exact SQL queries used by {!file_activity} and {!repository_activity},
      for [EXPLAIN QUERY PLAN] zero-table-scan regression checks. *)

  val recent_rows :
    ?after_scan:(path:string -> unit) ->
    before_scan:(path:string -> unit) ->
    store:Dated_jsonl.t -> ?keeper_name:string -> n:int -> unit ->
    (Yojson.Safe.t list, string) result
  (** Act on a day file while a read of it is under way: [before_scan] once the
      index transaction has started, [after_scan] once the scan has met the end
      of the file and before the read looks at the file again. Both run in the
      blocking worker and must not use Eio effects. *)

  val empty_digest : Agent_core_sha256.t
  val extend_digest : Agent_core_sha256.t -> string -> Agent_core_sha256.t
  val digest_prefix :
    path:string -> from:int -> until:int -> Agent_core_sha256.t -> Agent_core_sha256.t option
  (** The continuity witness: [extend_digest digest line] is the next link of
      the chain, and [digest_prefix ~path ~from ~until digest] continues
      [digest] over the complete lines of [path] from [from], answering
      [None] unless a line ends exactly at [until]. Continuity records on disk
      hold these values in hex, so a change to either changes what every saved
      record matches. *)

  val blocking : (unit -> 'a) -> 'a
  (** Where the index does its file and SQLite work: from an Eio fiber, a
      system thread of the system-thread host's domain once the host is
      started, so the work never holds the calling domain's runtime lock and
      takes no pool worker. A pool job keeps the thread on its own domain;
      outside Eio the work runs in place. *)
end
