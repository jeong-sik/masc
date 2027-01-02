(* This private connection belongs to one station. Only [body] comes from
   the browser. The host supplies the clock and the authenticated identity. *)
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Hours = Radio_store.Listener_hours
module Submissions = Radio_web_submissions
module Tally = Radio_store.Tally
open Result.Syntax

let protocol = `Assoc [ "radio_audience", `Int 2 ]

type question =
  | Report of Yojson.Safe.t
  | Submit of Radio_store.Fields.fields * string list * string option
  | React of Radio_store.Fields.fields * string option
  | Sample
  | Observe
  | Hours of string option * Yojson.Safe.t * int

let question = function
  | `List [ `String "submit"; `Assoc fields; ports; ((`String _ | `Null) as document) ] ->
    let+ outputs = Radio_store.Fields.station_outputs ports in
    Submit (fields, outputs, Yojson.Safe.Util.to_string_option document)
  | `List [ `String "react"; `Assoc fields; ((`String _ | `Null) as document) ] ->
    Ok (React (fields, Yojson.Safe.Util.to_string_option document))
  | `List [ `String "report"; body ] -> Ok (Report body)
  | `List [ `String "sample" ] -> Ok Sample
  | `List [ `String "observe" ] -> Ok Observe
  | `List [ `String "hours"; who; args; `Int limit ] when limit > 0 ->
    let+ by = match who with
      | `Null -> Ok None
      | `String name -> Result.map Option.some (Radio_station.Text.handle name)
      | _ -> Error "Missing host identity" in
    Hours (by, args, limit)
  | _ -> Error "Unknown audience question"

let read_clock = function
  | `Null -> Ok Unix.gettimeofday
  | value ->
    let* now = Radio_store.Fields.as_real "time" value in
    let+ _ = Radio_store.Instant.exact "time" now in
    Fun.const now

let parse line =
  let* value = Addon_records.Json.of_string line in
  match value with
  | `List [ time; request ] ->
    let* now = read_clock time in
    let+ request = question request in
    now, request
  | _ -> Error "Invalid station message"

let success body = `Assoc [ "ok", body ]
let encode value = Yojson.Safe.to_string value ^ "\n"

let receipt field (answer : _ Submissions.answer) =
  `Assoc [ "status", `Int answer.status; "body", answer.body; field, `Bool (Option.is_some answer.notify) ]

(* The station sends the last file it accepted over this private pipe.
   Never infer that file from a visitor's last request. An invalid edit
   can precede even the first request or a restart of this child. *)
let listener path document db =
  let active () =
    match document with
    | None -> Error "No accepted station settings"
    | Some encoded ->
      let* text = Result.map_error (fun _ -> "Invalid active station document") (Base64.decode encoded) in
      Config.of_toml text in
  Radio_store.Channels.for_listener db ~current:(Config.load path) ~active

(* Only reports and samples start the tally. Its live settings, disabled
   periods and failed sampling windows are independent of listener writes. *)
let connection db path =
  let meter = ref None and clock = ref (lazy (Unix.gettimeofday ())) in
  let now () = Lazy.force !clock in
  let current () = match !meter with
    | None -> Radio_store.Audience.nobody
    | Some (_, tally) -> Tally.current tally in
  let load () =
    let+ station = Config.load path in
    if Option.is_none station.listener_counts then
      Option.iter (fun (_, tally) -> Tally.discard tally) !meter;
    station in
  let effective db =
    let* base = load () in
    Radio_store.Channels.on_air db base in
  let prepare () =
    match Database.snapshot db effective with
    | Ok station ->
      (match !meter with
       | Some (settings, tally) -> settings := station; Ok tally
       | None ->
         let settings = ref station in
         let tally = Tally.create db ~config:(fun () -> !settings) ~now in
         meter := Some (settings, tally);
         Ok tally)
    | Error why ->
      (* A failed observation alone is not a reporting gap. *)
      Option.iter (fun (_, tally) -> Tally.interrupt_sampling tally) !meter;
      Error (Command.Failed why) in
  let warn action _ = prerr_endline ("Radio listener " ^ action ^ " transaction failed") in
  let answer (read_time, request) =
    (* Capture one instant per message. A listener write first asks for it
       inside Command.in_one_piece, after obtaining the writer lock. *)
    clock := lazy (read_time ());
    match request with
    | Submit (sent, outputs, document) ->
      let response = Submissions.submit db ~now ~load:(listener path document) ~warn:(warn "request")
          ~outputs:(fun () -> outputs) sent in
      Ok (receipt "signals_ready" response)
    | React (sent, document) ->
      let response = Submissions.react db ~now ~load:(listener path document) ~warn:(warn "reaction") sent in
      Ok (receipt "counted" response)
    | Hours (by, args, limit) ->
      let fits body = String.length (encode (success body)) <= limit in
      Hours.for_participant db ~load ~by ~audience:current ~now ~fits args
    | Observe ->
      Command.failed (Database.snapshot db (fun db ->
        let* station = effective db in
        Hours.observation db station (current ()) ~now:(now ())))
    | Report body ->
      let* tally = prepare () in
      let+ outcome = Command.failed (Radio_web_listener.record tally body) in
      `String (match outcome with
        | Tally.Recorded -> "recorded" | Full -> "full" | Off -> "off" | Bad_report _ -> "invalid")
    | Sample ->
      let* tally = prepare () in
      let+ period = Command.failed (Tally.sample tally) in
      `Int period in
  fun line ->
    match Result.bind (Command.failed (parse line)) answer with
    | Ok body -> success body
    | Error (Refused { code; reason }) ->
      `Assoc [ "refused", `Assoc [ "code", `String code; "reason", `String reason ] ]
    | Error (Failed _) -> `Assoc [ "unavailable", `String "audience" ]

let serve ~input ~write ~state ~station =
  let run () =
    if not (Sys.file_exists (Filename.concat state "radio.sqlite3")) then Error "Missing station"
    else
      let* db = Database.open_ ~state in
      Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
        let send value = write (encode value) in
        let answer = connection db station in
        let rec read () =
          match Eio.Buf_read.line input with
          | exception End_of_file -> Ok ()
          | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "Oversize message"
          | line -> send (answer line); read () in
        send protocol;
        read ()) in
  match run () with
  | Ok () -> 0
  | Error _ -> prerr_endline "The station audience is unavailable"; 1
