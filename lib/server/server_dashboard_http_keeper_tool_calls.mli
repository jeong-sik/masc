(** Keeper tool calls for the dashboard: the per-tool statistics and one stored
    result. The calls themselves are read from GraphQL. *)

val handle_stats_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/tool-stats] with the per-tool statistics of
    the last [window_hours] (default 24, from 1 to 168) and the freshness of their
    source. A missing or invalid keeper name answers
    400. *)

val handle_result_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<keeper>/tool-result] with the status and body of
    [Server_keeper_tool_result.response]. *)
