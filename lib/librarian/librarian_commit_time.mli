(** Admission for new journal rows. The historical decoder and replay
    continue to honor the timestamps in rows already on disk. *)

val valid : float -> bool
(** Nonnegative finite Unix seconds that can be rendered in RFC 3339. *)

val check : at:float -> added:Keeper_memory_os_types.fact list -> (unit, string) result
(** Check the row timestamp and the first and last observation of each
    new fact, without imposing the current policy on retained history. *)
