(** Server_routes_http_routes_activity — HTTP routes for the activity
    graph dashboard surface.

    Wires operator-facing endpoints over the activity event stream. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
