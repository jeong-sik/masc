val route : string -> string option
val read_route : string -> string option
val handle_get : Mcp_server.server_state -> keeper:string ->
  Httpun.Request.t -> Http_reqd.t -> unit
val handle_post : Mcp_server.server_state -> caller:Keeper_access.caller -> keeper:string ->
  Httpun.Request.t -> Http_reqd.t -> string -> unit
