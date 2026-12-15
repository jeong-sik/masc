(** Temporary priority for one displaced question. No RPC or model
    worker is ever cancelled by the scheduling clock. *)

type t
type check
type duration
type allowance

val create : unit -> t
val preferred : t -> string option
val extend : allowance option -> duration -> allowance

val begin_check :
  t -> sw:Eio.Switch.t -> sleep:(float -> unit) -> monotonic_ns:(unit -> int64) ->
  signal:(unit -> unit) -> id:string -> allowance option -> check
(** Measure from before the timer is armed, including initial scheduling
    delay. Only one ticket at a time may reserve the last opportunity. *)

val elapsed : check -> duration
(** Freeze before retaining a preflight. Time waiting for a future scan
    must never be counted towards the next read. *)

val release : check -> unit
(** Release this ticket's preference if still owned. Retire the timer
    even when a read fails, is invalidated or is cancelled. *)
