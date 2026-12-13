(** Memory views use positive Unix seconds, with zero denoting an
    unreported time. Preserve the stored number even when absent here. *)

val known : float -> bool
val observed : float -> float option
val local_date : tz_offset_sec:int -> float -> bool
val latest : float -> float -> float
val age : now_unix:float -> float -> string
