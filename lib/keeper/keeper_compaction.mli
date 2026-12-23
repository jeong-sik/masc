(** Provider-neutral anchored compaction of a Keeper's conversation history.

    {1 Core invariants}
    - {b Immutable anchors}: each compaction epoch folds the newly evicted
      atoms past the summary's front onto an immutable {!compaction_anchor}.
      Each observation names the atom it came from
      ({!Keeper_compaction_atom.name}) in the list that folded it, and the
      atoms are archived verbatim in per-Keeper SQLite WAL
      ([<keepers_dir>/<keeper_id>.compaction.db]).
    - {b Coverage by name}: an anchor records the front of the conversation it
      covers as a {!Keeper_compaction_atom.coverage}, named by Keeper turn and
      atom ordinal, and each epoch records the kind of list it was written over
      ({!Keeper_compaction_atom.frame}). A producer reads the coverage of the
      latest epoch over its own kind of list to decide what to archive; the
      summary and the per-turn consumer read the furthest of the two kinds'
      latest boundaries ({!Keeper_compaction_atom.front}).
      Each finds a boundary in its own message list by reading message
      metadata; nothing is serialized or hashed to compare.
    - {b Structural triggers only}: compaction triggers strictly from an
      explicit provider hard-context limit or typed [ContextOverflow]
      ({!compaction_trigger}). Cumulative turn, time, token, or cost gates are
      forbidden.
    - {b Off-domain WAL isolation}: every SQLite read and write executes off
      the main Eio domain via {!Domain_pool_ref.submit_io_or_inline} in SQLite
      WAL mode so readers never block writers or sibling Keepers. *)

(** Immutable structured anchor carried across compaction epochs.

    When accumulated observations exceed the anchor budget, the oldest turns
    roll off the pinned anchor and [archived_epochs_through] records the
    highest epoch rolled off; the atoms stay in [archived_atoms]. *)
type compaction_anchor =
  { epoch_id : int
  ; coverage : Keeper_compaction_atom.coverage
  ; archived_epochs_through : int option
  ; active_intent : string
  ; observations : (Keeper_compaction_observation.t * Keeper_compaction_atom.name) list
  }

(** Closed sum of lawful compaction triggers. Only explicit provider context
    boundaries trigger compaction; cumulative turn/cost/time gates are absent
    by construction. *)
type compaction_trigger =
  | Provider_context_overflow of { provider_limit_tokens : int option }
  | Provider_counted_window of
      { used_tokens : int
      ; limit_tokens : int
      }
      (** An agent's own session reached its window by the tokens the agent
          counted ([usage_update.used] of an ACP client), before it refused
          anything. *)
  | Explicit_hard_limit of
      { capacity_bytes : int
      ; observed_bytes : int
      }

type store_error =
  | Sqlite_error of
      { operation : string
      ; detail : string
      }
  | Corrupt_record of
      { context : string
      ; detail : string
      }
  | Schema_not_current of
      { path : string
      ; found : int64
      }
      (** The database holds tables under a [user_version] this build does
          not read: a store written before the atom-coverage hard cut. Stop
          the server and delete the file with its [-wal]/[-shm]/[-journal]
          companions. *)
  | Invalid_eviction of string
      (** The producer named an atom index outside its own list. *)

val store_error_to_string : store_error -> string

(** Register a process-wide callback notified whenever a new immutable
    compaction epoch commits (used by {!Keeper_memory_writers} to drive
    structural Librarian molting without a module cycle). Carries [keepers_dir]
    so multi-workspace hosts notify only the matching workspace. The watermark,
    structural and per-call observers run in that order after commit. Global
    observer failures are logged. Reserved exceptions and any per-call failure
    propagate in order after all observers have been attempted. *)
val set_on_epoch_committed :
  (keepers_dir:string -> keeper_id:string -> compaction_anchor -> unit) option -> unit

