(** The selected Keeper's chapel or eclipse, painted from its current ordinary
    memories by its authorized image runtime. Only the current edition is served. *)
type target
val route : string -> target option
val keeper : target -> string
val handle_get : reauthorize:Server_keeper_memory_illustration.reauthorize ->
  Mcp_server.server_state -> Http_reqd.t -> target -> unit
val handle_post : ?render:Server_keeper_memory_illustration.renderer ->
  reauthorize:Server_keeper_memory_illustration.reauthorize ->
  Mcp_server.server_state -> Http_reqd.t -> target -> string -> unit
