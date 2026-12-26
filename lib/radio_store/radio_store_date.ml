type t = Ptime.date

let seconds_a_day = 86_400

let at zone second =
  let midnight = Iana_zone.local_day zone second * seconds_a_day in
  Option.to_result ~none:"this instant is in no year of the calendar"
    (Option.map (fun time -> Ptime.to_date time) (Ptime.of_float_s (float_of_int midnight)))

let to_string (year, month, day) = Printf.sprintf "%04d-%02d-%02d" year month day
let month_to_string year month = Printf.sprintf "%04d-%02d" year month
(* Every [t] is a day of the calendar, so the default is never needed. *)
let day date = fst (Ptime.Span.to_d_ps (Ptime.to_span (Option.value (Ptime.of_date date) ~default:Ptime.epoch)))

let minute zone second =
  let open Result.Syntax in
  let+ date = at zone second in
  let offset = Iana_zone.offset_seconds zone second in
  let since_midnight = second + offset - (day date * seconds_a_day) in
  let hhmm seconds = Printf.sprintf "%02d:%02d" (seconds / 3600) (seconds / 60 mod 60) in
  let extra = abs offset mod 60 in
  Printf.sprintf "%sT%s%c%s%s" (to_string date) (hhmm since_midnight) (if offset < 0 then '-' else '+')
    (hhmm (abs offset)) (if extra = 0 then "" else Printf.sprintf ":%02d" extra)

let year (year, _, _) = year
let month (_, month, _) = month
let day_of_month (_, _, d) = d
let compare (a : t) (b : t) = Stdlib.compare a b

(* YYYY-MM-DD *)
let written_length = 10

let of_string text =
  let digits = String.split_on_char '-' text in
  let is_number part = part <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) part in
  let read = match List.map int_of_string_opt digits with
    | [ Some year; Some month; Some day ] when year > 0 && Option.is_some (Ptime.of_date (year, month, day)) ->
      Some (year, month, day)
    | _ -> None in
  match read with
  | Some date
    when String.length text = written_length && List.for_all is_number digits && String.equal (to_string date) text ->
    Ok date
  | Some _ | None -> Error "a date is written as 2026-12-25"
