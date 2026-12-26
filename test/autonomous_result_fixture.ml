(* A child runs the actual tool and exits without releasing its switch. The
   account server must start with no execution runtime inherited from it. *)
open Alcotest
open Masc

let session_id = "autonomous-proof-trace"
let target = "target"
let child_flag = "--crash-after-result"
let deferred = "deferred"
let exit_code = 86
let effect_path root = Filename.concat root "effects"
let effect_count root = (Unix.stat (effect_path root)).st_size
let original_path root = Filename.concat root "original"

let results body id =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string body |> member "messages" |> to_list
  |> List.filter_map (fun message ->
    if member "tool_call_id" message = `String id
    then Some (member "content" message |> to_string)
    else None)
;;

let load session_dir =
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
  | Ok checkpoint -> checkpoint
  | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
;;

let interrupt ~writer ~timeout ~cut root =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let child = Eio.Process.spawn ~sw env#process_mgr [writer; child_flag; cut; root] in
  match Eio.Time.with_timeout_exn env#clock timeout (fun () -> Eio.Process.await child) with
  | `Exited status -> check int "died at the requested boundary" exit_code status
  | `Signaled signal -> failf "signal %d" signal
;;

let check_before_exit session_dir =
  let checkpoint = load session_dir in
  (match Keeper_native_result_link.read checkpoint with
   | Ok (Some _) -> ()
   | Ok None -> fail "the open round has no journal reference"
   | Error detail -> fail detail);
  match Keeper_transcript_unit.validate_provider_transcript checkpoint.messages with
  | Error (Unresolved_tool_results { tool_use_ids }) ->
    check (list string) "only the second result is missing on disk" [target] tool_use_ids
  | Error (Invalid_transcript_structure error) ->
    fail (Keeper_transcript_unit.show_structural_error error)
  | Ok () -> fail "the result was already saved before the process died"
;;

let leave_open_for_server ~timeout root =
  let writer =
    Filename.concat (Filename.dirname Sys.executable_name) "test_keeper_autonomous_result_recovery.exe"
  in
  interrupt ~writer ~timeout ~cut:deferred root;
  let original = In_channel.with_open_bin (original_path root) In_channel.input_all in
  let expected = results original target in
  check int "the provider received the second result once" 1 (List.length expected);
  fun config ->
    let checkpoint = load (Keeper_fs.keeper_session_dir config session_id) in
    let actual =
      List.concat_map
        (fun (message : Agent_core.Types.message) ->
           List.filter_map
             (function
               | Agent_core.Types.ToolResult { tool_use_id; content; outcome; _ }
                 when String.equal tool_use_id target ->
                 (match outcome with
                  | Tool_succeeded -> Some content
                  | Tool_failed _ -> fail "server boot replaced a settled success with an error")
               | ToolResult _ | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
               | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> None)
             message.content)
        checkpoint.messages
    in
    check (list string) "server boot restored the result the provider read" expected actual;
    check int "server boot did not repeat either tool" 2 (effect_count root)
;;
