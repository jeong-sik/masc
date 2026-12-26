(** Recurrence contract.

    [Daily.timezone] is a fixed-offset selector, not full civil-timezone
    support. It accepts UTC aliases, Asia/Seoul/KST as +09:00 aliases, and
    explicit fixed offsets such as [+09:00] or [UTC+09:00]. It never consults
    host local time or DST rules.

    [Cron.expression] is a standard 5-field expression
    [minute hour day-of-month month day-of-week]. It supports wildcards,
    comma lists, numeric ranges, and step syntax such as [*/15] and [1-5/2].
    Single-value steps such as [5/10] are rejected; spell out the range.
    Day-of-week accepts [0] or [7] for Sunday. Following Vixie cron semantics,
    if either day field starts with a wildcard (including [*/s] or a leading
    wildcard in a list), both fields must match their selected values.
    Otherwise either day-of-month or day-of-week may match. *)
type recurrence =
  | One_shot
  | Interval of { interval_sec : int }
  | Daily of
      { hour : int
      ; minute : int
      ; second : int
      ; timezone : string
      }
  | Cron of
      { expression : string
      ; timezone : string
      }

val recurrence_kind : recurrence -> Schedule_contract_values.recurrence_kind
val recurrence_kind_to_string : recurrence -> string

type recurrence_error =
  | Nonpositive_interval
  | Hour_out_of_range
  | Minute_out_of_range
  | Second_out_of_range
  | Unsupported_timezone
  | Invalid_cron of string
  | Impossible_date

val check_recurrence : recurrence -> (recurrence, recurrence_error) result
(** Check the given values. The server supplies the text it will store, and
    the TUI supplies the text it is about to send. *)

val timezone_offset_seconds : string -> int option
(** The fixed offset east of UTC a daily recurrence's timezone names, or
    [None] for a name this domain does not accept. Daily recurrences use
    fixed offsets only. *)

val first_due_after : now:float -> recurrence -> float option
(** Compute the first due time for calendar recurrences that do not need an
    explicit [due_at] anchor. Returns [None] for [One_shot] and [Interval]. *)