(** Register the canonical-turn watermark observer notified with each newly
    committed anchor (used by {!Keeper_canonical_turn_store} to prune the rows
    through the anchor's settled turn without a module cycle). *)
val set_on_canonical_epoch_committed :
  (keepers_dir:string -> keeper_id:string -> compaction_anchor -> unit) option -> unit

(** Strict JSON codecs (fail-closed on unknown/missing fields). *)
val anchor_to_json : compaction_anchor -> Yojson.Safe.t
val anchor_of_json : Yojson.Safe.t -> (compaction_anchor, string) result

val trigger_to_json : compaction_trigger -> Yojson.Safe.t
val trigger_of_json : Yojson.Safe.t -> (compaction_trigger, string) result

(** Render an immutable {!compaction_anchor} as a pinned [Agent_core.Types.message]
    tagged with {!Runtime_model_input_tail_window.compaction_anchor_metadata}.
    Each run of observations from one atom starts with its name. Indented
    continuations keep that attribution until the next named atom. *)
val anchor_to_message : compaction_anchor -> Agent_core.Types.message

val compaction_bytes_per_token : int
val compaction_bytes_of_tokens : int -> int

(** Structural byte ceiling for a pinned compaction anchor derived strictly from
    the explicit provider window ([capacity_bytes - reserved_bytes]), preventing
    monotonic anchor growth from crowding out the live retained tail. *)
val anchor_budget_for_window : capacity_bytes:int -> reserved_bytes:int -> int

(** The byte budget an anchor committed for [trigger] is bounded to:
    [max_anchor_bytes] when given, otherwise [turn.compaction_anchor_max_bytes],
    lowered to {!anchor_budget_for_window} over the window the trigger names
    when that is smaller.
    @raise Env_config_core.Config_error when the setting is not positive.
    The loader refuses such a value at boot, so a running server does not
    reach it. *)
val effective_anchor_budget : ?max_anchor_bytes:int -> compaction_trigger -> int

(** When [measure_message_bytes (anchor_to_message anchor)] exceeds
    [max_anchor_bytes], drop the oldest turns whole, every observation of a
    turn together (recording [archived_epochs_through]), until the pinned
    anchor fits. A turn is a run of consecutive observations of one turn id;
    a turn folded again later in the list is a newer run, and its earlier
    copy leaves first. When the newest turn alone still does not fit, drop
    its oldest entries of the heaviest
    observation type, then shorten [active_intent] if it still does not. The
    dropped observations' atoms stay in [archived_atoms]. *)
val bound_anchor_to_budget
  :  measure_message_bytes:(Agent_core.Types.message -> int)
  -> max_anchor_bytes:int
  -> compaction_anchor
  -> compaction_anchor

(** {1 Per-Keeper SQLite WAL Store (Off-Domain via Domain_pool_ref)} *)

(** Filename suffix of a Keeper's compaction WAL database ([".compaction.db"]),
    registered with {!Server_tool_blob_scope} for blob-sweep reference scanning. *)
val db_suffix : string

(** Path to the Keeper's dedicated compaction WAL database:
    [<keepers_dir>/<keeper_id>.compaction.db]. *)
val db_path : keepers_dir:string -> keeper_id:string -> string

(** Decode the JSON payloads that can hold blob references
    ([compaction_epochs] anchors and [archived_atoms] messages) for
    {!Tool_blob_maintenance} sweep-root scanning. A store this build does not
    read is an [Error], so the sweep stops instead of deleting what it could
    not scan. *)
val decode_live_blob_references_json : string -> (Yojson.Safe.t option, string) result

(** The summary of [keeper_id]'s running conversation: the latest committed
    compaction anchor, or [Ok None] when no epoch has been committed yet or
    the last thing committed is a clear ({!clear_summary}). Non-blocking
    SQLite WAL read executed off-domain via
    {!Domain_pool_ref.submit_io_or_inline}. *)
val latest_anchor
  :  keepers_dir:string
  -> keeper_id:string
  -> (compaction_anchor option, store_error) result

(** The conversation the summary told of is over. {!latest_anchor} is [None]
    from here on, and the next summary folds onto none, names no person
    request archived before this, and starts over a list with nothing
    archived. The archived messages stay in the store as evidence.

    It commits an epoch that covers nothing over each kind of list, and
    returns the last epoch's number, which {!Keeper_canonical_turn_store}
    keeps beside its own reset; epochs committed later have a greater one. It
    writes nothing and returns that number when the last epoch is a clear
    already, and [0] when the Keeper has no summary. Only for a Keeper with no
    turn running, since a turn holds the summary it started with. No observer
    is told. *)
val clear_summary : keepers_dir:string -> keeper_id:string -> (int, store_error) result

(** Read-only summary of [<keepers_dir>/<keeper_id>.compaction.db] for
    dashboard/TUI Memory OS internals observability. Never creates a missing
    database file. *)
type stats =
  { present : bool
  ; epoch_count : int  (** Every committed epoch, those of a clear included. *)
  ; latest_anchor : compaction_anchor option
  ; archived_atom_count : int
  ; anchor_bytes : int
  }

val inspect_stats
  :  keepers_dir:string
  -> keeper_id:string
  -> (stats, store_error) result

(** Run non-destructive SQLite maintenance on an existing compaction store
    off-domain via {!Domain_pool_ref.submit_io_or_inline}: sets
    [PRAGMA busy_timeout=5000] and [PRAGMA synchronous=NORMAL], then runs
    [PRAGMA optimize], [PRAGMA incremental_vacuum(vacuum_pages)] when
    [PRAGMA auto_vacuum] is [INCREMENTAL] ([2]), and
    [PRAGMA wal_checkpoint(PASSIVE)]. Preserves every committed epoch, anchor,
    and archived atom (no wall-clock or history pruning).

    Never creates a missing database. Absent files, zero-byte files with no
    SQLite companions, and files holding no compaction tables yet return
    [Ok ()].

    Returns [Error (Sqlite_error _)] when [vacuum_pages <= 0], when the file
    or companion cannot be inspected/opened, or when writer lock contention
    exceeds the 5s [busy_timeout] (or another SQLite error occurs). Periodic
    maintenance callers treat errors best-effort, logging at [debug] and
    continuing with sibling keepers. Returns [Error (Schema_not_current _)]
    for pre-hard-cut schemas whose [user_version] is not current. *)
val maintain
  :  keepers_dir:string
  -> keeper_id:string
  -> ?vacuum_pages:int
  -> unit
  -> (unit, store_error) result

(** {1 Producers and the consumer} *)

(** [offered] without its synthetic preamble, and how many of its atoms the
    start projection [windowed] left out from the front. The official-client
    runtimes cut a Start seed this way. *)
val prefix_eviction_of_window
  :  offered:Agent_core.Types.message list
  -> windowed:Agent_core.Types.message list
  -> Agent_core.Types.message list * int

(** Fold the atoms of [messages] that [eviction] drops onto the Keeper's
    latest anchor and commit a new immutable epoch inside a single
    [BEGIN IMMEDIATE] SQLite transaction off-domain.

    [frame] is the kind of list [messages] is. Which atoms are already
    archived comes from the latest epoch committed over the same [frame]:
    atoms it covers, or archived past its boundary, are skipped. An epoch over
    the other kind counts its names in a different list, so it skips nothing
    here. When no evicted atom is new the call commits nothing and returns
    [Ok None].

    The summary folds onto the latest epoch of either kind, and only the new
    atoms past the furthest front either kind has reached
    ({!Keeper_compaction_atom.front}) join it. A new atom at or before that
    front is archived but left out of the summary.

    Two cases still put a turn out of order or twice in the observations:
    - Completed tool rounds the Agent Core window drops from the turn in
      progress ([eviction.later]) join the summary when dropped, so turns the
      window evicts afterwards follow them.
    - A latest boundary may name a turn [messages] does not hold
      ({!Keeper_compaction_atom.Front_at_least}), such as when its canonical
      row was not committed. The front is then a lower bound, and new
      atoms past it may belong to turns the summary holds. They join the
      observations again, but no atom at or before the last one whose turn an
      observation of the latest anchor names sets the active intent: its
      request is no newer than the summary's. Observations of tool rounds
      still archived past a boundary ([beyond]) do not count, because the
      summary has not taken their turn's request.

    When no atom of [messages] belongs to a turn an observation names, nothing
    holds the active intent back. A canonical turn list whose covered rows
    were pruned holds only newer turns.

    The new atoms are secret-redacted and archived verbatim. The committed
    anchor is always bounded via {!bound_anchor_to_budget} to
    {!effective_anchor_budget}. If a submitted worker commits while the
    caller is cancelled, the caller attempts notification after joining the
    worker and before propagating cancellation. Rollback and duplicate turns
    leave no notification. *)
val compact_evicted_messages
  :  ?redact:Keeper_secret_redaction.t
  -> ?max_anchor_bytes:int
  -> ?measure_message_bytes:(Agent_core.Types.message -> int)
  -> ?on_epoch_committed:(compaction_anchor -> unit)
  -> keepers_dir:string
  -> keeper_id:string
  -> trigger:compaction_trigger
  -> frame:Keeper_compaction_atom.frame
  -> messages:Agent_core.Types.message list
  -> eviction:Keeper_compaction_atom.eviction
  -> unit
  -> (compaction_anchor option, store_error) result

(** An epoch {!compact_evicted_messages} would commit, folded over the store
    as it stood and not written. A request can carry it before the store
    holds it (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted). *)
type prepared_anchor

(** The anchor a prepared epoch carries: numbered one past the latest epoch
    it was folded over. {!commit_prepared_anchor} commits this anchor when
    the store has not moved since. *)
val prepared_anchor : prepared_anchor -> compaction_anchor

(** {!compact_evicted_messages} without the write. The fold runs inside one
    read transaction and returns the epoch it would commit, or [Ok None] when
    no evicted atom is new. No epoch and no archived atom is written; a
    missing database gets its empty schema, as the commit would give it. *)
val prepare_evicted_anchor
  :  ?redact:Keeper_secret_redaction.t
  -> ?max_anchor_bytes:int
  -> ?measure_message_bytes:(Agent_core.Types.message -> int)
  -> keepers_dir:string
  -> keeper_id:string
  -> trigger:compaction_trigger
  -> frame:Keeper_compaction_atom.frame
  -> messages:Agent_core.Types.message list
  -> eviction:Keeper_compaction_atom.eviction
  -> unit
  -> (prepared_anchor option, store_error) result

(** Commit a prepared epoch as {!compact_evicted_messages} commits: the fold
    runs again under the write lock over the same messages and eviction.
    Over a store that has not moved since the prepare, the committed anchor
    is {!prepared_anchor}, so a request that carried it and the requests
    after the commit carry the same bytes. An epoch committed in between is
    folded onto, never overwritten, and atoms it already archived are not
    archived again; [Ok None] when it left nothing new. *)
val commit_prepared_anchor
  :  ?on_epoch_committed:(compaction_anchor -> unit)
  -> prepared_anchor
  -> (compaction_anchor option, store_error) result

(** The part of [messages], a message history, after both the furthest front
    [latest] covers ({!Keeper_compaction_atom.front}) and the last inline
    compaction anchor message. Returns [messages] unchanged when neither is in
    it. A latest boundary whose turn [messages] does not hold cuts nothing, so
    the cut may land before the previous call's. It never lands past a turn a
    summary holds, though a boundary written over the canonical turn list
    also cuts the tool rounds of the turns it covers, which that summary does
    not hold: the cut decides only which tools the next turn carries. Reads
    message metadata once; nothing is serialized or hashed. *)
val messages_after_front
  :  latest:Keeper_compaction_atom.latest
  -> Agent_core.Types.message list
  -> Agent_core.Types.message list

(** {!messages_after_front} under the two kinds' latest epochs, or [messages]
    unchanged when no epoch is committed. The cut decides only which tools
    the next turn carries, so an epoch over the canonical turn list may cut
    the message history too. [Error] when the store cannot be read, for
    example {!Schema_not_current}. *)
val live_history_after_latest_anchor
  :  keepers_dir:string
  -> keeper_id:string
  -> Agent_core.Types.message list
  -> (Agent_core.Types.message list, store_error) result
