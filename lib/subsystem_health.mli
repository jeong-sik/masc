(** Process-wide snapshot of the bootstrap fibers. A one-shot result
    describes the work of that fiber alone, including a failed recovery
    count when observed. Live Keeper supervision has its own observation. *)

module State = Subsystem_health_state

type run
val register : State.name -> run
val run :
  run ->
  enabled:(unit -> bool) ->
  (progress:(unit -> unit) -> State.outcome) ->
  unit
(** A disabled operation never starts. [progress] records a real pass.
    Both cancellation and failure publish a terminal observation and are
    raised again with the original backtrace. *)

val observations : unit -> State.observation list
val to_yojson : State.observation list -> Yojson.Safe.t
(** Retain the per-name wire shape. [alive] means entered and not exited.
    [last_progress_at] can be absent while the fiber is alive. *)
