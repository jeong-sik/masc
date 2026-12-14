(** A Keeper turn on an ACP host ({!Keeper_acp_runtime.run}) whose agent is
    a mock, once with the server's root switch, where the host is pooled
    and outlives the turn, and once without it, where the host is the
    turn's own. A [Native_none] host runs in a folder made for it alone,
    which goes with the host; the Keeper's eviction says how it went. A
    [Native_read] host runs in the Keeper's own folder, which stays. *)

open Alcotest
open Masc

(* Answers [initialize], [session/new] and [session/prompt], and anything
   else with an empty result. At [session/new] it writes its working folder
   to its first argument. With "lock" as its second, it then makes a
   [locked] folder there that no removal can empty: a file in a folder whose
   mode is 0o500. *)
let mock_agent =
  {|#!/usr/bin/env python3
import json, os, sys

cwd_marker = sys.argv[1]
lock = sys.argv[2] == "lock"

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method is None or req_id is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        with open(cwd_marker, "w") as marker:
            marker.write(os.getcwd())
        if lock:
            locked = os.path.join(os.getcwd(), "locked")
            os.mkdir(locked)
            with open(os.path.join(locked, "kept"), "w") as kept:
                kept.write("kept")
            os.chmod(locked, 0o500)
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "host-folders", "configOptions": []}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "host-folders",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "ANSWER"}}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "stopReason": "end_turn",
            "usage": {"inputTokens": 10, "outputTokens": 1, "totalTokens": 11}}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|}
;;

(* Where the host's root switch comes from. *)
type host_switch =
  | Root_switch  (** The server's root switch: the host is pooled. *)
  | Turn_switch  (** None: the host is made for the turn and ends with it. *)

let host_switch_name = function
  | Root_switch -> "pooled_host"
  | Turn_switch -> "turn_host"
;;

let exists path =
  match Unix.lstat path with
  | (_ : Unix.stats) -> true
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let skip_as_root () =
  if Unix.geteuid () = 0
  then (
    prerr_endline
      "skipped: root removes a folder whose mode is 0o500, so no removal is left";
    skip ())
;;

(* Unlocks and removes the folder the mock locked under [cwd], if any. *)
let remove_locked cwd =
  let locked = Filename.concat cwd "locked" in
  if exists locked then Unix.chmod locked 0o700;
  Fs_compat.remove_tree cwd
;;

(* A fresh base path, user config directory, mock agent and Keeper. [f]
   gets them and the file the mock writes its working folder to. *)
let with_keeper keeper_name f =
  Masc_test_deps.with_user_config_dir (fun config_dir ->
    let base_path = Filename.temp_dir "masc-acp-host-folders-" "" |> Unix.realpath in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree base_path)
      (fun () ->
         Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None keeper_name;
         let script = Filename.concat base_path "mock_agent.py" in
         Out_channel.with_open_bin script (fun output -> output_string output mock_agent);
         let cwd_marker = Filename.concat base_path "host-cwd" in
         f ~config_dir ~base_path ~script ~cwd_marker))
;;

(* One Keeper turn on the mock, by [host_switch]. *)
let run_turn ~env ~base_path ~keeper_name ~script ~cwd_marker ~lock ~posture host_switch =
  let config : Runtime_execution.acp_client =
    { driver = Runtime_acp_client.Antigravity
    ; cli_path = "python3"
    ; args = [ script; cwd_marker; (if lock then "lock" else "keep") ]
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_client.keep_cli_default
    ; effort = None
    ; mode = None
    ; contributor_mode = Runtime_acp_client.default_contributor_mode
    ; oauth_source = None
    }
  in
  let runtime_id = "host-folders.agy" in
  let turn () =
    let outcome =
      Keeper_acp_runtime.run
        ~input_speaker:None
        ~keeper_turn_ref:None
        ~on_history_ready:(fun (_ : Keeper_acp_runtime.history_update) -> ())
        ~input_limit:
          (Result.get_ok
             (Agent_core.Llm_provider.Input_budget.of_agent_window
                ~model_id:runtime_id
                ~max_context_tokens:400_000))
        ~read_retained_media:None
        ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
        ~host:
          (Masc_test_deps.host_account
             (Runtime_account_access.Acp_client Runtime_acp_client.Antigravity))
        ~configured_reasoning_effort:None
        ~input_source:(Keeper_request_source.Keeper_history { trace_id = keeper_name })
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
        ~history_front:Keeper_turn_history.starts_whole
        ~accepts_image_input:false
        ~required_native_posture:posture
        ~runtime_id
        ~keeper_name
        ~pre_tool_rejects:(ref [])
        ~base_path
        ~goal:"QUESTION"
        ~goal_blocks:None
        ~system_prompt:"System prompt."
        ~tools:[]
        ~initial_messages:[]
        ~model_input_projection:None
        ~on_transmitted_model_input:ignore
        ~hooks:None
        ~context_injector:None
        ~context:None
        ~event_bus:None
        ~raw_trace:None
        ~on_event:None
        ~config
        ()
    in
    match outcome.result with
    | Ok (_ : Runtime_agent.run_result) -> ()
    | Error error -> failf "the turn failed: %s" (Agent_core.Error.to_string error)
  in
  let snapshot = Eio_context.snapshot_state () in
  Fun.protect
    ~finally:(fun () -> Eio_context.restore_state snapshot)
    (fun () ->
       Eio_context.set_env env;
       match host_switch with
       | Root_switch ->
         Eio.Switch.run (fun sw ->
           Eio_context.with_test_env
             ~net:(Eio.Stdenv.net env)
             ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env)
             ~sw
             (fun () ->
                turn ();
                Keeper_acp_runtime.evict_keeper ~keeper_name))
       | Turn_switch ->
         check bool "no root switch, so the turn makes its own host" true
           (Option.is_none (Eio_context.get_root_switch_opt ()));
         turn ();
         Keeper_acp_runtime.evict_keeper ~keeper_name)
