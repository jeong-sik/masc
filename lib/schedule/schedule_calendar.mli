(** A civil day and a clock reading on that day. Both Daily and Cron
    choose their first and subsequent occurrences here. *)
type date

val date : string -> date option
(** A valid Gregorian [YYYY-MM-DD]. No assumption about local midnight. *)

val max_unix_seconds : float
(** Last whole second of the four-digit RFC 3339 calendar. *)

val valid_key : string -> bool
(** Structural check for a stored key. Does not depend on the host's files. *)

val is_region : string -> bool
(** Named regions can be backed by different rules on two machines. *)

val available : string -> bool
(** Whether the server can evaluate this clock. *)

type failure =
  | Unavailable_zone of { timezone : string; reason : string }
  | No_future_occurrence

val next
  :  from_date:date option
  -> now:float
  -> timezone:string
  -> on_day:(Unix.tm -> bool)
  -> times:int list
  -> (float, failure) result
(** First instant strictly after [now], on or after the local [from_date].
    [times] are sorted seconds since local midnight. Keep the zone reader's
    failure distinct from a clock with no matching future occurrence. *)
