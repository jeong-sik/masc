(* One private connection serves host questions and the operator's editor.
   Only the former can resume a committed exchange. Never replay an edit
   after losing its reply. *)

open Cmdliner
open Result.Syntax

module Database = Radio_store.Database
module Intake = Radio_worker.Intake
module Questions = Radio_worker.Questions
module Reply = Lane_worker_reply

let protocol = Radio_install.Programs.protocol

let prepare env db ~reader ~load ~now ~max_reply_bytes () =
  let fetch url =
    let+ (page : Page_text.page) =
      Radio_outside.Source.read ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
        ~domain_mgr:(Eio.Stdenv.domain_mgr env) url in
    { Radio_store.Script_question.title = page.title; text = page.text } in
  Intake.prepare ~reader db ~load ~now ~max_reply_bytes ~fetch

let serve env ~sw ~state ~settings ~max_reply_bytes =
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
  let exchange line =
    let changed = ref false in
    let settings_changed () = changed := true in
    let invalid () = Reply.text ~is_error:true "Expected a radio host tool and its arguments" in
    let operator ?equipment name previous_pending arguments =
      Radio_worker.operator_settings ~connect ~station ~settings_changed ~max_reply_bytes
        ~previous_pending ?equipment name (Some arguments) in
    let reply = match Addon_records.Json.of_string line with
      | Ok (`List [ `String name; `Bool previous_pending; arguments ]) ->
        operator name previous_pending arguments
      | Ok (`List [ `String name; `Bool previous_pending; arguments; `Assoc [ "voice_equipment", equipment ] ]) ->
        operator ~equipment name previous_pending arguments
      | Ok (`List [ `String name; arguments ]) ->
        (match Questions.tool name with None -> invalid () | Some tool -> question tool arguments)
      | Ok _ | Error _ -> invalid () in
    `Assoc [ "reply", Mcp_protocol.Mcp_types.tool_result_to_yojson reply;
             "settings_changed", `Bool !changed ] in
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

let run state settings max_reply_bytes =
  if max_reply_bytes <= 0 || max_reply_bytes > Sys.max_string_length / 2 then (
    prerr_endline "Invalid radio reply limit"; 2)
  else
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
          Eio.Switch.run (fun sw -> serve env ~sw ~state ~settings ~max_reply_bytes))))

let command =
  let folder name doc = Arg.(required & opt (some dir) None & info [ name ] ~docv:"DIR" ~doc) in
  let state = folder "state" "The running station's private state folder." in
  let settings = Arg.(value & opt (some dir) None & info [ "settings" ] ~docv:"DIR"
      ~doc:"Directory holding station.toml for the operator and the station's presenters.") in
  let limit = Arg.(required & opt (some int) None & info [ "max-reply-bytes" ] ~docv:"BYTES"
      ~doc:"The reply limit negotiated with the host.") in
  Cmd.v (Cmd.info "radio-patchbay" ~doc:"Serve the station's host questions and operator settings.")
    Term.(const run $ state $ settings $ limit)

let main = function
  | [ "--protocol" ] -> print_endline protocol; 0
  | [ "--plan" ] -> Masc_radio_plan.main ()
  | "--routes" :: arguments -> Masc_radio_routes.main arguments
  | arguments -> Cmd.eval' ~argv:(Array.of_list ("radio-patchbay" :: arguments)) command
