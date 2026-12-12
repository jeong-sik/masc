(** Unified per-Keeper Canonical Turn Store (SQLite WAL, off-domain).

    Single authoritative append-only turn journal shared across all Keeper
    runtimes ({!Agent_core_http}, {!Acp_cli}, {!Official_cli}) stored at
    [<keepers_dir>/<keeper_id>.canonical-turns.db] and registered in
    {!Server_tool_blob_scope}.

    {1 Invariants}
    - {b Cross-runtime continuity}: both Agent Core HTTP turns and ACP/Official
      CLI turns commit canonically on completion, closing the failover black
      hole where CLI turns previously wrote no Agent Core checkpoint.
    - {b Off-domain SQLite WAL}: every SQLite read and write executes off the
      main Eio domain via {!Domain_pool_ref.submit_io_or_inline} with
      [PRAGMA busy_timeout=5000], [PRAGMA auto_vacuum=INCREMENTAL],
      [BEGIN DEFERRED] for read snapshots, and [BEGIN IMMEDIATE] for writes.
    - {b Bounded disk lifecycle & purge cleanup}: superseded rows are pruned
      atomically ([DELETE FROM canonical_turns WHERE seq <= cutoff_seq]) when
      {!record_compaction_watermark} or {!record_history_reset} advances the
      cutoff floor, {!commit_turn} enforces a declarative safety retention cap
      of {!max_retained_turns} ([2000] newest turns) when compaction has not
      run, [PRAGMA incremental_vacuum(64)] reclaims freed pages post-commit
      whenever rows are pruned, and {!delete_store} removes
      [<keeper_id>.canonical-turns.db] plus [-wal]/[-shm]/[-journal] sidecars
      during Keeper purge.
    - {b Provider-neutral handoff}: {!load_handoff_context} combines the latest
      immutable {!Keeper_compaction.compaction_anchor} with all verbatim
      canonical turns after the anchor's settled turn
      ({!Keeper_compaction_atom.settled_turn}), preserving unbroken dialogue
      and tool context across HTTP <-> ACP/CLI failover.
    - {b Hard-cut layout}: the database carries [PRAGMA user_version]. A file
      whose tables were written under another version is refused with
      {!Schema_not_current}; nothing converts it. *)

module Turn_id := Ids.Turn_id

(** Closed algebraic sum of Keeper runtime families. *)
type runtime_kind =
  | Agent_core_http
  | Acp_cli
  | Official_cli

val runtime_kind_to_string : runtime_kind -> string
val runtime_kind_of_string : string -> (runtime_kind, string) result

(** One canonical committed Keeper turn persisted in SQLite WAL. *)
type canonical_turn =
  { turn_id : Turn_id.t
  ; parent_turn_id : Turn_id.t option
  ; runtime_kind : runtime_kind
  ; runtime_id : string
  ; user_input : string
  ; tool_calls_json : Yojson.Safe.t
  ; assistant_output : string
  ; usage_json : Yojson.Safe.t
  ; compaction_epoch_id : int option
  ; created_at : float
  ; input_speaker : Keeper_input_speaker.t option
      (** Who said [user_input], as the turn's input message carried it
          ({!Keeper_input_speaker}). [None] when that message had no readable
          speaker. {!messages_of_canonical_turn} stamps it back, so a rebuilt
          input says who said it as the original did. *)
  }

