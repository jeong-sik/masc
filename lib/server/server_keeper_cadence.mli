(** A shorter time between a Keeper's own wakes, taken up by the Keepers that
    are asleep on the longer one. *)

val wake_sleepers_if_shorter :
  base_path:string -> previous_interval_s:int -> new_interval_s:int -> unit
(** Wakes the Keepers of [base_path] that sleep between their own turns when
    [new_interval_s] is shorter than [previous_interval_s], so none of them
    sleeps out the longer time. A Keeper in a turn, starting or stopped is left
    alone: it reads the new time before its next sleep. An equal or longer time
    wakes nobody. *)
