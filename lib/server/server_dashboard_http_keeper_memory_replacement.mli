(** Private, read-only corroboration of an ordinary Keeper write. The
    enclosing Keeper route authorizes each request, including continuations.
    No tool execution, model call, artifact or raw message body is read. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
