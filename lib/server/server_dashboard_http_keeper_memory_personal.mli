(** Admin-only private read of one Keeper's personal Memory facts.

    [GET /api/v1/keepers/:name/memory/personal] answers
    [{keeper, present: false}] when the Keeper has no Memory snapshot, and
    otherwise [{keeper, present: true, revision, facts}]. Each fact is
    [{memory_id, account, conversation, claim, first_seen, last_seen,
    evidence_message_ids}]; [account] is the connector account reference and
    [conversation] its destination. The operator retracts one by sending its
    [memory_id] to [POST .../memory/retractions].

    The route is mounted behind
    [Server_auth.with_private_token_permission_auth] with {!permission}. An
    invalid Keeper name answers 400 and an unreadable snapshot 500. Every
    answer is [Cache-Control: no-store]. *)

val permission : Masc_domain.permission

val route : string -> string option
(** The Keeper name when the path is this route. *)

val handle_get :
  Mcp_server.server_state ->
  actor:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit
