(** The sandbox inventory of this server, and the button that measures it again.

    An observation joins the declared Keepers with the Apple container
    inventory, a TCP probe of each SSH endpoint and the last 24 hours of tool
    calls. It is made in the background, one at a time per workspace. A read
    answers from the last observation at once and starts a new one when that
    observation is older than 15 seconds. *)

val add_routes :
  sw:Eio.Switch.t -> transport_sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Give {!Graphql_sandboxes} this server's observations.
    [POST /api/v1/infra/sandboxes/probe] accepts only an explicit all-scope
    request. [POST /api/v1/infra/sandboxes/keeper-probe] observes one
    authorized Keeper and answers after publishing its separate detail.
    Register the managed worker observation and setup at [/api/v1/infra/sandboxes/workspace-pool].
    Its [/terminal] WebSocket runs on the connection's [transport_sw]. *)
