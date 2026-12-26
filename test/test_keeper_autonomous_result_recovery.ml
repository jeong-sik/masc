(* A real native run with the autonomous Keeper's journal and checkpoint
   sink. The HTTP peer sees the result before the process dies. The next
   process reads only the workspace and asks another HTTP peer. *)
open Masc
open Alcotest
module Checkpoints = Keeper_turn_checkpoint
module Journal = Keeper_request_execution
module Recovery = Keeper_transcript_tail_recovery

let get = function Ok value -> value | Error detail -> fail detail
let keeper_name = "autonomous-proof"
let session_id = "autonomous-proof-trace"
let model_id = "autonomous-proof-model"
let tool_name = "record_effect"
let first = "first"
let target = "target"
let fresh = "fresh"
let exit_code = 86
let child_flag = "--crash-after-result"

let with_runtime f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Eio.Switch.on_release sw Fs_compat.clear_fs;
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
  |> Result.map_error Runtime_agent_execution_runtime.initialization_error_to_string |> get;
  let original = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish original);
  let source = Printf.sprintf
    "[[models]]\nmodel_id=%S\nprovider_name=\"fixture\"\nbase=\"openai_chat\"\nmax_context_tokens=8192\nmax_output_tokens=128\nsupports_tools=true\nsupports_native_streaming=false\n" model_id in
  let models = Llm_provider.Model_catalog.of_toml_string ~source:"autonomous-test" source |> get in
  Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models));
  f env sw
;;

