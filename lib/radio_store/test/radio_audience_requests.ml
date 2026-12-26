(* The part of radio-store-driver that addons/tests/test_radio_{audience,listener_hours}_in_ocaml.py
   asks. *)

module Audience = Radio_store.Audience
module Config = Radio_station.Config
module Hours = Radio_store.Listener_hours
module Json = Addon_records.Json

open Result.Syntax

let texts = Masc_result_list.map (function `String text -> Ok text | _ -> Error "not a text")

let limits : Yojson.Safe.t -> (Config.listener_limits option, string) result = function
  | `Null -> Ok None
  | `List [ `Int period; `Int tabs ] -> Ok (Some { period; tabs })
  | _ -> Error "neither null nor a period and a number of receivers"

let hour (hour : Audience.hour) =
  `List
    [ `Int hour.start; `Int hour.samples; `Int hour.low; `Int hour.high; `Int hour.total;
      `Float (Audience.average hour) ]

let hours of_one = `List (List.map hour of_one)

(* The production caller owns the envelope. These fixtures measure the full
   Python MCP frame, including the second, escaped copy and the final LF. *)
let encode value =
  match Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false value with
  | Ok text -> text
  | Error why -> failwith (Json.describe why)

let fits bytes wrap page =
  let content = match wrap with
    | None -> page
    | Some fields -> `Assoc (("result", page) :: fields) in
  let message = `Assoc [ "type", `String "text"; "text", `String (encode content) ] in
  let result = `Assoc [ "structuredContent", content; "isError", `Bool false; "content", `List [ message ] ] in
  let frame = `Assoc [ "jsonrpc", `String "2.0"; "id", `Int 1; "result", result ] in
  String.length (encode frame) + 1 <= bytes

let room = function
  | `Null -> Ok (fun _ -> true)
  | `List [ `Int bytes; `Null ] -> Ok (fits bytes None)
  | `List [ `Int bytes; `Assoc fields ] -> Ok (fits bytes (Some fields))
  | _ -> Error "no frame measurement"

let reply db audience path asked now budget =
  let* station = Config.load path in
  let* fits = room budget in
  let answer = Result.bind (Hours.request asked) (Hours.answer db station audience ~now ~fits) in
  match answer with
  | Ok page -> Ok (audience, page)
  | Error (Hours.Refused { code; _ }) -> Ok (audience, `Assoc [ "code", `String code ])
  | Error (Hours.Failed why) -> Error why

let step db audience = function
  | `List [ `String "listener hours"; `String path; asked; `Float now; budget ] ->
    reply db audience path asked now budget
  | `List [ `String "report"; body; `List enabled; `Int period; `Int tabs; `Float now ] ->
    let* enabled = texts enabled in
    let channel name = if List.mem name enabled then Ok name else Error ("no such channel: " ^ name) in
    let* report = Audience.read_report ~channel body in
    let* counted = Audience.report db ~limits:{ period; tabs } ~now audience report in
    Ok (match counted with
      | Audience.Counted audience -> audience, `Bool true
      | Audience.Full -> audience, `Bool false)
  | `List [ `String "counts"; `Int period; `Int tabs; `Float now ] ->
    let { Audience.listening; hidden; apple; station_recording } =
      Audience.counts ~limits:{ period; tabs } ~now audience in
    Ok (audience, `List [ `Int listening; `Int hidden; `Int apple; `Int station_recording ])
  | `List [ `String "sample"; counting; `List channels; `Float now ] ->
    let* limits = limits counting in
    let* channels = texts channels in
    let* audience = Audience.sample db ~limits ~channels ~now audience in
    Ok (audience, `Null)
  | `List [ `String "hours"; `Int first; `Int last ] ->
    let* station = Audience.station_hours db ~first ~last in
    let* channels = Audience.channel_hours db ~first ~last in
    Ok (audience, `List [ hours station; `Assoc (List.map (fun (channel, of_one) -> channel, hours of_one) channels) ])
  | `List [ `String "hour start"; `Float at ] -> Ok (audience, `Int (Audience.hour_start at))
  | _ -> Error "not a step"

(* A step that is refused leaves the audience as it was. *)
let rec steps db audience = function
  | [] -> []
  | next :: rest ->
    (match step db audience next with
     | Ok (audience, said) -> `List [ `String "ok"; said ] :: steps db audience rest
     | Error _ -> `List [ `String "refused" ] :: steps db audience rest)

let act db = function
  | `List [ `String "audience"; `List there ] -> Ok (`List (steps db Audience.nobody there))
  | request -> Radio_report_requests.act db request
