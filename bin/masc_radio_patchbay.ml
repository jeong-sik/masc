(* One private connection carries the station's host questions and tools.
   Never replay a change after losing its reply. *)

open Cmdliner
open Result.Syntax

module Database = Radio_store.Database
module Intake = Radio_worker.Intake
module Questions = Radio_worker.Questions
module Reply = Lane_worker_reply

let protocol = Radio_install.Programs.protocol

(* Invoked by the station after interrupted recordings have been accounted
   for. Neither a host reconnect nor an operator tool starts recovery. *)
let recovery_request input =
  let module Field = Radio_store.Fields in
  let read fields =
    let* () = Field.only [ "installation"; "at"; "station_outputs" ] fields in
    let* name = Field.need Field.as_text "installation" fields in
    let* installation = Radio_station.Text.slug name in
    let* now = Field.need Field.as_real "at" fields in
    let* _ = Radio_store.Instant.exact "at" now in
    let+ outputs = Field.need (fun _ -> Field.station_outputs) "station_outputs" fields in
    installation, now, outputs in
  let* value = Addon_records.Json.of_string input in
  Field.as_object read "recovery" value

type recovery_failure = Request | Open_station | Transaction

let recover state input =
  let* installation, now, outputs = Result.map_error (fun _ -> Request) (recovery_request input) in
  let* db = Result.map_error (fun _ -> Open_station) (Database.resume ~state) in
  Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
    Database.transaction db (fun writer ->
      Result.map ignore (Radio_store.Expiry.on_boot writer ~installation ~outputs ~now))
    |> Result.map_error (fun _ -> Transaction))

(* Never include private paths, database diagnostics or script text in
   the station's log. The stage names describe operations, not guesses
   about which input or database error caused the failure. *)
let recovery_stage = function
  | Request -> "request"
  | Open_station -> "open_station"
  | Transaction -> "transaction"

let prepare env db ~reader ~load ~now ~max_reply_bytes () =
  let fetch url =
    let+ (page : Page_text.page) =
      Radio_outside.Source.read ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
        ~domain_mgr:(Eio.Stdenv.domain_mgr env) url in
    { Radio_store.Script_question.title = page.title; text = page.text } in
  Intake.prepare ~reader db ~load ~now ~max_reply_bytes ~fetch

let serve env ~sw ~state ~settings ~standalone_roster ~max_reply_bytes =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let reader = Intake.reader ~sw ~report:prerr_endline in
  let station = Option.map (fun path -> Filename.concat path "station.toml") settings in
  let load = Intake.settings ~station in
  let connected = ref None in
  let connect () =
    match !connected with
    | Some db -> Ok db
    | None when not (Sys.file_exists (Filename.concat state "radio.sqlite3")) ->
      Error "The station has not opened its records"
    | None ->
      let+ db = Database.open_ ~state in
      Eio.Switch.on_release sw (fun () -> Database.close db);
      connected := Some db;
      db in
  let question tool arguments =
    match connect () with
    | Error reason -> Reply.text ~is_error:true reason
    | Ok db ->
      let prepare = prepare env db ~reader ~load ~now ~max_reply_bytes in
      let may_send = Intake.may_send db ~load ~now in
      Questions.answer ~prepare ~may_send db ~now ~max_reply_bytes tool arguments in
  let exchange =
    Radio_worker.exchange ~connect ~station ?standalone_roster ~now ~max_reply_bytes ~question in
  let input = Eio.Buf_read.of_flow ~max_size:(max (1024 * 1024) (2 * max_reply_bytes)) (Eio.Stdenv.stdin env) in
  let send text = Eio.Flow.copy_string (text ^ "\n") (Eio.Stdenv.stdout env) in
  let rec read () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line ->
      exchange line |> Yojson.Safe.to_string |> send;
      read () in
  (* The greeting declares protocol compatibility. An unavailable file is
     a failed exchange. The next request can open it on the same pipe. *)
  send protocol;
  read ()

let run state settings standalone_roster max_reply_bytes =
  if Option.is_some settings && Option.is_some standalone_roster then (
    prerr_endline "Choose either station settings or a standalone roster"; 2)
  else if max_reply_bytes <= 0 || max_reply_bytes > Sys.max_string_length / 2 then (
    prerr_endline "Invalid radio reply limit"; 2)
  else
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          Eio.Switch.run (fun sw -> serve env ~sw ~state ~settings ~standalone_roster ~max_reply_bytes))))

let command =
  let folder name doc = Arg.(required & opt (some dir) None & info [ name ] ~docv:"DIR" ~doc) in
  let state = folder "state" "The running station's private state folder." in
  let settings = Arg.(value & opt (some dir) None & info [ "settings" ] ~docv:"DIR"
      ~doc:"Directory holding station.toml for the operator and the station's presenters.") in
  let standalone = Arg.(value & opt (some file) None & info [ "standalone-roster" ] ~docv:"FILE"
      ~doc:"Read-only packaged roster for stations started without a data directory.") in
  let limit = Arg.(required & opt (some int) None & info [ "max-reply-bytes" ] ~docv:"BYTES"
      ~doc:"The reply limit negotiated with the host.") in
  Cmd.v (Cmd.info "radio-patchbay" ~doc:"Serve station questions, settings, shifts, request replies and press pages.")
    Term.(const run $ state $ settings $ standalone $ limit)

let main = function
  | [ "--protocol" ] -> print_endline protocol; 0
  | [ "--plan" ] -> Masc_radio_plan.main ()
  | [ "--recover"; "--state"; state ] ->
    (match recover state (In_channel.input_all stdin) with
     | Ok () -> print_endline (Yojson.Safe.to_string (`Assoc [ "recovered", `Bool true ])); 0
     | Error step ->
       print_endline (Yojson.Safe.to_string (`Assoc [ "failed_at", `String (recovery_stage step) ]));
       1)
  | "--routes" :: arguments -> Masc_radio_routes.main arguments
  | arguments -> Cmd.eval' ~argv:(Array.of_list ("radio-patchbay" :: arguments)) command
