(* Only an explicit fetch may use the network. It takes the time after
   receiving the complete response and cannot follow a supplied address. *)
module Pages = Radio_outside.Pages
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

let send env result =
  (* Network or JSON errors may quote input. Only fixed diagnostics leave
     the companion, including when someone replays a saved response. *)
  let answer = match result with
    | Ok edition -> `Assoc [ "ok", edition ]
    | Error _ -> `Assoc [ "refused", words "No valid current bulletin" ] in
  Eio.Flow.copy_string (Yojson.Safe.to_string answer ^ "\n") (Eio.Stdenv.stdout env)

let receipt : Yojson.Safe.t -> (float, string) result = function
  | `Int second -> Ok (float_of_int second)
  | `Float now -> Ok now
  | _ -> Error "Expected receipt time"

let read source line =
  let open Result.Syntax in
  let* request = Addon_records.Json.of_string line in
  match source, request with
  | Weather, `List [ `String "observe"; time; `String page ] ->
    let* now = receipt time in
    Result.map weather (Weather.parse page ~now)
  | Traffic, `List [ `String "observe"; time; `String body; `String date; `String age ] ->
    let* now = receipt time in
    Result.map traffic (Traffic.parse body ~date ~age ~now)
  | (Weather | Traffic), _ -> Error "Expected an observation"

let supplied source env =
  (* Every byte of a JSON string could be escaped as \u00HH. Also allow
     the array, receipt time, Date and Age headers and newline. *)
  let kib = match source with Weather -> Weather.most_kib | Traffic -> Traffic.most_kib in
  let max_size = 6 * kib * 1024 + 1024 in
  let input = Eio.Buf_read.of_flow ~max_size (Eio.Stdenv.stdin env) in
  let rec next () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line -> send env (read source line); next () in
  next ()

let fetch source env =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let ask = Radio_outside.Web.send clock in
  let answer = Eio.Switch.run (fun sw ->
    Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
      match source with
      | Weather -> Result.map weather (Pages.weather ask ~now)
      | Traffic -> Result.map traffic (Pages.traffic ask ~now))) in
  send env answer;
  0
