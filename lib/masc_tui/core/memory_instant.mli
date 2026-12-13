(** Memory views use positive Unix seconds, with zero denoting an
    unreported time. Preserve the stored number even when absent here. *)

val utc_seconds : float -> float option
(** Absolute UTC is meaningful at the epoch and for old observations,
    unlike an optional age. Truncate fractional seconds toward zero. *)

val known : float -> bool
val observed : float -> float option
val local_date : tz_offset_sec:int -> float -> bool
val latest : float -> float -> float
val age : now_unix:float -> float -> string
