(** Server_dashboard_http_agent_api — Agent API HTTP handlers.

    Registers GET handlers for the agent observability surface,
    extracted from [server_routes_http_routes_dashboard.ml]:

    - [GET /api/v1/agent-activity] — per-agent tool call stats from telemetry
    - [GET /api/v1/tool-metrics] — aggregate tool metrics
    - [GET /api/v1/tool-metrics/series] — hourly or daily totals of tool calls

    Internal request/response helpers are intentionally hidden — only
    the route registration entry point is exposed. *)

(** Read an absent value as [default], otherwise require a finite positive
    decimal number. *)
val positive_float_param
  :  name:string
  -> default:float
  -> string option
  -> (float, string) Result.t

val positive_int_param
  :  name:string
  -> default:int
  -> string option
  -> (int, string) Result.t
(** Read an absent value as [default], otherwise require positive decimal
    digits. *)

val signed_int_param
  :  name:string
  -> default:int
  -> string option
  -> (int, string) Result.t
(** Read an absent value as [default], otherwise require decimal digits with
    an optional leading [-]. *)

val tool_series_max_tool_name_bytes : int
(** The longest [tool] filter of [GET /api/v1/tool-metrics/series]. *)

val tool_name_param : string option -> (string option, string) Result.t
(** Read an absent [tool] filter as no filter, otherwise require 1 to
    {!tool_series_max_tool_name_bytes} bytes with no leading or trailing
    whitespace. A supplied filter is never silently dropped. *)

val series_tool_filter : string option -> (string option, string) Result.t
(** {!tool_name_param}, then the internal name of the tool. The store keys its
    rows by internal name, so [Execute] reads as [tool_execute]. An internal or
    unknown name is unchanged. *)

type tool_series_request = {
  since_hours : float;
  width : Tool_metrics_series.width;
  utc_offset_min : int;
  tool_name : string option;
}

val tool_series_request : Httpun.Request.t -> (tool_series_request, string) result

type tool_series_snapshot = { json : Yojson.Safe.t; next_change_at : float }

val tool_series_snapshot :
  config:Masc.Workspace.config ->
  request:tool_series_request ->
  clock:(unit -> float) ->
  (tool_series_snapshot, string) result
(** The REST response and mounted stream share this observation. The pool
    worker reads the clock once for the window, response and next deadline. *)

val tool_series_view :
  config:Masc.Workspace.config ->
  since_hours:float ->
  width:Tool_metrics_series.width ->
  ?utc_offset_min:int ->
  ?tool_name:string ->
  unit ->
  (Tool_metrics_series.t, string) result
(** [Query.toolSeries] uses the same window, filter and SQLite observation
    as {!tool_series_snapshot}. Only the JSON transports encode the answer. *)

val agent_activity_http_json :
  config:Masc.Workspace.config -> hours:float -> Yojson.Safe.t
(** Per-agent tool-call rollup for [GET /api/v1/agent-activity], cached per
    [(base_path, hours)] and computed off the HTTP domain. Exposed so the cache
    policy can be exercised without an HTTP round trip. *)

val add_agent_api_routes :
  Http_server_eio.Router.t -> Http_server_eio.Router.t
