module Digits = Radio_reports_digits
module Text = Radio_station.Text

open Option.Syntax
let months = [ "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" ]
let two = Digits.read ~least:2 ~most:2

(* Seconds east of UTC. *)
let offset ~unknown zone =
  let seconds sign digits =
    let* number = Digits.read ~least:4 ~most:4 digits in
    let hours = number / 100 and minutes = number mod 100 in
    if minutes >= 60 || hours >= 24 then None
    else Some (sign * 60 * ((60 * hours) + minutes)) in
  match zone with
  | "GMT" -> Some 0
  | "-0000" -> unknown
  | _ ->
    (match Text.after "+" zone, Text.after "-" zone with
     | Some digits, _ -> seconds 1 digits
     | None, Some digits -> seconds (-1) digits
     | None, None -> None)

let weekday = function
  | `Sun -> "Sun,"
  | `Mon -> "Mon,"
  | `Tue -> "Tue,"
  | `Wed -> "Wed,"
  | `Thu -> "Thu,"
  | `Fri -> "Fri,"
  | `Sat -> "Sat,"

let clock text =
  let* hh, mm, ss = match String.split_on_char ':' text with
    | [ hour; minute; second ] -> Some (hour, minute, second)
    | [ hour; minute ] -> Some (hour, minute, "00")
    | [] | _ :: _ -> None in
  let* hour = two hh in
  let* minute = two mm in
  let* second = two ss in
  Some (hour, minute, second)

let parsed ~unknown text =
  let parts = String.split_on_char ' ' text |> List.filter (fun s -> s <> "") in
  let* stated, day, month, year, time, zone = match parts with
    | [ stated; day; month; year; time; zone ] -> Some (Some stated, day, month, year, time, zone)
    | [ day; month; year; time; zone ] -> Some (None, day, month, year, time, zone)
    | [] | _ :: _ -> None in
  let* day = Digits.read ~least:1 ~most:2 day in
  let* month = List.find_index (String.equal month) months in
  let* year = Digits.read ~least:4 ~most:4 year in
  let* time = clock time in
  let* offset = offset ~unknown zone in
  let date = year, month + 1, day in
  (* The day belongs to the printed date, even when UTC is a day away. *)
  let* local = Ptime.of_date date in
  let correct = Option.fold ~none:true ~some:(String.equal (weekday (Ptime.weekday local))) stated in
  if year < 1900 || not correct then None
  else
    let* instant = Ptime.of_date_time (date, (time, offset)) in
    Some (instant, offset)

let instant ~unknown text =
  let* time, _ = parsed ~unknown text in
  Some (int_of_float (Ptime.to_float_s time))

let timestamp text =
  let* time, offset = parsed ~unknown:None text in
  let label = Ptime.to_rfc3339 ~frac_s:0 ~tz_offset_s:offset time in
  if String.ends_with ~suffix:"Z" label then Some (String.sub label 0 (String.length label - 1) ^ "+00:00")
  else Some label

let read = instant ~unknown:None
let read_universal = instant ~unknown:(Some 0)
