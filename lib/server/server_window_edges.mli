(** The answer over a window of time changes with nothing written: a row the
    window counted leaves it. *)

val announce_leaving :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  label:string ->
  kept_rows:Change_signal.t ->
  next_edge:(now:float -> float option) ->
  announce:(unit -> unit) ->
  unit
(** [next_edge ~now] is the earliest instant after [now] when a row leaves.
    The fiber forked on [sw] sleeps until then, calls [announce] and looks for
    the next one: one timer, whatever the number of rows.

    Announce [kept_rows] when a read kept rows: one of them can leave sooner.
    A row that left while the fiber looked is announced as well. [announce]
    neither yields nor raises. *)
