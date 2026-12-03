(** Private read of the formation history of one ordinary fact version in
    a captured request that generated a finalized visible Keeper reply. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** The mounted Keeper route validates workspace and Keeper read authority
    before calling this handler. It opens only the named tool result and the
    assistant message that owns its call. Invalid coordinates answer 400,
    an absent match answers 404, and unreadable or conflicting evidence
    answers 503. A verified match whose formation history was not retained
    answers with an explicit coverage status. *)
