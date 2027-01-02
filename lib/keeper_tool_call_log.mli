(** Keeper_tool_call_log — Full I/O logging for keeper tool calls.

    Persists complete tool call records to [.masc/tool_calls/YYYY-MM/DD.jsonl].
    Used by dashboard tool-call inspector for debugging. What a row holds, and
    the reading of its fields, is {!Keeper_tool_call_row}'s.

    @since 2.249.0 *)

type written = { canonical_masc_root : string; keeper_name : string }

val subscribe_written : (written -> unit) -> (unit -> unit)
(** Observe each actual JSONL row commit, including async flushes and a
    commit followed by retention/cleanup failure. The metadata belongs to the
    store captured by that append, even after reinitialization. Root resolution
    happens during [init], not in the commit callback. Callbacks must not
    block or yield; listener exceptions do not replace the append outcome. *)

type turn_ctx_cell = Keeper_tool_call_log_context.cell
(** Per-run turn-context carrier. Created once per
    [run_turn] invocation and threaded to every context reader of the
    same run, so concurrent runs of one keeper cannot overwrite each
    other's attribution. *)

val create_turn_ctx_cell : unit -> turn_ctx_cell

val set_turn_context :
  cell:turn_ctx_cell ->
  ?agent_name:string ->
  ?turn_kind:Turn_record.turn_kind ->
  ?lane:string ->
  ?tool_choice:string ->
  ?thinking_enabled:bool ->
  ?prompt_fingerprint:string ->
  ?trace_id:string ->
  ?session_id:string ->
  ?turn:int ->
  ?keeper_turn_id:int ->
  ?task_id:string ->
  ?sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile ->
  ?sandbox_root:string ->
  ?sandbox_roots:string list ->
  ?network_mode:Keeper_types_profile_sandbox.network_mode ->
  ?runtime_profile:string ->
  ?answer_source_ids:string list ->
  ?causal_origin:Causal_origin.t ->
  unit ->
  unit
(** [set_turn_context ~cell ...] stores the current effective turn policy
    for subsequent tool-call logs emitted during this run. *)

val get_turn_context :
  cell:turn_ctx_cell ->
  unit ->string option * string option * bool option * string option * string option * string option * int option * int option * string option * string option * string option
(** Returns [(lane, tool_choice, thinking_enabled, trace_id,
    prompt_fingerprint, session_id, turn, keeper_turn_id, task_id,
    sandbox_profile, network_mode)] for
    the run, or [None] values when no turn context has
    been recorded. *)

val runtime_observability_contract_json_for_call :
  keeper_name:string ->
  cell:turn_ctx_cell ->
  unit ->
  Yojson.Safe.t
(** [runtime_observability_contract_json_for_call ~keeper_name ~cell ()]
    returns the observability projection from the run's turn context. *)

val action_radius_json_for_call :
  cell:turn_ctx_cell ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  duration_ms:float ->
  ?error:string ->
  ?endpoint:string ->
  unit ->
  Yojson.Safe.t
(** [action_radius_json_for_call ...] derives the canonical action radius
    from a keeper tool call and its current sandbox context. [endpoint] is
    the registered endpoint the call named, when it named one. *)

val execution_evidence_metadata : (string * Yojson.Safe.t) list -> Yojson.Safe.t
(** Tool-result metadata carrying a completed Execute's audit fields (shell
    receipts, sandbox labels, a captured stream's output completeness). A
    direct call's metadata reaches the tool-call hook and is not part of the
    provider request, so these fields are recorded without being sent to the
    model (#39035). *)

val execution_evidence_of_metadata : Yojson.Safe.t option -> Yojson.Safe.t option
(** The audit object {!execution_evidence_metadata} put in tool-result
    metadata, or [None] when the metadata carries none. *)

val init : base_path:string -> unit -> unit
(** [init ~base_path ()] creates the Dated_jsonl store under
    [<base>/.masc]. Call once at startup. The server's prune pass removes its day files
    by age. *)

val start_flush_fiber : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** [start_flush_fiber ~sw ~clock] enables bounded asynchronous appends and
    starts a background drain fiber. Callers that only invoke [init] keep the
    legacy synchronous append behavior, which is useful for CLI and tests. *)

type flush_completion =
  | All_committed
  | All_committed_with_post_commit_failures of exn * exn list

val flush_committed : unit -> flush_completion
(** Drain under the shared append lock. Post-commit failures are retained in
    the receipt while draining continues; an uncommitted failure requeues its
    row and raises. Cancellation always propagates. A returned receipt means
    the drain reached an empty queue with every taken row committed. *)

val flush_now : unit -> unit
(** Drain queued asynchronous appends immediately. Intended for shutdown and
    focused tests. An uncommitted failure requeues the row and raises. Post-commit failures
    are raised after draining the remaining rows; returning
    normally means every row taken by this drain committed. *)

val store : unit -> Dated_jsonl.t option
(** [store ()] is the initialized durable store, if any. *)

val store_dir : unit -> string option
(** [store_dir ()] returns the initialized durable store directory, if any. *)

val current_log_path : unit -> string option
(** [current_log_path ()] returns today's JSONL file path for the initialized
    durable store, if any. The file may not exist yet when no tool call has
    been appended today. *)

val configured_masc_root : unit -> string option
(** [configured_masc_root ()] returns the MASC root passed to [init], even if
    the store failed to open. Runtime sidecars use this to keep their durable
    projections under the same root. *)

val log_row : ?on_committed:(unit -> unit) -> Keeper_tool_call_row.call -> unit
(** Append the row of one call.

    An ordinary row goes through the queue once {!start_flush_fiber} runs. A
    full queue drops it, and that and a failed append are logged and counted.
    The append is synchronous, and its failure is raised, when
    [on_committed] is given or when the row alone keeps something the call said
    ({!Keeper_tool_call_row.names_what_must_last}). Without a store such a call
    raises too.

    [on_committed] runs after the row is in the file. It is for an exact
    completion notice, whose readers must not race the queue. *)

val log_call :
  keeper_name:string ->
  tool_name:string ->
  input:Yojson.Safe.t ->
  output_text:string ->
  duration_ms:float ->
  wire_outcome:Tool_result.tool_call_outcome ->
  ?record_kind:Keeper_tool_call_row.record_kind ->
  ?model:string ->
  ?agent_name:string ->
  ?turn_kind:Turn_record.turn_kind ->
  ?lane:string ->
  ?tool_choice:string ->
  ?thinking_enabled:bool ->
  ?prompt_fingerprint:string ->
  ?execution_id:Ids.Execution_id.t ->
  ?tool_observation:Tool_observation.t ->
  ?physical_execution_id:Ids.Execution_id.t ->
  ?tool_use_id:string ->
  ?planned_index:int ->
  ?batch:Agent_core.Tool_contract.batch_observation ->
  ?batch_index:int ->
  ?batch_size:int ->
  ?execution_mode:Agent_core.Tool_contract.execution_mode ->
  ?typed_result:Tool_result.result ->
  ?disposition:
    (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition ->
  ?file_change_evidence:Keeper_file_change_evidence.t ->
  ?file_target:Keeper_file_target.t ->
  ?board_action_evidence:(Board_tool_evidence.t, string) result ->
  ?execution_evidence:Yojson.Safe.t ->
  ?artifact_refs:Tool_output.artifact_ref list ->
  ?mcp_view:Keeper_mcp_view.t ->
  ?mcp_images:Tool_output.artifact_ref list ->
  ?made_attachments:Agent_core_sha256.t list ->
  ?trace_id:string ->
  ?session_id:string ->
  ?turn:int ->
  ?keeper_turn_id:int ->
  ?task_id:string ->
  ?sandbox_profile:string ->
  ?endpoint:string ->
  ?sandbox_root:string ->
  ?sandbox_roots:string list ->
  ?network_mode:Keeper_types_profile_sandbox.network_mode ->
  ?runtime_profile:string ->
  ?answer_source_ids:string list ->
  ?result_bytes:int ->
  ?input_fingerprint:string ->
  ?output_fingerprint:string ->
  ?on_committed:(unit -> unit) ->
  unit ->
  unit
(** {!log_row} of a call whose fields are given one by one.
    {!Keeper_tool_call_row.call} says what each argument means, and an argument
    left out is a field left out of the row. [record_kind] defaults to
    [Tool_call]. *)

type index_error = Index_unavailable of string
(** The derived read index could not be opened, advanced, or read
    back; the string is the index's own detail. Every reader below returns it
    rather than an empty list, so a caller can tell a ledger with no rows from
    a ledger it could not read. *)

val read_addressed :
  base_path:string -> codebase:string -> keeper_names:string list ->
  limit:int -> offset:int -> (Yojson.Safe.t list, index_error) result
(** Read the named Keepers' canonical addressed tool facts for the explicit
    workspace, paged as {!Keeper_tool_call_index.addressed_rows} says. A row
    holds the call's input and output, so a caller that answers a person names
    only the Keepers that person may read. Facts with producer observations
    committed synchronously; no IDE sink is consulted. Source/index corruption
    is an error, not an empty activity page. *)

val read_recent_turn_rows :
  keeper_name:string ->
  max_turns:int ->
  range:Keeper_tool_call_index.turn_range ->
  holds:(trace:string option -> turn:int -> bool) ->
  ((int * Yojson.Safe.t) list, index_error) result
(** Whole turns in the running conversation, with their source positions.
    See {!Keeper_tool_call_index.recent_turn_rows}. *)

val read_recent :
  ?keeper_name:string ->
  ?n:int ->
  unit ->
  (Yojson.Safe.t list, index_error) result
(** [read_recent ?keeper_name ?n ()] returns the [n] most recent entries,
    oldest first, optionally only one keeper's. Default [n=100].

    The answer is exact: [n] rows come back whenever the store holds [n] for
    that keeper, so a short answer means the store is short.

    Answered from the derived read index, which advances itself to
    the store's current end before the query and names rows the store is then
    read for - the store stays the authority. An index that cannot be built
    or read is [Error (Index_unavailable detail)] rather than fallen back from
    or answered as empty, so there is one read path and its failure is the
    caller's to state. An unconfigured store is [Ok []]. *)

val fold_spans :
  start:(ledger_from:float option -> Keeper_tool_call_index.span list * 'a) ->
  wants:(keeper_name:string -> tool:string -> bool) ->
  f:('a -> keeper_name:string -> Yojson.Safe.t -> 'a) ->
  ('a, index_error) result
(** Fold rows by {!Keeper_tool_call_index.fold_spans}, whose rules for [start],
    [wants] and [f] hold here. An unconfigured store has no [ledger_from] and
    folds nothing. *)

val read_file_activity :
  codebase:string ->
  repo_id:string ->
  file_path:string ->
  window_hours:float ->
  unit ->
  (Keeper_tool_call_index.file_activity, index_error) result
(** Indexed file-change activity for one file of [repo_id] over the trailing
    [window_hours], answered through {!Keeper_tool_call_index.file_activity}.

    Returns [Error (Index_unavailable _)] when the configured store failed to
    open or the derived index cannot be advanced or read back — never silently
    falls back to an empty answer. An unconfigured store (never initialized)
    returns empty activity. *)

val read_repository_activity :
  repo_id:string ->
  codebase:string option ->
  window_hours:float ->
  unit ->
  (Keeper_tool_call_index.repository_activity, index_error) result
(** Indexed file-change activity for [repo_id] over the trailing [window_hours],
    answered through {!Keeper_tool_call_index.repository_activity}.

    Returns [Error (Index_unavailable _)] on store or index failure rather than
    silently returning empty activity. An unconfigured store returns empty
    activity. *)

val file_change_tally :
  ?keeper_name:string ->
  window_hours:float ->
  unit ->
  Keeper_tool_call_file_change.tally
(** The file changes in the trailing [window_hours], as a sealed tally.

    Reads only what the store gained since the last call with the same
    [(keeper_name, window_hours)]: the store is append-only per day file, so a
    caller ten seconds apart reads the appended bytes rather than the window.
    Measured 2026-09-06, a 24h window was 242MB against about 15MB appended in
    a busy hour.

    The carried tally is dropped and refolded when the window's day range moves
    — an unreadable row carries no timestamp, so a folded tally cannot drop
    what aged out. That happens once a day; the repeats this exists for happen
    within one. *)

val carried_entry_answers :
  entry_since_ts:float ->
  entry_oldest_row_ts:float option ->
  since_ts:float ->
  since:string ->
  bool
(** Whether a tally folded against [entry_since_ts], whose oldest counted row
    is [entry_oldest_row_ts], still answers for a window whose floor is now
    [since_ts] over the day range starting [since].

    A folded tally cannot drop a row — an unreadable row carries no timestamp —
    so it stays usable only while nothing it counted has fallen behind the
    floor. Exposed because the read that uses it needs a clock and this does
    not. *)

val read_window :
  ?keeper_name:string ->
  window_hours:float ->
  unit ->
  Yojson.Safe.t list
(** [read_window ?keeper_name ~window_hours ()] returns entries within the
    trailing [window_hours]. Non-positive windows return [[]]. *)

val read_window_result :
  ?keeper_name:string ->
  window_hours:float ->
  unit ->
  (Yojson.Safe.t list, index_error) result
(** Like {!read_window}, returning [Error (Index_unavailable _)] when the
    backing store is uninitialized or unreadable instead of silently
    returning [[]]. *)

val read_latest :
  ?keeper_name:string ->
  unit ->
  Yojson.Safe.t option
(** [read_latest ~keeper_name ()] is that Keeper's newest call among the
    ledger's newest 16 rows, and [None] when none of the 16 is the Keeper's.
    [read_latest ()] is the ledger's last row, and [None] when that row is not
    JSON. Rows that are not JSON count among the 16 and are passed over.

    The 16 rows are the ledger store's kept fact ({!Dated_jsonl.last_rows}):
    in the server no file is read once the store holds them, and each logged
    call moves them. A store the strict read refuses is read leniently on
    each call, which is what this function did before there was a fact. *)

val reset_for_testing : unit -> unit
(** Resets the in-memory store reference. For unit tests only. *)

val queued_count_for_testing : unit -> int
(** Number of queued asynchronous append records. For unit tests only. *)
