(* See the interface. *)

module Http = Http_server_eio

type t = Http.Router.t

(* A router is one shared table that a registration changes in place, and
   the registration function can keep the router it was given. The table is a
   copy made after the routes are registered: nothing outside this module
   holds it, so no route is added to it and none of its routes is replaced. *)
let make register = Http.Router.copy (register (Http.Router.create ()))

let route_count = Http.Router.route_count
let stays_with_connection table request =
  match Http.Router.resolve table request with
  | `Matched { Http.Router.handler = Http.Router.Ws _ | Http.Router.Serving _; _ } -> true
  | `Matched { Http.Router.handler = Http.Router.Owner _; _ }
  | `Method_not_allowed
  | `Not_found -> false
;;

let dispatch = Http.Router.dispatch
