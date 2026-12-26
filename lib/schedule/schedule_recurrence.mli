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

val check_stored_recurrence : recurrence -> (recurrence, recurrence_error) result
(** Check the ledger format even if the server no longer has a region's
    TZif file. A missing region must not make other rows unreadable. *)

type start_date

val start_date : string -> start_date option
(** Read a Gregorian [YYYY-MM-DD] local date. *)

val first_due_after : ?from_date:start_date -> now:float -> recurrence -> float option
(** First calendar occurrence strictly after [now] on or after the optional
    local day. [None] for [One_shot], [Interval], an unavailable zone, or
    a rule with no future occurrence. *)
