(** Authenticated operator read surface; never starts a provider or repairs storage. *)
val route : string -> Server_keeper_journal_route.t option
val permission : Masc_domain.permission
val response : Mcp_server.server_state -> Httpun.Request.t -> Server_keeper_journal_route.t -> Httpun.Status.t * Yojson.Safe.t
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t ->
  Server_keeper_journal_route.t -> unit
