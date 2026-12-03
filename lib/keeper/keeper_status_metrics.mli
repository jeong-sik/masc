type metrics_summary

type tool_audit_snapshot = {
  latest_tool_names : string list;
  latest_tool_call_count : int option;
  latest_action_source : string option;
  tool_audit_source : string option;
  tool_audit_at : string option;
}

val empty_metrics_summary : metrics_summary
val age_seconds_opt : now_ts:float -> float -> float option
(** Convert a persisted timestamp to an age while preserving the [0.0]
    sentinel as [None]. A missing event must not render as "just now". *)
val metrics_summary_to_json : metrics_summary -> Yojson.Safe.t
(** Render the window counters as JSON: [sample_points], [turn_points],
    [heartbeat_points], [proactive_points], [window_interactions] and the two
    intervention ratios. Counts only, so a Keeper that has never run and a
    Keeper whose rows failed to decode are told apart by [sample_points]. *)

val summarize_metrics_lines : string list -> metrics_summary
(** Fold metrics-ledger lines into the window counters.

    A Turn row counts when it carries [ts_unix], a non-empty [trace_id] and a
    [channel] the observation vocabulary knows; a Heartbeat row counts when it
    carries [ts_unix] and the literal channel ["heartbeat"]. Every row the
    producer writes today satisfies one of those shapes. Rows failing to parse
    as JSON are reported through the persistence read-drop surface; rows of an
    unknown record kind are skipped without counting. *)
(** What a published tool audit says about its own read. An audit that was
    read and holds no tool call is [Tool_audit_read]; [Tool_audit_unreadable]
    says nothing about what the Keeper called. *)
type tool_audit_read_state =
  | Tool_audit_read
  | Tool_audit_unreadable

val tool_audit_read_field : string
(** The JSON field that carries {!tool_audit_read_state_to_wire}. *)

val tool_audit_read_error_field : string
(** The JSON field that carries the diagnostic of an unreadable audit. *)

val tool_audit_read_state_to_wire : tool_audit_read_state -> string
(** ["read"] or ["unreadable"]. *)

val empty_tool_audit_snapshot : tool_audit_snapshot
val latest_tool_audit_snapshot_from_files :
  Workspace.config ->
  keeper_name:string ->
  (tool_audit_snapshot option, Dated_jsonl.read_error) result
(** The newest recorded turn's tool audit. [Ok None] means the metrics store
    holds no turn row; [Error] means the store could not be read, which says
    nothing about whether a turn was recorded.

    The value is a fact of the Keeper's metrics store
    ({!Dated_jsonl.newest_selected}). A process that holds the workspace's
    writer lease and has said so ([Server_startup_takeover.keep_store_facts])
    keeps it in memory and reads no file for it; any other process reads the
    files each time. Code that removes the store's files without going through
    [Dated_jsonl] tells it with {!Dated_jsonl.directories_removed}, as the
    Keeper's purge does. *)

val recent_metrics_row_count : int
(** How many of a Keeper's newest metrics rows the Keeper list's recent tools
    and the metrics chart look at. *)

type newest_metrics_observation

val newest_metrics_observation :
  Workspace.config
  -> keeper_name:string
  -> (newest_metrics_observation, Dated_jsonl.read_error) result
(** A strict read of the metrics window. A kept observation is shared until
    the store advances or forgets its window. A caller can continue reading
    its earlier observation. *)

val lines_of_observation : newest_metrics_observation -> string list
val collect_recent_tool_names : ?limit:int -> string list -> string list

val recent_tool_names : newest_metrics_observation -> string list
(** The newest distinct tool names of this window. A read that reports a bad
    row is performed again when asked so its diagnostic stays visible. *)

val newest_metrics_lines_result :
  Workspace.config -> keeper_name:string -> (string list, Dated_jsonl.read_error) result
(** The text of the Keeper's newest {!recent_metrics_row_count} metrics rows,
    oldest first, as [Dated_jsonl.read_recent_lines_result] reads them: a row
    that is not JSON keeps its place. Decode a row with
    {!Dated_jsonl.parse_line}.

    A fact of the Keeper's metrics store ({!Dated_jsonl.last_lines_with_view}), kept and
    forgotten as {!latest_tool_audit_snapshot_from_files} is. *)

val recent_activity_row_count : int
(** How many of a Keeper's newest metrics rows the recent activity of a
    Keeper row shows. *)

val recent_activity_lines :
  Workspace.config
  -> keeper_name:string
  -> newest_lines:(string list, Dated_jsonl.read_error) result
  -> string list
(** The text of the Keeper's newest {!recent_activity_row_count} metrics
    rows, oldest first: the end of [newest_lines], which is what
    {!newest_metrics_lines_result} answered for the Keeper.

    The recent activity shows the rows it can. When the strict read refused
    the store ([newest_lines] is an [Error]), those rows are read with
    [Dated_jsonl.read_recent_lines], which passes over a directory entry that
    is not the store's and answers no row for a directory it cannot list. It
    asks for {!recent_activity_row_count} rows and opens day files from the
    newest back until it has them.

    @raise Sys_error when one of those day files cannot be opened or read.
    @raise End_of_file when one of them is cut short while it is read. *)

val recent_activity_rows :
  Workspace.config
  -> keeper_name:string
  -> newest_metrics:(newest_metrics_observation, Dated_jsonl.read_error) result
  -> (Yojson.Safe.t list, string) result
(** The newest activity rows in display order. The roster and tool audit
    share one {!newest_metrics_observation}. Successful rows can be reused
    until the GC collects them. A strict read failure uses the lenient
    five-row read of {!recent_activity_lines}. Malformed lines warn on every
    visit. *)