(** Provider-neutral handoff projection combining the latest compaction anchor
    with verbatim canonical turns committed after the anchor's settled turn. *)
type handoff_context =
  { anchor : Keeper_compaction.compaction_anchor option
  ; turns_after_anchor : canonical_turn list
  ; messages : Agent_core.Types.message list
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
          not read: a store written before the input speaker column (version
          2). Stop the server and delete the file with its
          [-wal]/[-shm]/[-journal] companions. *)
  | Compaction_store of Keeper_compaction.store_error
      (** The Keeper's compaction store failed: a read here goes through
          {!Keeper_compaction.latest_anchor} first. *)

val store_error_to_string : store_error -> string

(** Filename suffix of a Keeper's canonical turn WAL database
    ([".canonical-turns.db"]), registered with {!Server_tool_blob_scope}. *)
val db_suffix : string

(** Path to the Keeper's dedicated canonical turn WAL database:
    [<keepers_dir>/<keeper_id>.canonical-turns.db]. *)
val db_path : keepers_dir:string -> keeper_id:string -> string

(** Declarative upper bound on canonical turn rows retained in
    [<keeper_id>.canonical-turns.db] ([2000] newest turns) when compaction has
    not pruned older rows. Enforced inside {!commit_turn} followed by
    [PRAGMA incremental_vacuum(64)] whenever rows are pruned. *)
val max_retained_turns : int

(** Remove [<keepers_dir>/<keeper_id>.canonical-turns.db] together with its
    SQLite sidecars ([-wal], [-shm], [-journal]) off-domain during Keeper
    purge. Idempotent when files are already absent. *)
val delete_store
  :  keepers_dir:string
  -> keeper_id:string
  -> (unit, store_error) result

(** Decode all live JSON payloads ([tool_calls_json], [usage_json]) stored in
    a canonical turn WAL database for {!Tool_blob_maintenance} sweep-root
    scanning. Executes a read-only [BEGIN DEFERRED] snapshot off-domain. *)
val decode_live_blob_references_json : string -> (Yojson.Safe.t option, string) result

(** Atomically commit one canonical turn into
    [<keepers_dir>/<keeper_id>.canonical-turns.db] inside a [BEGIN IMMEDIATE]
    WAL transaction off-domain. When [parent_turn_id] is omitted, resolves the
    current latest committed [turn_id] atomically inside the same transaction
    (falling back to the latest post-reset compaction watermark's settled
    turn after compaction pruning) so the parent chain remains unbroken across
    runtime failover and compaction. Enforces [max_retained_turns] (default
    {!max_retained_turns} = [2000]) and runs [PRAGMA incremental_vacuum(64)]
    post-commit whenever older rows are pruned. *)
val commit_turn
  :  keepers_dir:string
  -> keeper_id:string
  -> ?parent_turn_id:Turn_id.t
  -> turn_id:Turn_id.t
  -> runtime_kind:runtime_kind
  -> runtime_id:string
  -> user_input:string
  -> input_speaker:Keeper_input_speaker.t option
  -> tool_calls_json:Yojson.Safe.t
  -> assistant_output:string
  -> usage_json:Yojson.Safe.t
  -> ?compaction_epoch_id:int
  -> ?max_retained_turns:int
  -> created_at:float
  -> unit
  -> (canonical_turn, store_error) result

(** List all canonical turns for [keeper_id] in monotonic commit sequence order. *)
val list_turns
  :  keepers_dir:string
  -> keeper_id:string
  -> (canonical_turn list, store_error) result

(** Read-only summary of [<keepers_dir>/<keeper_id>.canonical-turns.db] for
    dashboard/TUI Memory OS internals observability. Never creates a missing
    database file. *)
type stats =
  { present : bool
  ; turn_count : int
  ; latest_turn_id : Turn_id.t option
  ; latest_runtime_kind : runtime_kind option
  ; latest_runtime_id : string option
  ; latest_created_at : float option
  ; compaction_watermark_seq : int64 option
  ; compaction_watermark_epoch : int option
  ; history_resets_count : int
  ; latest_reset_at : float option
  }

val inspect_stats
  :  keepers_dir:string
  -> keeper_id:string
  -> (stats, store_error) result

(** Metadata key stamped on messages projected by {!messages_of_canonical_turn}
    ({!Keeper_turn_ref_metadata.canonical_key}), so deduplication and
    compaction atom naming recognize canonical turns structurally. *)
val canonical_turn_id_metadata_key : string

(** Project a single canonical turn into provider-neutral
    {!Agent_core.Types.message} records preserving user input, structured tool
    invocations, and assistant output. *)
val messages_of_canonical_turn : canonical_turn -> Agent_core.Types.message list

(** Record the sequence of the row whose [turn_id] is the committed
    [anchor]'s settled turn ({!Keeper_compaction_atom.settled_turn}) as its
    watermark in [<keepers_dir>/<keeper_id>.canonical-turns.db], and prune the
    rows through it. [Ok None] and no change when the anchor names no settled
    turn or no row carries it. Registered automatically with
    {!Keeper_compaction.set_on_canonical_epoch_committed}. *)
val record_compaction_watermark
  :  keepers_dir:string
  -> keeper_id:string
  -> anchor:Keeper_compaction.compaction_anchor
  -> (int64 option, store_error) result

(** Record an operator history-clear boundary ([reset_after_seq],
    [reset_after_anchor_epoch]) in [<keepers_dir>/<keeper_id>.canonical-turns.db]
    so subsequent {!load_handoff_context} and {!hydrate_missing_turns} calls
    never resurrect pre-clear compaction anchors or pre-clear canonical turns,
    and the next committed turn begins a fresh parent chain. *)
val record_history_reset
  :  keepers_dir:string
  -> keeper_id:string
  -> (unit, store_error) result

(** Clear assistant text from an accepted row whose final replay decision
    suppresses it. Preserves tool calls, usage, identity, and commit order.
    An absent row is left absent. *)
val suppress_assistant_output
  :  keepers_dir:string
  -> keeper_id:string
  -> turn_id:Turn_id.t
  -> (unit, store_error) result

(** Load the latest {!Keeper_compaction.latest_anchor} together with all
    verbatim canonical turns committed after the anchor's settled turn (or its
    recorded watermark once that row is pruned) and after any recorded
    history-reset boundary, projected into provider-neutral messages for
    HTTP <-> ACP/CLI handoff. *)
