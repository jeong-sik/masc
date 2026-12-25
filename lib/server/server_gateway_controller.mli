(** The lifecycle of a gateway that runs at most one fiber: which host it
    belongs to, the fiber running now, and the start, stop and hot-enable that
    replace it. ['host] is what the gateway needs to run, its switch
    included. *)

type 'host t

val create : label:string -> switch_of:('host -> Eio.Switch.t) -> 'host t
(** [label] names the connector in log lines and errors, as ["Discord"]. *)

val exclusively : _ t -> (unit -> 'a) -> 'a
(** One lifecycle transition at a time
    ({!Server_gateway_fiber.with_lifecycle_lock}). *)

val start : 'host t -> 'host -> ('host -> unit) -> unit
(** Exclusively stop the running fiber, make this the host until its switch is
    released, then launch. *)

val run : 'host t -> 'host -> (unit -> Server_gateway_fiber.body) -> unit
(** Replace the running fiber. Call it inside {!exclusively} or from the
    launch of {!start}. The thunk runs after the old one is over, and
    its result is the body of the new one. Nothing runs when the host's switch
    already failed. *)

val stop : _ t -> unit
(** Stop the running fiber and wait until it is over. *)

val is_running : _ t -> bool
val host : 'host t -> 'host option

val on_live_host :
  'host t ->
  no_host:(unit -> (unit, string) result) ->
  ('host -> (unit, string) result) ->
  (unit, string) result
(** [no_host] before {!start}, and an [Error] while the host's switch is
    shutting down. *)

val admits : _ t -> Runtime_config_projection.config_commit_order option -> bool
(** {!Server_config_commit_fence.admits} for the switch that turns the
    connector on or off. *)
