(** Admin-only private read of one Keeper's personal Memory facts.

    [GET /api/v1/keepers/:name/memory/personal] answers
    [{keeper, present: false}] when the Keeper has no Memory snapshot, and
    otherwise [{keeper, present: true, revision, facts}]. Each fact is
    [{memory_id, account, account_name, conversation, server_name,
    channel_name, claim, first_seen, last_seen, evidence_message_ids}];
    [account] is the connector account reference and [conversation] its
    destination. The names are the ones the connector has seen, or [null]. The
    operator retracts one by sending its [memory_id] to
    [POST .../memory/retractions].

    The route is mounted behind
    [Server_auth_gate_wrappers.with_keeper_subpath_auth] with
    [~scope:Server_auth_context.Private_read]. A
    read bound to another workspace answers 409, an invalid Keeper name 400
    and an unreadable snapshot 500. Every answer is [Cache-Control: no-store]
    and carries no [ETag]. *)

val route : string -> string option
(** The Keeper name when the path is this route. *)

val handle_get :
  Mcp_server.server_state -> actor:string -> Http_reqd.t -> string -> unit
