module Digits = Radio_reports_digits
module Text = Radio_station.Text

open Option.Syntax
let months = [ "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" ]
let two = Digits.read ~least:2 ~most:2

(* Seconds east of UTC. *)
let offset ~unknown zone =
  let seconds sign digits =
    let* number = Digits.read ~least:4 ~most:4 digits in
    Some (sign * 60 * ((60 * (number / 100)) + (number mod 100))) in
  match zone with
  | "GMT" -> Some 0
  | "-0000" -> unknown
  | _ ->
    (match Text.after "+" zone, Text.after "-" zone with
     | Some digits, _ -> seconds 1 digits
     | None, Some digits -> seconds (-1) digits
     | None, None -> None)

let clock text = match String.split_on_char ':' text with
  | [ hour; minute; second ] ->
    let* hour = two hour in
    let* minute = two minute in
    let* second = two second in
    Some (hour, minute, second)
  | [] | _ :: _ -> None

let parsed ~unknown text = match String.split_on_char ' ' text with
  | [ _; day; month; year; time; zone ] ->
    let* day = Digits.read ~least:1 ~most:2 day in
    let* month = List.find_index (String.equal month) months in
    let* year = Digits.read ~least:4 ~most:4 year in
    let* time = clock time in
    let* offset = offset ~unknown zone in
    let* instant = Ptime.of_date_time ((year, month + 1, day), (time, offset)) in
    Some (instant, offset)
  | [] | _ :: _ -> None

let instant ~unknown text =
  let* time, _ = parsed ~unknown text in
  Some (int_of_float (Ptime.to_float_s time))

let timestamp text =
  let* time, offset = parsed ~unknown:None text in
  if abs offset >= 86_400 then None
  else
    let label = Ptime.to_rfc3339 ~frac_s:0 ~tz_offset_s:offset time in
    if String.ends_with ~suffix:"Z" label then Some (String.sub label 0 (String.length label - 1) ^ "+00:00")
    else Some label

let read = instant ~unknown:None
let read_universal = instant ~unknown:(Some 0)
