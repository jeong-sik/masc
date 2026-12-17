(** Tools actually offered by one request and the deferred tools its live
    discovery loader can obtain. This is not a projection from runtime metadata. *)
type t

type route = Direct | Discoverable | Unavailable

val create :
  offered:Agent_core.Tool.t list -> deferred_names:string list ->
  loader_alive:bool -> t

val offered : t -> Agent_core.Tool.t list
val route : t -> name:string -> route

val with_request_only_context : bool -> t -> t
val supports_request_only_context : t -> bool
(** True when the actual selected runtime keeps the context request-local. *)

type fork_history
val fork_history : unit -> fork_history
val begin_request : fork_history -> unit
val with_fork_history : fork_history -> t -> t
val attach_previous : t -> bool
(** Called only by the actual projection of an optional previous proposal. *)
val omit_previous : fork_history -> bool
(** After the driver authorizes capacity recovery, report one reduction
    only if that request included a removable predecessor. All further
    projections in the same turn use a reference. *)
