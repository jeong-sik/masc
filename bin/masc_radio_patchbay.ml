(* The station owns the clock and the state folder. This process has a
   second connection for the private host tools. An interrupted exchange
   restarts from the committed handoff, question or answer in that file. *)

open Cmdliner
open Result.Syntax

module Database = Radio_store.Database
module Excerpt = Radio_store.Excerpt
module Questions = Radio_worker.Questions
module Reply = Lane_worker_reply

let protocol = Yojson.Safe.to_string (`Assoc [ "radio_patchbay", `Int 1 ])

let prepare env db ~reader ~settings ~now ~max_reply_bytes () =
  let load () =
    let* settings = Option.to_result settings ~none:"An unprepared question needs its station settings" in
    let+ station = Radio_station.Config.load (Filename.concat settings "station.toml") in
    let rights = match Excerpt.rights ~file:(Filename.concat settings "report-sources.json") with
      | Ok rights -> rights
      | Error _ ->
        prerr_endline "Radio cannot read report-sources.json. No excerpts are authorized.";
        Excerpt.none in
    station, rights in
  let fetch url =
    let+ (page : Page_text.page) =
      Radio_outside.Source.read ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
        ~domain_mgr:(Eio.Stdenv.domain_mgr env) url in
    { Radio_store.Script_question.title = page.title; text = page.text } in
  Radio_worker.Intake.prepare ~reader db ~load ~now ~max_reply_bytes ~fetch

let answer ~prepare db ~now ~max_reply_bytes line =
  let invalid () = Reply.text ~is_error:true "Expected a radio host tool and its arguments" in
  match Addon_records.Json.of_string line with
  | Ok (`List [ `String name; arguments ]) ->
    (match Questions.tool name with
     | None -> invalid ()
     | Some tool -> Questions.answer ~prepare db ~now ~max_reply_bytes tool arguments)
  | Ok _ | Error _ -> invalid ()

let serve env ~sw ~state ~settings ~max_reply_bytes =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let reader = Radio_worker.Intake.reader ~sw ~report:prerr_endline in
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
  let exchange line =
    match connect () with
    | Error reason -> Reply.text ~is_error:true reason
    | Ok db ->
      let prepare = prepare env db ~reader ~settings ~now ~max_reply_bytes in
      answer ~prepare db ~now ~max_reply_bytes line in
  let input = Eio.Buf_read.of_flow ~max_size:(max (1024 * 1024) (2 * max_reply_bytes)) (Eio.Stdenv.stdin env) in
  let send text = Eio.Flow.copy_string (text ^ "\n") (Eio.Stdenv.stdout env) in
  let rec read () =
    match Eio.Buf_read.line input with
    | exception End_of_file -> 0
    | exception Eio.Buf_read.Buffer_limit_exceeded -> 1
    | line ->
      exchange line
      |> Mcp_protocol.Mcp_types.tool_result_to_yojson
      |> Yojson.Safe.to_string |> send;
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
      ~doc:"Directory holding station.toml when the station submits presenter questions.") in
  let limit = Arg.(required & opt (some int) None & info [ "max-reply-bytes" ] ~docv:"BYTES"
      ~doc:"The reply limit negotiated with the host.") in
  Cmd.v (Cmd.info "radio-patchbay" ~doc:"Carry the station's questions to its host and record its answers.")
    Term.(const run $ state $ settings $ limit)

let main = function
  | [ "--protocol" ] -> print_endline protocol; 0
  | "--routes" :: arguments -> Masc_radio_routes.main arguments
  | arguments -> Cmd.eval' ~argv:(Array.of_list ("radio-patchbay" :: arguments)) command
