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

val schedule : t -> Signal_pulse_laws.schedule
(** Each field's numbers, ascending and never empty. A day field that is [*]
    or [*/1] is every day. *)

(** A minute that the wall clock shows. *)
module Local_time : sig
  type t

  val at : float -> t
  (** The minute of that Unix time, in the time zone of this computer. *)

  val make : minute:int -> Unix.tm -> t
  (** [minute] counts the minutes since 1970: two minutes that a clock shows
      alike, as when it goes back an hour, are not the same one. *)

  val minute : t -> int
end

val matches : t -> Local_time.t -> bool
(** {!Signal_pulse_laws.matches}. With both day fields restricted either one is
    enough, as POSIX cron reads them. *)
