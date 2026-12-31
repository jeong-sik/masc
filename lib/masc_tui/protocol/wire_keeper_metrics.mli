(** A Keeper's metrics and sandbox log wire codecs. *)

val keeper_metrics_path : keeper:string -> string
(** GET of GraphQL [Query.keeperMetrics]: the Keeper's name travels as the
    [keeper] variable. *)

val keeper_sandbox_logs_path : keeper:string -> ?tail:int -> unit -> string
(** GET of GraphQL [Query.keeperSandboxLogs]: the Keeper's name and tail line
    count travel as the [keeper] and [tail] variables. *)

type keeper_metrics_point = {
  ts_unix : float;
  trace_id : string;
  channel : string;
  latency_ms : int;
  cost_usd : float option;
  work_kind : string;
  tool_call_count : int;
  tools_used : string list;
  message_count : int option;
}

type keeper_metrics_snapshot = {
  keeper : string;
  sample_points : int;
  turn_points : int;
  heartbeat_points : int;
  proactive_points : int;
  tool_call_count : int;
  scanned_rows : int;
  skipped_rows : int;
  top_tools : (string * int) list;
  series : keeper_metrics_point list;
}

type sandbox_log_instance = {
  instance_id : string;
  instance_name : string;
  running : bool option;
  stdout : string;
  stderr : string;
  error : string option;
}

type keeper_sandbox_logs = {
  keeper : string;
  backend : string option;
  state : string;
  reason : string option;
  tail : int;
  instances : sandbox_log_instance list;
}

val decode_keeper_metrics :
  Yojson.Safe.t -> (keeper_metrics_snapshot, string) result
(** The answer of {!keeper_metrics_path}. A point's channel reads as the
    string the metrics screen shows: [turn] or [scheduled_autonomous]. *)

type sandbox_logs_read =
  | Sandbox_logs_ready of keeper_sandbox_logs
  | Sandbox_logs_not_found of string
  | Sandbox_logs_meta_read_failed of string
  | Sandbox_logs_backend_failed of string

val decode_keeper_sandbox_logs_read :
  keeper:string ->
  ?tail:int ->
  Yojson.Safe.t ->
  (sandbox_logs_read, string) result
(** The answer of {!keeper_sandbox_logs_path}. Union errors keep their typed
    distinction so the executor maps NotFound to 404, MetaReadFailed to 503,
    and BackendFailed to 502. *)
