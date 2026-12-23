(** Authenticated operator reads of received Child snapshots. Never starts a
    provider, creates a missing journal, or interprets Root settlement as Child
    completeness. Workspace authority is captured from the authenticated server. *)
val route : string -> Server_keeper_journal_route.t option
val permission : Masc_domain.permission
val response : Mcp_server.server_state -> Httpun.Request.t -> Server_keeper_journal_route.t ->
  Httpun.Status.t * Yojson.Safe.t
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t ->
  Server_keeper_journal_route.t -> unit
