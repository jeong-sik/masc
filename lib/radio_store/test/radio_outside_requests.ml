(* The part of radio-store-driver that addons/tests/test_radio_outside_in_ocaml.py
   asks. A server of the test stands in for everybody else. *)

module Feeds = Radio_reports.Feeds
module Pages = Radio_outside.Pages
module Reports = Radio_report_requests
module Web = Radio_outside.Web

open Result.Syntax
let words = Reports.words

(* Each byte as the letter with its number, because not every answer is UTF-8. *)
let bytes body =
  let letters = Buffer.create (2 * String.length body) in
  String.iter (fun byte -> Buffer.add_utf_8_uchar letters (Uchar.of_char byte)) body;
  words (Buffer.contents letters)

(* [here] takes the place of "https:/" in an address. To find out what happens when
   nobody answers, the test waits less long than the station. *)
let instead ~here ~patience (send : Web.send) ~seconds ~most (request : Radio_search.Services.request) =
  match Radio_station.Text.after "https:/" request.url with
  | None -> Error "not an address of the web"
  | Some there -> send ~seconds:(seconds *. patience) ~most { request with url = here ^ there }

let header = function name, `String value -> Ok (name, value) | _ -> Error "not a header"

let answer send = function
  | `List [ `String "weather"; `Float now ] ->
    Pages.weather send ~now:(fun () -> now)
    |> Result.map_error Radio_reports.Weather.reason
    |> Result.map (fun report -> Reports.weather report [])
  | `List [ `String "traffic"; `Float now ] ->
    Pages.traffic send ~now:(fun () -> now)
    |> Result.map_error Radio_reports.Traffic.reason
    |> Result.map Reports.traffic
  | `List [ `String "articles"; `String id ] ->
    let* feed = Reports.feed_named id in
    Result.map (fun articles -> `List (List.map Reports.article articles)) (Pages.articles send feed)
  | `List [ `String "summary"; `String id; `String address; `String headline ] ->
    let* feed = Reports.feed_named id in
    Result.map words (Pages.summary send feed.publisher ~address ~headline)
  | `List [ `String "search"; `String url; `Assoc headers; form ] ->
    let* headers = Masc_result_list.map header headers in
    let form = match form with `String form -> Some form | _ -> None in
    let* reply = Web.search send { url; headers; form } in
    Ok (`List [ `Int reply.status; bytes reply.body ])
  | _ -> Error "not a question"

let reply = function
  | Ok value -> `Assoc [ "ok", value ]
  | Error reason -> `Assoc [ "refused", words reason ]

let step clock = function
  | `List [ `String here; `Float patience; question ] ->
    Ok (reply (answer (instead ~here ~patience (Web.send clock)) question))
  | _ -> Error "not a step"

let act db = function
  | `List [ `String "ask others"; `List steps ] ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          Result.map (fun said -> `List said) (Masc_result_list.map (step (Eio.Stdenv.clock env)) steps))))
  | `List [ `String "run"; `String program; `List arguments; `Float seconds ] ->
    let* arguments = Masc_result_list.map (function `String text -> Ok text | _ -> Error "not a text") arguments in
    Result.map words (Eio_main.run (fun env -> Radio_outside.Program.run env program arguments ~seconds))
  | request -> Radio_ask_requests.act db request
