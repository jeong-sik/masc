(** Five-field cron expressions ([minute hour day-of-month month
    day-of-week]), as [parse_cron_expression] and [CronSchedule.matches]
    of [detectors.py] read and matched them. *)

type t

(** Why an expression is refused, one constructor per [ValueError] of
    [detectors.py]. Each carries the text it names. *)
type error =
  | Field_count of string  (** Not five fields once split at whitespace. *)
  | Empty_element of string  (** A field with an empty item, as [1,,2]; carries the whole field. *)
  | Bad_step of string  (** The text after [/] is not a positive number. *)
  | Bad_range of string  (** A side of [-] is not a number. *)
  | Out_of_bounds of string  (** A single number outside the field's bounds. *)
  | Bad_token of string  (** Not [*], a range or a number. *)
  | Range_out_of_bounds of string  (** A range that leaves the bounds or runs backwards. *)
  | Too_many_digits of string
      (** A number longer than {!Signal_json.max_integer_digits}, where
          Python's [int()] raised. *)

val parse : string -> (t, error) result
(** Whitespace is stripped from both ends and splits the fields
    ({!Signal_text.split}). Each field is items split at [,]: [*], a
    number, or a range [a-b], each optionally followed by [/step]. A
    number with a step runs from it to the field's top. The bounds are
    minutes 0 to 59, hours 0 to 23, days of the month 1 to 31, months 1
    to 12, days of the week 0 to 6 with Sunday 0. In the day of the week
    7 is Sunday too, alone and at the end of a range ([5-7] is Friday,
    Saturday, Sunday). Names such as [MON] or [JAN] are refused.

    Differs from Python on purpose: numbers are ASCII digits only. Python
    also took the other digits [int()] reads, such as Arabic-Indic. *)

val expression : t -> string
(** The expression without the whitespace around it. *)

val minutes : t -> int list
val hours : t -> int list
val days_of_month : t -> int list
val months : t -> int list

val days_of_week : t -> int list
(** Each list ascending, never empty. *)

val day_of_month_wildcard : t -> bool
val day_of_week_wildcard : t -> bool
(** The field is [*] or [*/1]. *)

(** A local wall-clock minute, as [datetime.now().astimezone()] gave it. *)
module Local_time : sig
  type t

  val make : year:int -> month:int -> day:int -> hour:int -> minute:int -> utc_offset:int -> t option
  (** [None] unless a [datetime] could hold it: year 1 to 9999, a real
      day of that month, hour 0 to 23, minute 0 to 59, and an offset from
      UTC in seconds strictly between -86400 and 86400. *)

  val equal : t -> t -> bool
  (** Same fields and same offset: the minute the clock shows twice when
      it goes back an hour is two minutes. *)
end

val matches : t -> Local_time.t -> bool
(** The minute, hour and month are in their fields, and the day of the
    month or the day of the week is in its field. When both day fields
    are restricted either one is enough, as POSIX cron does; when one is
    a wildcard ({!day_of_month_wildcard}, {!day_of_week_wildcard}) both
    must be. *)
