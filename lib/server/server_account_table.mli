(* What the account server of a multi-account
   installation serves. Every route of the table can be called by anyone who
   reaches the listener. *)

(** The route table of the account server ({!Server_accounts}).

    Access follows the route registration. Public handlers dispatch directly,
    protected routes use [Server_auth_gate_wrappers], and self-authenticated
    handlers own their credential checks.

    The type is abstract and {!make} is its only maker. The ingress of the
    table ({!Server_http_ingress.serve_table}) takes this type, so it cannot
    be handed a bare router.

    A router is one shared table that a registration changes in place
    ({!Http_server_eio.Router.routes}), and the registration function can
    keep the router it was given. {!make} keeps a copy of the router
    ({!Http_server_eio.Router.copy}). Nothing outside this module holds the
    copy, so a route that is registered later is not in the table, and it
    replaces no route of the table. *)

type t

(** The table that [register] fills. [register] gets a new router and
    returns it with its routes, and the table is a copy of the router it
    returns. [seen] is told each request that {!dispatch} answers, before the
    request is answered: every HTTP request of the account server passes there,
    so what has to know of all of them is told once and not in each route. It
    runs on the fiber of the request and must not wait. *)
val make
  :  seen:(Httpun.Request.t -> unit)
  -> (Http_server_eio.Router.t -> Http_server_eio.Router.t)
  -> t

val route_count : t -> int

val stays_with_connection : t -> Httpun.Request.t -> bool
(** Whether the request is handled on the domain of its connection: its
    route is a WebSocket route, whose upgrade hands the socket to the
    handler, or a [Serving] route, whose registration says its handler may
    run beside the owner's. This read lets the ingress keep such a request
    on its connection domain without exposing the table's router. *)

(** Tells [seen] of the request, then answers it from the table: the handler
    of its route, or the 404 or the 405 of the router. *)
val dispatch : t -> Httpun.Request.t -> Http_reqd.t -> unit
