(** [GET /api/v1/keepers/<name>/activity-summary?from=<unix>&until=<unix>]:
    one Keeper's tool calls in [[from, until)], counted
    (RFC a-window-summary-starts-from-counted-facts §3.3).

    The route sits under the Keeper routes, so it is read with the permission
    of a Keeper's private records. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer {!Keeper_activity_summary_json.to_json}. A missing or invalid keeper
    name, or a window that is missing, not finite, negative or reversed,
    answers 400. A ledger index or turn log that cannot be read answers 503;
    a row or line that does not decode answers 500. None of them is answered
    as an empty summary. *)
