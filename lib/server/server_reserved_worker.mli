(** One background drain of durable work, reserved before it is forked and
    traced from its reservation to its end. *)

type names =
  { trace : string  (** First word of the five trace lines. *)
  ; observer_failed : string
  ; retained : string
  }
(** The words of the log lines. Each line also names the [subject]. *)

val start :
  sw:Eio.Switch.t ->
  names:names ->
  subject:string ->
  base_path:string ->
  set_active:(bool -> unit) ->
  work:(unit -> 'settled) ->
  record:('settled -> unit) ->
  observer:('settled -> unit) ->
  unit
(** Marks the reservation active, forks a worker on [sw] and returns. The
    worker yields first, then runs [work], [record] and [observer] in that
    order; the reservation ends when it is over, however it ends, and also when
    the fork is refused.

    An exception of [observer] is logged and changes nothing: the work is
    already durable. An exception of [work] or [record] is logged as retained,
    for the next pulse. Cancellation is passed on. *)
