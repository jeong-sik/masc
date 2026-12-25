(** Keeper_types_support — model selection, path utilities,
    and JSONL append/rotation helpers.

    Extracted from keeper_types.ml to reduce file size.
    Depends only on Keeper_config (no Keeper_types dependency). *)

include module type of Keeper_config

(** Resolve the trace base directory ([.masc/traces]) for [config],
    creating it if missing. *)
val session_base_dir_ : Workspace.config -> string

(** Date-split metrics store: [.masc/keepers/<name>/metrics/YYYY-MM/DD.jsonl].
    Cached per keeper name so all callers share the same Eio.Mutex. *)
val keeper_metrics_store : Workspace.config -> string -> Dated_jsonl.t

val append_keeper_metrics : Workspace.config -> string -> Yojson.Safe.t -> unit
(** Canonical turn/heartbeat metric writer. Uses the same cached store as
    [keeper_metrics_store], with [metrics.store_max_bytes] captured at open.
    After the row is written it announces
    [Workspace_dataset_event.Keeper_metrics] for that keeper to the
    workspace's observers, and calls the observer of
    {!install_cost_row_written_observer} unless the row is a heartbeat. The
    server's observer announces [Workspace_dataset_event.Keeper_costs]. *)

val install_cost_row_written_observer : (base_path:string -> unit) -> unit
(** Install the function called after each appended row the cost window
    counts (a turn, or a row of a kind it cannot read; not a heartbeat), with
    the [base_path] of the workspace the ledger belongs to. The default does
    nothing. The observer must not yield and must not raise, as for
    {!Workspace_dataset_event.announce}: the writer calls it right after the
    append. *)

(** Canonical base directory of {!keeper_metrics_store}. *)
val keeper_metrics_dir : Workspace.config -> string -> string

val keeper_store_location :
  Workspace.config -> string -> Dated_jsonl.Store.Keeper.t -> Dated_jsonl.Store.location
(** Where one of a keeper's date-split stores lives. A path: the file system
    is not looked at and nothing is made. The store's append makes its
    directories. *)

val execution_receipts_dirname : string
(** Runtime subdirectory under each keeper directory for date-split execution
    receipt JSONL. *)

val execution_receipt_schema : string
(** JSONL schema tag for execution receipt rows. *)

(** Date-split execution-receipt store:
    [.masc/keepers/<name>/execution-receipts/YYYY-MM/DD.jsonl]. *)
val keeper_execution_receipt_store : Workspace.config -> string -> Dated_jsonl.t

(** Date-split TurnRecord store:
    [.masc/keepers/<name>/turn-records/YYYY-MM/DD.jsonl]. *)
val keeper_turn_record_store : Workspace.config -> string -> Dated_jsonl.t

(** Date-split exact provider-input snapshot store:
    [.masc/keepers/<name>/provider-inputs/YYYY-MM/DD.jsonl]. Each row joins to
    one TurnRecord through [turn_ref] and owns content-addressed references to
    the system prompt, transmitted messages, and tool schemas. *)
val keeper_provider_input_store : Workspace.config -> string -> Dated_jsonl.t
val keeper_provider_input_message_rows_store : Workspace.config -> string -> Dated_jsonl.t

(** Date-split per-turn assembled prompt capture store:
    [.masc/keepers/<name>/prompt-captures/YYYY-MM/DD.jsonl]. Each row joins to
    one TurnRecord through [turn_ref] and owns content-addressed references to
    the redacted prompt blocks, extra context, and issued system prompt. *)
val keeper_prompt_capture_store : Workspace.config -> string -> Dated_jsonl.t

(** Per-keeper AGENT_CORE raw-trace store directory:
    [.masc/keepers/<name>/raw-traces/]. One JSONL file per keeper turn —
    a fresh file per turn keeps [Agent_core.Raw_trace.create] from scanning
    previous turns' data, so a corrupt or oversized historical trace can
    never block keeper dispatch. Path derivation only; no filesystem
    effects. *)
val keeper_raw_trace_dir : Workspace.config -> string -> string

(** File extension of a per-turn raw-trace file, including the dot. The
    retention scan and {!Keeper_autonomous_turn_source}'s read
    both select directory entries by this suffix. *)
val raw_trace_file_extension : string

(** Fresh per-turn raw-trace file path under {!keeper_raw_trace_dir}.
    Ensures the directory exists (keeper dir included) and returns a path
    that does not collide with any previous turn's file, so the AGENT_CORE sink
    starts from an empty file. Raises when the directory cannot be
    created — callers on the dispatch path must degrade, not fail the
    turn (see [Keeper_turn_raw_trace.create]). *)
val keeper_raw_trace_turn_path : Workspace.config -> string -> string

(** Per-trace session directory under [.masc/traces/<trace_id>]. *)
val keeper_session_dir : Workspace.config -> string -> string

(** The two history files under a trace's session directory. *)
val history_file_name : string
val internal_history_file_name : string

val keeper_history_path : Workspace.config -> string -> string
val keeper_internal_history_path : Workspace.config -> string -> string

(** Where a history message came from. Every persisted message names one,
    and the history file it goes to follows from it. *)
type history_source =
  | Direct_user  (** A request someone sent the keeper. *)
  | Direct_assistant  (** The keeper's reply to that request. *)
  | World_state_prompt
      (** The prompt the runtime builds for an internal turn. It is not
          written to either history file. *)
  | Internal_assistant
      (** The keeper's answer on an internal turn, written to
          [history.internal.jsonl]. *)

(** The word stored under a history line's [source] key. *)
val history_source_to_string : history_source -> string

(** The source a stored [source] word names, matched exactly. [None] for any
    other text, including a line that carries no [source]. *)
val history_source_of_string : string -> history_source option

(** [World_state_prompt] and [Internal_assistant]: turn-internal text, not
    conversation. *)
val is_internal_history_source : history_source -> bool

(** Where a Keeper's decision record is. A path: the file system is not
    looked at and nothing is made. The write of a row makes the keepers
    directory ({!append_jsonl_line}, {!append_decision_record}). *)
val keeper_decision_log_path : Workspace.config -> string -> string

(** Append [json] as a single UTF-8-repaired JSONL line to [path]. The
    directory of [path] is made when it is not there, by the write
    ({!Fs_compat.append_jsonl_rows}); a caller does not make it first.

    A file that has reached the configured size threshold is rotated first.
    Keeps at most [Env_config.KeeperMetrics.max_rotated_files] numbered
    backups (.1, .2, ...). Zero retention discards the old current file and
    backups. Decreasing retention prunes excess backups on the next rotation.
    Only canonical positive decimal backup suffixes belong to this writer;
    unrelated names are preserved. Directories are never recursively removed.
    A nonpositive size threshold disables rotation and retention cleanup.

    Callers that append to one path at the same time take turns, so a full
    file is rotated once and its rows stay in the backup.

    @raise Fs_compat.Append_io_error when the JSONL write fails.
    @raise Unix.Unix_error when the directory cannot be made. *)
val append_jsonl_line : string -> Yojson.Safe.t -> unit

val append_decision_record : Workspace.config -> string -> Yojson.Safe.t -> unit
(** Append a row to the Keeper's [decisions.jsonl] ({!keeper_decision_log_path})
    and announce [runtime_metrics]. Rotates, takes turns and raises as
    {!append_jsonl_line} does. *)
