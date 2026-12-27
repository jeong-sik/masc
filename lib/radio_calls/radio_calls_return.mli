(** Wake the outbox once for each authenticated controller. *)

type t
val create : unit -> t
val notify : t -> int -> bool

val reconsider :
  t -> Radio_store.Database.t -> generation:(unit -> int) -> connected:(unit -> bool) ->
  now:(unit -> float) -> (bool, string) result
(** Called by the single sender before selecting due calls. *)

val may_send :
  t -> Radio_store.Database.t -> generation:(unit -> int) -> connected:(unit -> bool) ->
  (bool, string) result
(** Recheck inside the reservation. *)
