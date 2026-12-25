(* The part of radio-store-driver that addons/tests/test_radio_reports_in_ocaml.py
   asks. It has nothing to do with the records. *)

module Settings = Radio_reports.Settings
module Traffic = Radio_reports.Traffic
module Weather = Radio_reports.Weather

let ( let* ) = Result.bind
let words text = `String text

let weather (report : Weather.t) instants =
  let local (reading : Weather.reading) = `List [ `Int reading.point.number; words (Weather.local reading) ] in
  `Assoc
    [ "observed", `Int report.observed;
      "expires", `Int (Weather.expires report);
      "holds", `List (List.map (fun at -> `Bool (Weather.holds report ~at)) instants);
      "readings", `List (List.map Weather.to_json report.readings);
      "national", words (Weather.national report);
      "closing", words (Weather.closing report);
      "local", `List (List.map local (Weather.local_order report)) ]

let traffic (report : Traffic.t) =
  let speed (speed : Traffic.speed) = `Int speed.tenths in
  `Assoc
    [ "checked", `Float report.checked; "city", speed report.city; "centre", speed report.centre;
      "words", words (Traffic.words report) ]

let act db = function
  | `List [ `String "weather"; `String page; `Float now; `List instants ] ->
    let* report = Weather.parse page ~now in
    let* instants = Masc_result_list.map (function `Int at -> Ok at | _ -> Error "not a whole second") instants in
    Ok (weather report instants)
  | `List [ `String "traffic"; `String body; `String date; `String age; `Float now ] ->
    Result.map traffic (Traffic.parse body ~date ~age ~now)
  | `List [ `String "weather channels"; `String path ] ->
    Result.map (fun names -> `List (List.map words names)) (Settings.weather_channels path)
  | `List [ `String "traffic plan"; `String path ] ->
    let* plan = Settings.traffic path in
    Ok (match plan with
        | None -> `Null
        | Some { channels; interval } -> `List [ `List (List.map words channels); `Int interval ])
  | request -> Radio_script_requests.act db request