let reply calls =
  let message =
    [ "role", `String "assistant"; "content", `String "noted" ]
    @ if calls = [] then [] else [ "tool_calls", `List calls ]
  in
  `Assoc
    [ "id", `String "response"; "model", `String model_id
    ; "choices", `List [ `Assoc
        [ "index", `Int 0; "message", `Assoc message
        ; "finish_reason", `String (if calls = [] then "stop" else "tool_calls") ] ]
    ; "usage", `Assoc [ "prompt_tokens", `Int 1; "completion_tokens", `Int 1; "total_tokens", `Int 2 ]
    ]
  |> Yojson.Safe.to_string
;;

let call id =
  `Assoc
    [ "id", `String id; "type", `String "function"
    ; "function", `Assoc [ "name", `String tool_name; "arguments", `String "{}" ] ]
;;

let results body id =
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string body |> member "messages" |> to_list
  |> List.filter_map (fun message ->
    if member "tool_call_id" message = `String id
    then Some (member "content" message |> to_string)
    else None)
;;

let effect_path root = Filename.concat root "effects"
let effect_count root = (Unix.stat (effect_path root)).st_size
;;

let runtime root base_url =
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url ~request_path:"/v1/chat/completions" () in
  let schema = Agent_core.Types.tool_schema_of_input_schema ~name:tool_name
      ~description:"Record the invocation"
      ~input_schema:(`Assoc ["type",`String "object";"properties",`Assoc []]) () |> get in
  let tool = Agent_core.Tool.of_schema schema (fun _ _ ->
    Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o600
      (effect_path root) (fun ch -> output_char ch 'x');
    let content = Printf.sprintf "effect-%d" (effect_count root) in
    Ok { Agent_core.Types.content; content_blocks = None; _meta = None })
  in
  Runtime_agent.default_config ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
    ~name:keeper_name ~provider_cfg ~system_prompt:"Record the work." ~tools:[tool]
;;

let ask ~sw ~net ?agent_core_checkpoint config =
  Runtime_agent.run_blocks ~sw ~net ~config ?agent_core_checkpoint
    ~execution_capture:(Runtime_agent.execution_capture config) [Agent_core.Types.Text "Continue."]
  |> Result.map_error Runtime_agent.run_failure_error
  |> Result.map (fun (_ : Runtime_agent.run_result) -> ())
;;

let load session_dir =
  Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id
  |> Result.map_error Keeper_checkpoint_store.checkpoint_load_error_to_string |> get
;;

let begin_run ~crash root =
  with_runtime @@ fun env sw ->
  let config = Workspace.default_config root in
  ignore (Workspace.init config ~agent_name:None);
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String keeper_name; "trace_id",`String session_id]) |> get in
  Keeper_meta_store.replace_snapshot config meta |> get;
  let session_dir = Keeper_fs.keeper_session_dir config session_id in
  Fs_compat.mkdir_p session_dir;
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
         match index with
         | 0 -> `OK, reply [call first]
         | 1 -> `OK, reply [call target]
         | 2 ->
           check (list string) "the original model read the result" ["effect-2"] (results body target);
           if crash then Unix._exit exit_code;
           `OK, reply []
         | _ -> fail "unexpected request before restart"))
  in
  let place : Keeper_turn_log_recorder.place =
    { keepers_dir = Workspace.keepers_runtime_dir config; base_path = root
    ; keeper_name; session_dir; session_id }
  in
  let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
  Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:model_id
    ~task:Keeper_turn_log.No_task ~stimuli:[] ~succeeded:(fun () -> true)
    (fun turn_log ->
      let seed = Keeper_context_core.create ~eio:true ~system_prompt:"Record the work."
        |> Keeper_context_core.resume_checkpoint_of_context in
      let checkpoints = Checkpoints.create ~base_path:root ~keeper_name ~session_dir
          ~trace_id:meta.runtime.trace_id ~turn_id:1 ~turn_log ~source:(Checkpoints.Keeper_checkpoint None)
          ~history:(Keeper_turn_history.Full seed) ~working_context:None () in
      let config = runtime root server.base_url in
      let config = { config with checkpoint_sink = Some (Checkpoints.sink checkpoints)
        ; hooks = Some (Checkpoints.observe_stop_reason checkpoints Agent_core.Hooks.empty) } in
      let journal, config = Journal.prepare ~history_trace_id:session_id ~first_message:0
          ~base_path:root ~keeper_name ~config () |> get in
      Out_channel.with_open_bin (Filename.concat root "call") (fun ch ->
        output_string ch (Journal.call_id journal));
      Checkpoints.with_dispatch checkpoints (fun () -> ask ~sw ~net:env#net config)
      |> Result.map_error Agent_core.Error.to_string |> get)
;;

let interrupted root =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let child = Eio.Process.spawn ~sw env#process_mgr [Sys.executable_name; child_flag; root] in
  match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Process.await child) with
  | `Exited status -> check int "died after the second result reached the model" exit_code status
  | `Signaled signal -> failf "signal %d" signal
;;

let test_restart ~crash () =
  let root = Filename.temp_dir "autonomous-results-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
  @@ fun () ->
  if crash then interrupted root else begin_run ~crash:false root;
  with_runtime @@ fun env sw ->
  let config = Workspace.default_config root in
  let session_dir = Keeper_fs.keeper_session_dir config session_id in
  let call_id = In_channel.with_open_bin (Filename.concat root "call") In_channel.input_all in
  let projection = Journal.reopen ~base_path:root ~keeper_name ~call_id |> get
    |> Journal.projection |> get in
  let module Projection = Agent_core.Agent.Execution_projection in
  let settled = Projection.settled_tool_invocations projection
    |> Result.map_error Projection.error_to_string |> get in
  check int "both effects are durably settled" 2 (List.length settled);
  let messages = (load session_dir).messages in
  check bool "only process death leaves the second result deferred" crash
    (match Keeper_transcript_unit.validate_provider_transcript messages with
     | Ok () -> false
     | Error (Unresolved_tool_results {tool_use_ids}) -> tool_use_ids = [target]
     | Error (Invalid_transcript_structure error) ->
       fail (Keeper_transcript_unit.show_structural_error error));
  let report = Recovery.recover_open_tails config in
  check int "no recovery failures" 0 report.failed;
  check int "the missing result is appended once" (if crash then 1 else 0) report.tool_results_appended;
  check int "a second boot changes nothing" 0 (Recovery.recover_open_tails config).closed;
  check int "boot never ran a tool" 2 (effect_count root);
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index _ ->
        `OK, reply (if index = 0 then [call fresh] else []))) in
  let config = runtime root server.base_url in
  ask ~sw ~net:env#net ~agent_core_checkpoint:(load session_dir) config
  |> Result.map_error Agent_core.Error.to_string |> get;
  match Exact_output_fixture.request_bodies server with
  | [before; after] ->
    check (list string) "the previous result is unchanged" ["effect-1"] (results before first);
    check (list string) "the model reads the actual deferred result" ["effect-2"] (results before target);
    check (list string) "a new ID runs the same arguments" ["effect-3"] (results after fresh);
    check int "only the new request ran" 3 (effect_count root)
  | _ -> fail "expected one new call and a final answer"
;;

let () =
  match Array.to_list Sys.argv with
  | [_; flag; root] when String.equal flag child_flag -> begin_run ~crash:true root
  | _ -> run "Keeper autonomous tool results"
      [ "restart",
        [ test_case "normal completion keeps both results" `Quick (test_restart ~crash:false)
        ; test_case "hard exit after the second result" `Quick (test_restart ~crash:true)
        ] ]
