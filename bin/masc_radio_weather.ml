(* The observation page and its receipt time travel together. No listener,
   network or station state is consulted when reading a supplied page. *)
module Weather = Radio_reports.Weather
module Spoken = Radio_reports.Spoken

let words text = `String text

let edition (report : Weather.t) : Yojson.Safe.t =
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

let answer = function
  | Ok report -> `Assoc [ "ok", edition report ]
  | Error why -> `Assoc [ "refused", words why ]

let read line =
  match Addon_records.Json.of_string line with
  | Ok (`List [ `String "observe"; `Int second; `String page ]) ->
    Weather.parse page ~now:(float_of_int second)
  | Ok (`List [ `String "observe"; `Float now; `String page ]) ->
    Weather.parse page ~now
  | Ok _ | Error _ -> Error "Expected an observation, its receipt time and a UTF-8 page"

let main env =
  (* Every byte of a JSON string could be escaped as \u00HH. Also allow
     the enclosing array, receipt time and newline at the page limit. *)
  let max_size = 6 * Weather.most_kib * 1024 + 1024 in
  let input = Eio.Buf_read.of_flow ~max_size (Eio.Stdenv.stdin env) in
  let send reply =
    Eio.Flow.copy_string (Yojson.Safe.to_string (answer reply) ^ "\n") (Eio.Stdenv.stdout env) in
  let rec next () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line -> send (read line); next () in
  next ()
