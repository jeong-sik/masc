module Pages = Radio_outside_pages
module Traffic = Radio_reports.Traffic
module Weather = Radio_reports.Weather
module Spoken = Radio_reports.Spoken

type source = Weather | Traffic

let words text = `String text

let weather (report : Weather.t) : Yojson.Safe.t =
  let local (reading : Weather.reading) =
    `List [ `Int reading.point.number; words (Weather.local reading) ] in
  `Assoc [
    "source", words Weather.source;
    "observed", `Int report.observed;
    "expires", `Int (Weather.expires report);
    "hour", words (Spoken.hour (Spoken.time report.observed));
    "readings", `List (List.map Weather.to_json report.readings);
    "national", words (Weather.national report);
    "closing", words (Weather.closing report);
    "local", `List (List.map local (Weather.local_order report));
    "batch_size", `Int (List.length Weather.areas);
  ]

let traffic (report : Traffic.t) : Yojson.Safe.t =
  `Assoc [
    "source", words Traffic.source;
    "checked", `Float report.checked;
    "expires", `Float (Traffic.expires report);
    "title", words (Traffic.title report);
    "city", `Int report.city.tenths;
    "centre", `Int report.centre.tenths;
    "words", words (Traffic.words report);
  ]

type refusal = Invalid_frame | No_traffic of Traffic.refusal | No_weather of Weather.refusal

let reason = function
  | Invalid_frame -> "invalid_frame"
  | No_traffic problem -> Traffic.reason problem
  | No_weather problem -> Weather.reason problem

let from_weather result =
  Result.map_error (fun error -> No_weather error) (Result.map weather result)

let from_traffic result =
  Result.map_error (fun error -> No_traffic error) (Result.map traffic result)

let receipt : Yojson.Safe.t -> (float, refusal) result = function
  | `Int second -> Ok (float_of_int second)
  | `Float now -> Ok now
  | _ -> Error Invalid_frame

let read source line =
  let open Result.Syntax in
  let* request = Result.map_error (fun _ -> Invalid_frame) (Addon_records.Json.of_string line) in
  match source, request with
  | Weather, `List [ `String "observe"; time; `String page ] ->
    let* now = receipt time in
    from_weather (Weather.observe page ~now)
  | Traffic, `List [ `String "observe"; time; `String body; `String date; `String age ] ->
    let* now = receipt time in
    from_traffic (Traffic.observe body ~date ~age ~now)
  | (Weather | Traffic), _ -> Error Invalid_frame

let fetch source ask ~now =
  match source with
  | Weather -> from_weather (Pages.weather ask ~now)
  | Traffic -> from_traffic (Pages.traffic ask ~now)
