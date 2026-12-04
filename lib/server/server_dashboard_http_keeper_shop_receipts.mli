(** Historical receipts for the Keeper named in the private shop-receipts route. *)
val route : string -> string option
val handle_get : Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
