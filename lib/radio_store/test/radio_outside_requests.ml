(* The part of radio-store-driver that addons/tests/test_radio_outside_in_ocaml.py
   asks. A server of the test stands in for everybody else. *)

module Bulletin = Radio_outside.Bulletin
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
let local ~here url =
  match Radio_station.Text.after "https:/" url with
  | None -> Error "not an address of the web"
  | Some there -> Ok (here ^ there)

let instead ~here ~patience (send : Web.send) ~seconds ~most (request : Radio_search.Services.request) =
  let* url = local ~here request.url in
  send ~seconds:(seconds *. patience) ~most { request with url }

let header = function name, `String value -> Ok (name, value) | _ -> Error "not a header"

let answer send = function
  | `List [ `String "weather"; `Float now ] ->
    Bulletin.fetch Weather send ~now:(fun () -> now) |> Result.map_error Bulletin.reason
  | `List [ `String "traffic"; `Float now ] ->
    Bulletin.fetch Traffic send ~now:(fun () -> now) |> Result.map_error Bulletin.reason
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

let cover env send ~here ~directory ~now video =
  let module Research = Radio_search.Research in
  let* song = Radio_store.Cards.song ~video:(Some video) ~code:None in
  let fetch_picture ~most url =
    let* url = Result.map_error (fun _ -> Research.No_reply) (local ~here url) in
    Web.picture (Eio.Stdenv.clock env) ~most url in
  let+ outcome = Radio_research_requests.with_notes ~directory (fun shelf ->
    let reader = Research.create shelf ~mono:(Eio.Stdenv.mono_clock env) ~language:(fun () -> "en")
        ~send:(Web.metadata send) ~fetch_picture in
    Research.collect reader shelf ~now song) in
  Radio_research_requests.result outcome

let step env = function
  | `List [ `String here; `Float patience; question ] ->
    let send = instead ~here ~patience (Web.send (Eio.Stdenv.clock env)) in
    let result = match question with
      | `List [ `String "cover"; `String directory; `Float now; `String video ] ->
        cover env send ~here ~directory ~now video
      | `List [ `String "metadata"; `String url ] ->
        let+ response = Web.metadata send (Radio_search.Services.get url []) in
        `List [ `Int response.status; `Int (String.length response.body) ]
      | _ -> answer send question in
    Ok (reply result)
  | _ -> Error "not a step"

(* Simulate the resolver, which may finish after the HTTP timeout even
   if its caller has requested cancellation. The mock switch is allowed
   to unwind only after recording when the edition actually returned. *)
let edition steps =
  let module Fetch = Radio_newsroom.Fetch in
  let read = function
    | `List [ `String id; `Float delay; `String body ] ->
      let+ (feed : Feeds.t) = Reports.feed_named id in
      feed, (feed.address, (delay, body))
    | _ -> Error "Invalid feed observation" in
  let+ entries = Masc_result_list.map read steps in
  Eio_mock.Backend.run_full (fun env ->
    Eio.Switch.run (fun sw ->
      let mono = env#mono_clock and clock = env#clock in
      let start = Eio.Time.now clock in
      let feeds, answers = List.split entries in
      let send ~seconds:_ ~most:_ (request : Radio_search.Services.request) =
        let delay, body = List.assoc request.url answers in
        Eio.Cancel.protect (fun () -> Eio.Time.Mono.sleep mono delay);
        Ok { Web.status = 200; headers = []; body } in
      let expired, responses = match Fetch.collect ~sw ~mono ~fetch:(Pages.articles send) feeds with
        | Complete rows -> false, rows
        | Deadline rows -> true, rows in
      let result (id, entries) =
        let body = match entries with
          | Ok articles -> `List (List.map Reports.article articles)
          | Error _ -> `Null in
        `List [words id; body] in
      `List [ `Bool expired; `Float (Eio.Time.now clock -. start); `List (List.map result responses) ]))

let article delay =
  Eio_mock.Backend.run_full (fun env ->
    Eio.Switch.run (fun sw ->
      let mono = env#mono_clock and clock = env#clock in
      let start = Eio.Time.now clock in
      let read () =
        Eio.Cancel.protect (fun () -> Eio.Time.Mono.sleep mono delay);
        Ok (words "confirmed") in
      let answer = match Radio_newsroom.Fetch.article ~sw ~mono read with
        | Some (Ok value) -> value
        | Some (Error why) -> words why
        | None -> `Null in
      Ok (`List [ `Float (Eio.Time.now clock -. start); answer ])))

let act db = function
  | `List [ `String "article deadline"; `Float delay ] -> article delay
  | `List [ `String "news deadline"; `List steps ] -> edition steps
  | `List [ `String "ask others"; `List steps ] ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          Result.map (fun said -> `List said) (Masc_result_list.map (step env) steps))))
  | `List [ `String "run"; `String program; `List arguments; `Float seconds ] ->
    let* arguments = Masc_result_list.map (function `String text -> Ok text | _ -> Error "not a text") arguments in
    Result.map words (Eio_main.run (fun env -> Radio_outside.Program.run env program arguments ~seconds))
  | request -> Radio_ask_requests.act db request
