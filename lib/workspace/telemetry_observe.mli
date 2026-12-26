(** Failure wrapper for telemetry that must never fail its caller. *)

val observe_silent :
  (unit -> unit) ->
  unit
(** [observe_silent f] runs [f ()] and absorbs any exception
    other than [Eio.Cancel.Cancelled] without emitting another log line.

    Use only for caller contracts that must remain fully non-throwing
    even when the logging/telemetry backend is the failing component. *)
