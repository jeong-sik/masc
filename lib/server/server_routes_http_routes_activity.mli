(** Server_routes_http_routes_activity — HTTP routes for the activity
    graph dashboard surface.

    Wires operator-facing endpoints over the activity event stream. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t

val http_keeper_caller : unit -> Keeper_access.caller
(** Who asks on the current request's fiber, for a Keeper tool the route runs:
    the caller its gate admitted, and {!Keeper_access.Unresolved_turn} when
    there is none in a server with accounts. *)
