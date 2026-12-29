(** Telemetry_eio — event tracking + analytics over a date-split
    JSONL store.

    Public surface covers: typed events ({!event} / {!event_record})
    with their auto-derived JSON / show converters, the [track_*]
    convenience emitters, the read-side aggregations
    ([read_all_events], [summarize_tool_usage]), the pure metric calculators, plus the
    [rotate] maintenance entry point.

    Internal helpers ([empty_tool_usage_stats], [update_tool_usage],
    [get_telemetry_store], [telemetry_eio_surface] /
    [observe_telemetry_drop] / [report_telemetry_drop],
    [event_to_json], [track], and the [nonempty_opt] string utility) are hidden
    — callers consume the
    typed event ADT and the convenience emitters / readers only.

    The date-split telemetry store is size-capped:
    TOML [metrics.telemetry_max_bytes] defaults to 52428800. A positive value
    overrides; a non-positive value disables the cap. The cap prunes oldest
    completed day-files while preserving the current day-file. The server's
    prune pass removes day files by age ({!Dated_jsonl.prune_listed_stores_bound}). *)

type config = Workspace_utils.config

(** {1 Events} *)

(** Typed wrapper for tool-call error classification labels. JSONL rows
    continue to encode [error_kind] as the stable string label. *)
type error_kind = private Error_kind of string

val error_kind_of_string : string -> error_kind option
(** [None] for a blank label; the trimmed label otherwise. *)

val error_kind_to_string : error_kind -> string

type event =
  | Agent_session_bound of { agent_id : string; capabilities : string list }
  | Task_started of { task_id : string; agent_id : string }
  | Task_completed of {
      task_id : string;
      duration_ms : int option [@default None];
      (** Observed milliseconds. A recorded zero is an observation, and an
          unavailable duration leaves the terminal outcome intact. *)
      success : bool;
      (** Task lifecycle approval or cancellation. External acceptance and
          Goal confirmation have separate authorities. *)
    }
  | Error_occurred of {
      code : string;
      message : string;
      context : string;
    }
  | Tool_called of {
      tool_name : string;
      disposition : Tool_measurement.disposition;
      duration_ms : int;
      agent_id : string option; [@default None]
      source : string option; [@default None]
      session_id : string option; [@default None]
      operation_id : string option; [@default None]
      worker_run_id : string option; [@default None]
      execution_id : string option; [@default None]
      error_kind : error_kind option; [@default None]
      error_message : string option; [@default None]
      exit_code : int option; [@default None]
      stderr_excerpt : string option; [@default None]
      failure_class : Tool_result.tool_failure_class option; [@default None]
    }
[@@deriving yojson, show]

type event_record = {
  timestamp : float;
  event : event;
} [@@deriving yojson, show]

type tool_usage_stats = {
  count : int;
  success_count : int;
  failure_count : int;
  deferred_count : int;
  unknown_count : int;
  last_used_at : float option;
}

type usage_coverage =
  | Store_missing
  | Store_unreadable
  | Scanned of {
      skipped_rows : int;
      truncated : bool;
      conflicting_executions : int;
      unattributed_calls : int;
    }

type tool_usage_summary = {
  telemetry_path : string;
  coverage : usage_coverage;
  total_calls : int;
  stats_by_tool : (string, tool_usage_stats) Hashtbl.t;
}

(** {1 Read side} *)

val read_all_events : config -> event_record list

val event_to_json : event -> Yojson.Safe.t
(** Project [event] to its JSONL row shape (with the current
    timestamp stamped in, then [event_record_to_yojson] applied).
    Exposed for the telemetry coverage test that asserts JSON
    payload shape directly. *)

val summarize_tool_usage : config -> tool_usage_summary
(** Count an execution once per agent and nonempty execution ID. Calls
    without an ID stand alone. Different terminal outcomes for one call
    contribute one unknown, conflicting names have no per-tool attribution.
    Reuses a summary only while the observed store is unchanged. *)

val usage_summary_fields : tool_usage_summary -> (string * Yojson.Safe.t) list
(** Report unreadable rows, truncation, conflicting execution IDs and
    calls with no unique tool name. Counts cover the readable rows only. *)

val tool_usage_fields :
  tool_usage_summary -> string -> (string * Yojson.Safe.t) list

(** {1 Convenience emitters} *)

val track_agent_session_bound :
  config ->
  agent_id:string ->
  ?capabilities:string list ->
  unit ->
  unit

val track_task_started :
  config -> task_id:string -> agent_id:string -> unit

val track_task_completed :
  ?duration_ms:int ->
  config ->
  task_id:string ->
  terminal:Task_outcome_measurement.terminal ->
  unit

val track_tool_called :
  config ->
  tool_name:string ->
  disposition:Tool_measurement.disposition ->
  duration_ms:int ->
  ?agent_id:string ->
  ?source:string ->
  ?session_id:string ->
  ?operation_id:string ->
  ?worker_run_id:string ->
  ?execution_id:string ->
  ?failure_class:Tool_result.tool_failure_class ->
  ?error_kind:error_kind ->
  ?error_message:string ->
  ?exit_code:int ->
  ?stderr_excerpt:string ->
  unit ->
  unit
(** When [disposition = Failed] and [error_kind] is provided, additionally
    emits a paired [Error_occurred] row with a context envelope built
    from the non-empty optional fields (#10358). *)
