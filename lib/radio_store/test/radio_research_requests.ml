(* Collect one song using the station's shelf and the caller's HTTP replies.
   A fresh mock clock measures service pacing independently of cache age. *)
module Cards = Radio_store.Cards
module Database = Radio_store.Database
module Desk = Radio_search.Desk
module Lookups = Radio_search.Lookups
module Mono = Eio.Time.Mono
module Notes = Radio_store.Notes
module Research = Radio_search.Research
module Services = Radio_search.Services

open Result.Syntax

let read () =
  match In_channel.input_line In_channel.stdin with
  | None -> Error "Missing research frame"
  | Some line -> Addon_records.Json.of_string line

let write json = Printf.printf "%s\n%!" (Yojson.Safe.to_string json)

type question = { now : float; language : string; song : Cards.song }

let optional parse = function
  | `Null -> Ok None
  | `String value -> Result.map Option.some (parse value)
  | _ -> Error "Expected an identifier or null"

let recording text = Option.to_result (Radio_recording.isrc_of_string text) ~none:"Invalid recording number"

let clock at =
  let* now = Radio_store.Fields.as_real "now" at in
  let+ _ = Radio_store.Instant.exact "now" now in
  now

let question = function
  | `List [ at; `String language; video; code ] ->
    let* now = clock at in
    let* language = Radio_station.Text.plain ~most:max_int language in
    let* video = optional Result.ok video in
    let* code = optional recording code in
    let+ song = Cards.song ~video ~code in
    { now; language; song }
  | _ -> Error "Expected a time, station language, video and recording number"

(* Only a simulated service failure can be retried. A broken exchange with
   the test harness must unwind the collection without asking it again. *)
exception Invalid_frame of string

let bytes hex =
  let length = String.length hex in
  if length mod 2 <> 0 || not (String.for_all Char.Ascii.is_hex_digit hex) then
    raise (Invalid_frame "A reply body needs pairs of hexadecimal digits");
  let digit index = Char.Ascii.hex_digit_to_int hex.[index] in
  String.init (length / 2) (fun index ->
    Char.chr ((digit (2 * index) lsl 4) lor digit (2 * index + 1)))

let send mono start (request : Services.request) =
  (match request.form, request.headers with
   | None, [] -> ()
   | Some _, _ | None, _ :: _ -> raise (Invalid_frame "Expected a public GET without credentials"));
  let elapsed = Mtime.Span.to_float_ns (Mtime.span start (Mono.now mono)) /. 1e9 in
  write (`Assoc [ "get", `String request.url; "at", `Float elapsed ]);
  match read () with
  | Ok `Null -> Error "No service response"
  | Ok (`List [ `Int status; `String hex ]) -> Ok { Services.status; body = bytes hex }
  | Ok _ -> raise (Invalid_frame "Expected a status and hexadecimal body or null")
  | Error reason -> raise (Invalid_frame reason)

let collect shelf { now; language; song } =
  Eio_mock.Backend.run_full (fun env ->
    let mono = env#mono_clock in
    let send = send mono (Mono.now mono) in
    let fetch_picture ~most:_ url =
      Result.map_error (fun _ -> Research.No_reply) (send (Services.get url [])) in
    let reader = Research.create shelf ~mono ~language:(fun () -> language) ~send ~fetch_picture in
    try Research.collect reader shelf ~now song
    with Invalid_frame reason -> Lookups.Malformed reason)

let with_notes ~directory run =
  let+ shelf = Notes.open_ ~directory in
  Fun.protect ~finally:(fun () -> Notes.close shelf) (fun () -> run shelf)

let result outcome =
  let field = match outcome with
    | Lookups.Valid_until at -> "valid_until", `Float at
    | Lookups.Unanswered reason -> "unanswered", `String reason
    | Lookups.Malformed reason -> "malformed", `String reason in
  `Assoc [ field ]

let run ~directory =
  let outcome = match Result.bind (read ()) question with
    | Error reason -> Lookups.Malformed reason
    | Ok request ->
      match with_notes ~directory (fun shelf -> collect shelf request) with
      | Error reason -> Lookups.Unanswered reason
      | Ok outcome -> outcome in
  write (result outcome)

(* Keep the same pending searches for every question on a connection.
   There is no service transport or background collector in desk mode. *)
let desk ~state ~directory ~lines =
  let* db = Database.archive ~state in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
    with_notes ~directory (fun shelf ->
      let queue = Lookups.create shelf in
      let timed = function
        | `List [ at; request ] ->
          let+ now = clock at in
          Desk.answer db queue ~now (Yojson.Safe.to_string request)
        | _ -> Error "Expected a time and a song question" in
      write Desk.protocol;
      lines (fun line ->
        match Result.bind (Addon_records.Json.of_string line) timed with
        | Ok reply -> reply
        | Error reason -> `Assoc [ "refused", `String reason ])))
