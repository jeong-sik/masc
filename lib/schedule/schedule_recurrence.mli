(** Recurrence contract.

    [Daily] and [Cron] keep the local clock in a named IANA region, UTC,
    KST or an explicit fixed offset such as [+09:00] or [UTC+09:00].
    A missing time has no occurrence. A repeated time runs only on the
    first occurrence. Neither depends on the host's local time zone.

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
val recurrence_to_yojson : recurrence -> Yojson.Safe.t

type recurrence_error =
  | Nonpositive_interval
  | Hour_out_of_range
  | Minute_out_of_range
  | Second_out_of_range
  | Unsupported_timezone
  | Invalid_cron of string
  | Impossible_date

val check_recurrence : recurrence -> (recurrence, recurrence_error) result
(** Check the values and the availability of their time zone on the server. *)

val check_recurrence_shape : recurrence -> (recurrence, recurrence_error) result
(** Check a recurrence without consulting local zone files. The TUI may run
    on another host. A missing file must also leave the ledger readable. *)

type start_date

val start_date : string -> start_date option
(** Read a Gregorian [YYYY-MM-DD] local date. *)

val calendar_occurrence :
  ?from_date:start_date -> now:float -> recurrence -> (float, Schedule_calendar.failure) result
(** For a stored calendar rule, preserve the cause if repetition must stop. *)

val first_due_after : ?from_date:start_date -> now:float -> recurrence -> float option
(** First calendar occurrence strictly after [now] on or after the optional
    local day. [None] for [One_shot], [Interval], an unavailable zone, or
    a rule with no future occurrence. *)
