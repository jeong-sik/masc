(* This private connection belongs to one station. Only [body] comes from
   the browser. The host supplies the clock and the authenticated identity. *)
module Command = Radio_store.Command
module Config = Radio_station.Config
module Database = Radio_store.Database
module Hours = Radio_store.Listener_hours
module Tally = Radio_store.Tally
open Result.Syntax

let protocol = `Assoc [ "radio_audience", `Int 1 ]

type question =
  | Report of Yojson.Safe.t
  | Sample
  | Observe
  | Hours of string option * Yojson.Safe.t * int

let question = function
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

let parse line =
  let* value = Addon_records.Json.of_string line in
  match value with
  | `List [ time; request ] ->
    let* now = Radio_store.Fields.as_real "time" time in
    let* _ = Radio_store.Instant.exact "time" now in
    let+ request = question request in
    now, request
  | _ -> Error "Invalid station message"

let success body = `Assoc [ "ok", body ]
let encode value = Yojson.Safe.to_string value ^ "\n"

(* One reader serializes the four operations. The tally may only consult
   the settings and time of its current frame. It never reads a file while
   committing a report or a sample. *)
let connection db path initial =
  let settings = ref initial and clock = ref (Unix.gettimeofday ()) in
  let now () = !clock in
  let tally = Tally.create db ~config:(fun () -> !settings) ~now in
  let load () =
    let+ station = Config.load path in
    if Option.is_none station.listener_counts then Tally.discard tally;
    station in
  let effective db =
    let* base = load () in
    Radio_store.Channels.on_air db base in
  let prepare () =
    match Database.snapshot db effective with
    | Ok station -> settings := station; Ok ()
    | Error why ->
      (* A tab may have tried to report while we could not identify the
         station. Resume sampling only after all tabs can report again.
         A failed history or observation read is not a reporting gap. *)
      Tally.interrupt_sampling tally;
      Error (Command.Failed why) in
  let answer (at, request) =
    clock := at;
    match request with
    | Hours (by, args, limit) ->
      let fits body = String.length (encode (success body)) <= limit in
      Hours.for_participant db ~load ~by ~audience:(fun () -> Tally.current tally) ~now ~fits args
    | Observe ->
      Command.failed (Database.snapshot db (fun db ->
        let* station = effective db in
        Hours.observation db station (Tally.current tally) ~now:at))
    | Report body ->
      let* () = prepare () in
      let+ outcome = Command.failed (Radio_web_listener.record tally body) in
      `String (match outcome with
        | Tally.Recorded -> "recorded" | Full -> "full" | Off -> "off" | Bad_report _ -> "invalid")
    | Sample ->
      let* () = prepare () in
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
    let* initial = Config.load station in
    if not (Sys.file_exists (Filename.concat state "radio.sqlite3")) then Error "Missing station"
    else
      let* db = Database.open_ ~state in
      Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
        let send value = write (encode value) in
        let answer = connection db station initial in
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
