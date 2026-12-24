(** Keeper trace reads for the dashboard: the raw trace files of a keeper's
    turns, and the trajectory of its tool calls. *)

val handle_raw_traces_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/raw-traces] with one summary per turn
    file ([limit] defaults to 25, from 1 to 200). A read error answers 400. *)

val handle_raw_trace_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/raw-trace?file=...] with the records of
    the one turn file the listing named ([offset] defaults to 0, [limit] to
    200, from 1 to 2000). A missing [file] answers 400, a turn that does not
    exist 404, and any other read error 400. *)