val load_handoff_context
  :  keepers_dir:string
  -> keeper_id:string
  -> (handoff_context, store_error) result

(** Hydrate canonical turns (and compaction anchor when [existing_messages]
    has no non-system conversation turns) that are missing from
    [existing_messages], matching structurally by [canonical_turn_id] /
    [masc.bridged_turn_ref] metadata with an order-aware sequential legacy
    fallback so cross-runtime failover never duplicates or drops turns. *)
val hydrate_missing_turns
  :  keepers_dir:string
  -> keeper_id:string
  -> existing_messages:Agent_core.Types.message list
  -> (Agent_core.Types.message list, store_error) result

(** Why a tail cannot give the answer {!hydrate_missing_turns} gives for the
    whole history. The newest stored turn is the latest of the stored turns
    the tail marks. *)
type whole_history_required =
  | No_conversation_in_tail
  (** The tail holds only system messages, so the messages before it
      decide whether the whole history has a conversation. *)
  | No_stored_turn_in_tail
  (** The tail marks none of the stored turns after the anchor. *)
  | Earlier_turn_marked_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }
  (** An earlier stored turn is marked at or after the newest one's last
      mark, so matching it moves past the newest one. *)
  | No_user_message_up_to_newest of { newest : Turn_id.t }
  (** No user message up to the newest one's last mark stops a reply
      search, so an input before the tail can match a reply after it. *)
  | Earlier_turn_text_after_newest of
      { turn_id : Turn_id.t
      ; newest : Turn_id.t
      }
  (** The input of an earlier stored turn, or the reply of one with no
      input, is unmarked where a match would end after the newest one. *)

val whole_history_required_to_string : whole_history_required -> string

type tail_hydration =
  | Hydrated of Agent_core.Types.message list
  | Whole_history_required of whole_history_required

(** {!hydrate_missing_turns} for a tail of the history whose first message is
    message [first_message] of the whole history. Stored turns are matched in
    order, each from where the one before it ended, and a turn's mark
    outranks its text. When no earlier stored turn can end a match after the
    newest one's last mark, the whole history's matching reaches the newest
    one there too, and every later turn then reads only the tail. So the
    answer is the same. Otherwise it is [Whole_history_required]. With
    [first_message] 0 it answers as {!hydrate_missing_turns}. Read-only. *)
val hydrate_missing_turns_after
  :  keepers_dir:string
  -> keeper_id:string
  -> first_message:int
  -> tail_messages:Agent_core.Types.message list
  -> (tail_hydration, store_error) result
