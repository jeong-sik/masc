(* See the interface. *)

module Http = Http_server_eio

type t =
  { router : Http.Router.t
  ; seen : Httpun.Request.t -> unit
  }

(* A router is one shared table that a registration changes in place, and
   the registration function can keep the router it was given. The table is a
   copy made after the routes are registered: nothing outside this module
   holds it, so no route is added to it and none of its routes is replaced. *)
let make ~seen register =
  { router = Http.Router.copy (register (Http.Router.create ())); seen }
;;

let route_count table = Http.Router.route_count table.router

let stays_with_connection table request =
  match Http.Router.resolve table.router request with
  | `Matched { Http.Router.handler = Http.Router.Ws _ | Http.Router.Serving _; _ } -> true
  | `Matched { Http.Router.handler = Http.Router.Owner _; _ }
  | `Method_not_allowed
  | `Not_found -> false
;;

let dispatch table request reqd =
  table.seen request;
  Http.Router.dispatch table.router request reqd
;;
