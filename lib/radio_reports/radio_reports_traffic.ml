module Digits = Radio_reports_digits
module Json = Addon_records.Json
module Laws = Radio_reports_laws
module Spoken = Radio_reports_spoken
module Table = Radio_station.Table

open Result.Syntax

type condition =
  | Smooth
  | Slow
  | Jammed

type speed = {
  tenths : int;
  condition : condition;
}

type t = {
  checked : float;
  city : speed;
  centre : speed;
}

type policy = {
  source : string;
  valid_seconds : int;
  ahead_seconds : int;
  behind_seconds : int;
  retry_seconds : int;
  demand_seconds : int;
}

let policy text =
  let* root = Otoml_strings.parse text in
  let* table = Table.table "traffic-bulletin.toml" root in
  let* () = Table.only
      [ "source"; "valid_seconds"; "ahead_seconds"; "behind_seconds"; "retry_seconds"; "demand_seconds" ] table in
  let* source = Table.required Radio_station.Text.https_address table "source" in
  (* Date comparisons add whole seconds. Requests and clip deadlines are
     also represented as integer milliseconds, even at the calendar's end. *)
  let latest = int_of_float (Float.ceil (Ptime.to_float_s Ptime.max)) in
  let seconds = max_int - latest and as_milliseconds = max_int / 1000 - latest in
  let duration ~least ~most key =
    match Option.bind (Table.find table key) Table.whole_of with
    | Some value when least <= value && value <= most -> Ok value
    | Some _ | None -> Table.error "%s.%s must be an integer from %d to %d" table.place key least most in
  let* valid_seconds = duration ~least:1 ~most:as_milliseconds "valid_seconds" in
  let* ahead_seconds = duration ~least:0 ~most:seconds "ahead_seconds" in
  let* behind_seconds = duration ~least:0 ~most:seconds "behind_seconds" in
  let* retry_seconds = duration ~least:1 ~most:seconds "retry_seconds" in
  let+ demand_seconds = duration ~least:1 ~most:as_milliseconds "demand_seconds" in
  { source; valid_seconds; ahead_seconds; behind_seconds; retry_seconds; demand_seconds }

let bulletin = match policy Radio_data.Traffic_bulletin.text with
  | Ok bulletin -> bulletin
  | Error reason -> invalid_arg ("traffic-bulletin.toml: " ^ reason)

let source = bulletin.source
let most_kib = 16
let expires report = report.checked +. Float.of_int bulletin.valid_seconds

let check_time now =
  if Float.is_finite now && now >= 0. && Option.is_some (Ptime.of_float_s now) then Ok ()
  else Error "The traffic clock is outside its calendar"

type refusal =
  | Source
  | Status
  | Content_type
  | Size
  | Encoding
  | Clock
  | Freshness
  | Observation

let reason = function
  | Source -> "traffic_source"
  | Status -> "traffic_status"
  | Content_type -> "traffic_content_type"
  | Size -> "traffic_size"
  | Encoding -> "traffic_encoding"
  | Clock -> "traffic_clock"
  | Freshness -> "traffic_freshness"
  | Observation -> "traffic_observation"

let condition_of = function
  | "1" -> Some Smooth
  | "2" -> Some Slow
  | "3" -> Some Jammed
  | _ -> None

let speed row number =
  let field name = List.assoc_opt (name ^ string_of_int number) row in
  let read = match field "val", field "trfClsCd" with
    | Some (`String shown), Some (`String code) ->
      (match Digits.tenths shown, condition_of code with
       | Some tenths, Some condition when tenths > 0 -> Some { tenths; condition }
       | (Some _ | None), (Some _ | None) -> None)
    | _ -> None in
  Option.to_result read ~none:Observation

let summary body =
  (* The JSON reader checks UTF-8. Classify rejected bytes independently
     because its diagnostic can quote fields from the response. *)
  let* answer = Json.of_string body
    |> Result.map_error (fun _ -> if String.is_valid_utf_8 body then Observation else Encoding) in
  let* () = Json.writable answer |> Result.map_error (function
    | Json.Not_utf8 -> Encoding
    | Json.Not_finite _ | Json.Repeated_key _ -> Observation) in
  match answer with
  | `Assoc fields ->
    (match List.assoc_opt "rows" fields with
     | Some (`List [ `Assoc row ]) -> Ok row
     | _ -> Error Observation)
  | _ -> Error Observation

let observe body ~date ~age ~now =
  let* () = Result.map_error (fun _ -> Clock) (check_time now) in
  let* () = if String.length body > most_kib * 1024 then Error Size else Ok () in
  let* sent = Option.to_result (Radio_reports_date.read date) ~none:Freshness in
  let* kept = Option.to_result (Digits.read ~least:1 ~most:3 age) ~none:Freshness in
  let whole round = int_of_float (round now) in
  if not (Laws.just_sent bulletin.ahead_seconds bulletin.behind_seconds sent kept (whole Float.floor) (whole Float.ceil)) then
    Error Freshness
  else
    let* row = summary body in
    let* city = speed row 1 in
    let+ centre = speed row 2 in
    { checked = now; city; centre }

let parse body ~date ~age ~now =
  Result.map_error reason (observe body ~date ~age ~now)

let said = function
  | Smooth -> "원활"
  | Slow -> "서행"
  | Jammed -> "정체"

let kilometres speed = Printf.sprintf "시속 %s 킬로미터" (Spoken.tenths speed.tenths)

let checked_time checked = Spoken.time (int_of_float (Float.floor checked))

let title report =
  let { Spoken.hour; minute } = checked_time report.checked in
  Printf.sprintf "서울 교통 · 서울시 교통정보센터 %02d:%02d 확인" hour minute

let words { checked; city; centre } =
  let time = Spoken.hour_and_minute (checked_time checked) in
  let opening = Printf.sprintf "%s에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다." time in
  let both = city.condition = centre.condition in
  let speeds =
    if both then
      Printf.sprintf "서울 전체는 %s, 도심은 %s입니다. 두 곳 모두 %s입니다." (kilometres city) (kilometres centre) (said city.condition)
    else
      Printf.sprintf "서울 전체는 %s로 %s입니다. 도심 구간은 %s로 %s입니다." (kilometres city) (said city.condition) (kilometres centre)
        (said centre.condition) in
  opening ^ " " ^ speeds
