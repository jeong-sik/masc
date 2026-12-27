val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** Sleeps for a second and records how much later it woke. A fiber cannot see
    its domain blocked, but its first wake after the block carries the whole
    length of it. *)
