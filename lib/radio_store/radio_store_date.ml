type t = Ptime.date

let seconds_a_day = 86_400

let of_day number =
  let midnight = float_of_int number *. float_of_int seconds_a_day in
  Option.to_result ~none:"this instant is in no year of the calendar"
    (Option.map (fun time -> Ptime.to_date time) (Ptime.of_float_s midnight))

let at zone second = of_day (Iana_zone.local_day zone second)

let to_string (year, month, day) = Printf.sprintf "%04d-%02d-%02d" year month day
let month_to_string year month = Printf.sprintf "%04d-%02d" year month
(* Every [t] is a day of the calendar, so the default is never needed. *)
let day date = fst (Ptime.Span.to_d_ps (Ptime.to_span (Option.value (Ptime.of_date date) ~default:Ptime.epoch)))

let local zone second suffix =
  let open Result.Syntax in
  let+ date = at zone second in
  let offset = Iana_zone.offset_seconds zone second in
  let since_midnight = second + offset - (day date * seconds_a_day) in
  let hhmm seconds = Printf.sprintf "%02d:%02d" (seconds / 3600) (seconds / 60 mod 60) in
  let extra = abs offset mod 60 in
  Printf.sprintf "%sT%s%s%c%s%s" (to_string date) (hhmm since_midnight) (suffix since_midnight)
    (if offset < 0 then '-' else '+')
    (hhmm (abs offset)) (if extra = 0 then "" else Printf.sprintf ":%02d" extra)

let minute zone second = local zone second (fun _ -> "")

let second_and_micros instant =
  let second = Float.floor instant in
  let micros = Radio_store_instant.rounded ((instant -. second) *. 1_000_000.) in
  if micros = 1_000_000 then int_of_float second + 1, 0 else int_of_float second, micros

let stamp zone instant =
  match Ptime.of_float_s instant with
  | None -> Error "this instant is outside the station calendar"
  | Some _ ->
    let whole, micros = second_and_micros instant in
    let fraction = if micros = 0 then "" else Printf.sprintf ".%06d" micros in
    local zone whole (fun seconds -> Printf.sprintf ":%02d%s" (seconds mod 60) fraction)

let start_of_month (year, month, _) offset =
  let index = year * 12 + month - 1 + offset in
  let year = index / 12 and month = index mod 12 + 1 in
  if year < 1 || year > 9999 then Error "the month is outside the station calendar"
  else Ok (year, month, 1)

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
