(** Private formation history for ordinary fact versions in a captured
    request that generated a finalized visible Keeper reply. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** The mounted Keeper route validates workspace and Keeper read authority
    before calling this handler. A tool lookup reads the named result and its
    owning assistant message. An [origin=automatic_digest] lookup reads the
    bound carrier and resolves its emitted facts together. Invalid coordinates
    answer 400, absent captures answer 404, and unreadable captures answer 503.
    Available captures report the coverage of their retained formation history. *)