;;

let outcome_label = function
  | Runtime_acp_client.Closed -> "closed"
  | Runtime_acp_client.Child_not_reaped -> "child not reaped"
  | Runtime_acp_client.Host_folders_left (first, rest) ->
    "folders left: "
    ^ String.concat ", " (List.map Runtime_acp_client.folder_left_to_string (first :: rest))
;;

(* The folder made for a [Native_none] host goes with it: the eviction
   finds every host ended with its folders removed. *)
let test_an_isolated_host_folder_goes_with_the_host host_switch () =
  let keeper_name = "isolated-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let outcome =
        run_turn
          ~env
          ~base_path
          ~keeper_name
          ~script
          ~cwd_marker
          ~lock:false
          ~posture:Runtime_native_tools.Native_none
          host_switch
      in
      let cwd = read_file cwd_marker in
      check string "the eviction" "closed" (outcome_label outcome);
      check bool "the host ran in a folder made for it" true
        (String.starts_with ~prefix:"masc-acp-iso-keeper-" (Filename.basename cwd));
      check bool "that folder is gone" false (exists cwd)))
;;

(* A [Native_none] host's folder that its removal cannot empty is what the
   Keeper's eviction names, so the eviction learned how the host ended. *)
let test_an_isolated_host_folder_left_is_named host_switch () =
  skip_as_root ();
  let keeper_name = "isolated-left-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir:_ ~base_path ~script ~cwd_marker ->
    Eio_main.run (fun env ->
      let outcome =
        Fun.protect
          ~finally:(fun () -> if exists cwd_marker then remove_locked (read_file cwd_marker))
          (fun () ->
             run_turn
               ~env
               ~base_path
               ~keeper_name
               ~script
               ~cwd_marker
               ~lock:true
               ~posture:Runtime_native_tools.Native_none
               host_switch)
      in
      match outcome with
      | Runtime_acp_client.Host_folders_left ({ path; detail = _ }, []) ->
        check string "the eviction names the host's folder" (read_file cwd_marker) path
      | Runtime_acp_client.Host_folders_left (_, _ :: _)
      | Runtime_acp_client.Closed
      | Runtime_acp_client.Child_not_reaped ->
        failf "expected the host's folder left, got %s" (outcome_label outcome)))
;;

(* A [Native_read] host runs in the Keeper's own folder, which outlives the
   host. *)
let test_the_keepers_folder_stays host_switch () =
  let keeper_name = "keeper-folder-" ^ host_switch_name host_switch in
  with_keeper keeper_name (fun ~config_dir ~base_path ~script ~cwd_marker ->
    let keeper_folder =
      match
        Keeper_acp_runtime.For_testing.native_cwd_of_posture
          ~config_dir:(Some config_dir)
          ~base_path
          ~keeper_name
          ~required_native_posture:(Some Runtime_native_tools.Native_read)
          Runtime_native_tools.Native_read
      with
      | Ok (Keeper_acp_pool.Keeper_folder dir) -> dir
      | Ok Keeper_acp_pool.Isolated_per_spawn -> fail "a Native_read host got a folder of its own"
      | Error error -> failf "the Keeper's folder: %s" (Agent_core.Error.to_string error)
    in
    Eio_main.run (fun env ->
      let outcome =
        run_turn
          ~env
          ~base_path
          ~keeper_name
          ~script
          ~cwd_marker
          ~lock:false
          ~posture:Runtime_native_tools.Native_read
          host_switch
      in
      check string "the eviction" "closed" (outcome_label outcome);
      check string "the host ran in the Keeper's folder" (Unix.realpath keeper_folder)
        (read_file cwd_marker);
      check bool "the Keeper's folder stays" true (exists keeper_folder)))
;;

let () =
  run
    "keeper_acp_host_folders"
    (List.map
       (fun host_switch ->
          ( host_switch_name host_switch
          , [ test_case "an isolated host's folder goes with the host" `Quick
                (test_an_isolated_host_folder_goes_with_the_host host_switch)
            ; test_case "an isolated host's folder left is named" `Quick
                (test_an_isolated_host_folder_left_is_named host_switch)
            ; test_case "the Keeper's folder stays" `Quick
                (test_the_keepers_folder_stays host_switch)
            ] ))
       [ Root_switch; Turn_switch ])
;;
