(* Each field is a set of small numbers held as bits: bit n set when n is in
   it. The largest, minutes, needs 60 bits. *)
type t = {
  expression : string;
  minutes : int;
  hours : int;
  days_of_month : int;
  months : int;
  days_of_week : int;
  day_of_month_wildcard : bool;
  day_of_week_wildcard : bool;
}

type error =
  | Field_count of string
  | Empty_element of string
  | Bad_step of string
  | Bad_range of string
  | Out_of_bounds of string
  | Bad_token of string
  | Range_out_of_bounds of string
  | Too_many_digits of string

let ( let* ) = Result.bind
let sunday_alias = 7

type bounds = { low : int; high : int; seven_is_sunday : bool }

let minute_bounds = { low = 0; high = 59; seven_is_sunday = false }
let hour_bounds = { low = 0; high = 23; seven_is_sunday = false }
let day_bounds = { low = 1; high = 31; seven_is_sunday = false }
let month_bounds = { low = 1; high = 12; seven_is_sunday = false }
let weekday_bounds = { low = 0; high = 6; seven_is_sunday = true }

let rec add_range set ~start ~stop ~step ~map =
  if start > stop then set else add_range (set lor (1 lsl map start)) ~start:(start + step) ~stop ~step ~map

let number part text ~not_digits =
  match Signal_text.ascii_number text with
  | `Number value -> Ok value
  | `Not_digits -> Error (not_digits part)
  | `Too_long -> Error (Too_many_digits part)

let cut separator text =
  match String.index_opt text separator with
  | Some at -> Some (String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1))
  | None -> None

(* One item of a field, added to [set]: _parse_cron_field's loop body. *)
let item bounds ~spec set part =
  if String.length part = 0 then Error (Empty_element spec)
  else begin
    let* base, step =
      match cut '/' part with
      | None -> Ok (part, None)
      | Some (base, step) ->
        let* step = number part step ~not_digits:(fun part -> Bad_step part) in
        if step <= 0 then Error (Bad_step part) else Ok (base, Some step) in
    let* range =
      if String.equal base "*" then Ok (`Range (bounds.low, bounds.high))
      else
        match cut '-' base with
        | Some (first, last) -> (
          let first = Signal_text.ascii_number first and last = Signal_text.ascii_number last in
          match (first, last) with
          | `Number first, `Number last -> Ok (`Range (first, last))
          | (`Not_digits, (`Not_digits | `Number _ | `Too_long)) | ((`Number _ | `Too_long), `Not_digits) ->
            Error (Bad_range part)
          | (`Too_long, (`Number _ | `Too_long)) | (`Number _, `Too_long) -> Error (Too_many_digits part))
        | None ->
          let* value = number part base ~not_digits:(fun part -> Bad_token part) in
          let value = if bounds.seven_is_sunday && value = sunday_alias then 0 else value in
          if value < bounds.low || value > bounds.high then Error (Out_of_bounds part)
          else Ok (match step with Some _ -> `Range (value, bounds.high) | None -> `Single value) in
    match range with
    | `Single value -> Ok (set lor (1 lsl value))
    | `Range (start, stop) ->
      let step = Option.value step ~default:1 in
      if bounds.seven_is_sunday && stop = sunday_alias then
        if start < bounds.low || start > sunday_alias || start > stop then Error (Range_out_of_bounds part)
        else Ok (add_range set ~start ~stop ~step ~map:(fun day -> if day = sunday_alias then 0 else day))
      else if start < bounds.low || stop > bounds.high || start > stop then Error (Range_out_of_bounds part)
      else Ok (add_range set ~start ~stop ~step ~map:Fun.id)
  end

let field bounds spec =
  List.fold_left (fun set part -> Result.bind set (fun set -> item bounds ~spec set part)) (Ok 0) (String.split_on_char ',' spec)

let wildcard spec = String.equal spec "*" || String.equal spec "*/1"

let parse text =
  let expression = Signal_text.strip text in
  match Signal_text.split expression with
  | [ minute; hour; day; month; weekday ] ->
    let* minutes = field minute_bounds minute in
    let* hours = field hour_bounds hour in
    let* days_of_month = field day_bounds day in
    let* months = field month_bounds month in
    let* days_of_week = field weekday_bounds weekday in
    Ok
      { expression;
        minutes;
        hours;
        days_of_month;
        months;
        days_of_week;
        day_of_month_wildcard = wildcard day;
        day_of_week_wildcard = wildcard weekday }
  | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | [ _; _; _; _ ] | _ :: _ :: _ :: _ :: _ :: _ :: _ -> Error (Field_count text)

let members set bounds = List.filter (fun value -> set land (1 lsl value) <> 0) (List.init (bounds.high + 1) Fun.id)
let expression schedule = schedule.expression
let minutes schedule = members schedule.minutes minute_bounds
let hours schedule = members schedule.hours hour_bounds
let days_of_month schedule = members schedule.days_of_month day_bounds
let months schedule = members schedule.months month_bounds
let days_of_week schedule = members schedule.days_of_week weekday_bounds
let day_of_month_wildcard schedule = schedule.day_of_month_wildcard
let day_of_week_wildcard schedule = schedule.day_of_week_wildcard

module Local_time = struct
  type t = { year : int; month : int; day : int; hour : int; minute : int; utc_offset : int; weekday : int }

  let max_year = 9999
  let seconds_per_day = 86_400
  let leap year = (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0

  let days_in_month year month =
    match month with
    | 2 -> if leap year then 29 else 28
    | 4 | 6 | 9 | 11 -> 30
    | _ -> 31

  (* Days since 1970-01-01 of a proleptic Gregorian date (H. Hinnant's
     days_from_civil). *)
  let days_from_civil year month day =
    let year = if month <= 2 then year - 1 else year in
    let era = (if year >= 0 then year else year - 399) / 400 in
    let year_of_era = year - (era * 400) in
    let day_of_year = ((153 * ((month + 9) mod 12)) + 2) / 5 + day - 1 in
    let day_of_era = (year_of_era * 365) + (year_of_era / 4) - (year_of_era / 100) + day_of_year in
    (era * 146_097) + day_of_era - 719_468

  (* Sunday 0; 1970-01-01 was a Thursday. *)
  let thursday = 4

  let make ~year ~month ~day ~hour ~minute ~utc_offset =
    if
      year < 1 || year > max_year || month < 1 || month > 12 || day < 1
      || day > days_in_month year month
      || hour < 0 || hour > 23 || minute < 0 || minute > 59
      || utc_offset <= -seconds_per_day
      || utc_offset >= seconds_per_day
    then None
    else
      let weekday = (((days_from_civil year month day + thursday) mod 7) + 7) mod 7 in
      Some { year; month; day; hour; minute; utc_offset; weekday }

  let equal a b =
    a.year = b.year && a.month = b.month && a.day = b.day && a.hour = b.hour && a.minute = b.minute
    && a.utc_offset = b.utc_offset
end

let mem set value = set land (1 lsl value) <> 0

let matches schedule (time : Local_time.t) =
  if not (mem schedule.minutes time.minute && mem schedule.hours time.hour && mem schedule.months time.month) then false
  else begin
    let day_ok = mem schedule.days_of_month time.day and weekday_ok = mem schedule.days_of_week time.weekday in
    if (not schedule.day_of_month_wildcard) && not schedule.day_of_week_wildcard then day_ok || weekday_ok
    else day_ok && weekday_ok
  end
