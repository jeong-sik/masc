(* A real native run with the autonomous Keeper's journal and checkpoint
   sink. After a process exit or a cancellation, the next request goes
   to another HTTP peer. *)
open Masc
open Alcotest
open Autonomous_result_fixture
module Checkpoints = Keeper_turn_checkpoint
module Journal = Keeper_request_execution
module Recovery = Keeper_transcript_tail_recovery

let get = function Ok value -> value | Error detail -> fail detail
let keeper_name = "autonomous-proof"
let model_id = "autonomous-proof-model"
let tool_name = "record_effect"
let first = "first"
let fresh = "fresh"
let prompt = "Record the work."
type boundary = Completed | Deferred | Unlinked | Reused_id | Failed | In_batch | Cancel_batch | Attachment
type fault = Available | Missing | Broken | Journal_gone | Blob_store_blocked

exception Interrupted_tool

let png =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
let image_type = "image/png"

let cuts =
  [ deferred, Deferred; "unlinked", Unlinked; "reuse", Reused_id
  ; "failed", Failed; "batch", In_batch; "attachment", Attachment ]

let () = Server_startup_state.mark_state_ready ()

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
    "[[models]]\nmodel_id=%S\nprovider_name=\"fixture\"\nbase=\"openai_chat\"\nmax_context_tokens=8192\nmax_output_tokens=128\nsupports_tools=true\nsupports_image_input=true\nsupports_native_streaming=false\n" model_id in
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

let runtime ?(boundary=Completed) root base_url =
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url ~request_path:"/v1/chat/completions" () in
  let schema = Agent_core.Types.tool_schema_of_input_schema ~name:tool_name
      ~description:"Record the invocation"
      ~input_schema:(`Assoc ["type",`String "object";"properties",`Assoc []]) () |> get in
  let descriptor = Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Serial in
  let tool = Agent_core.Tool.of_schema ~descriptor schema (fun _ _ ->
    Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o600
      (effect_path root) (fun ch -> output_char ch 'x');
    let count = effect_count root in
    let content = Printf.sprintf "effect-%d" count in
    if count = 2 && boundary = In_batch then Unix._exit exit_code;
    if count = 2 && boundary = Cancel_batch then
      Eio.Cancel.sub (fun cancellation ->
        Eio.Cancel.cancel cancellation Interrupted_tool;
        Eio.Cancel.check cancellation);
    if count = 2 && boundary = Failed
    then Error { Agent_core.Types.message = content; recoverable = true; error_class = None }
    else
      let content_blocks =
        if count = 2 && boundary = Attachment then
          Some Llm_provider.Types.[Text content; Image { media_type = image_type; source = Base64 png }]
        else None
      in
      Ok { Agent_core.Types.content; content_blocks; _meta = None })
  in
  Runtime_agent.default_config ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
    ~name:keeper_name ~provider_cfg ~system_prompt:prompt ~tools:[tool]
;;

let ask ~sw ~net ?agent_core_checkpoint config =
  Runtime_agent.run_blocks ~sw ~net ~config ?agent_core_checkpoint
    ~execution_capture:(Runtime_agent.execution_capture config) [Agent_core.Types.Text "Continue."]
  |> Result.map_error Runtime_agent.run_failure_error
  |> Result.map (fun (_ : Runtime_agent.run_result) -> ())
;;

let begin_run boundary root =
  with_runtime @@ fun env sw ->
  let config = Workspace.default_config root in
  ignore (Workspace.init config ~agent_name:None);
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String keeper_name; "trace_id",`String session_id]) |> get in
  Keeper_meta_store.replace_snapshot config meta |> get;
  let owners = Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config
    |> Result.map_error Keeper_owner_registry.install_error_to_string |> get in
  check int "one Keeper owns its input checkpoint" 1 owners;
  let session_dir = Keeper_fs.keeper_session_dir config session_id in
  Fs_compat.mkdir_p session_dir;
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index body ->
         match index with
         | 0 when boundary = In_batch || boundary = Cancel_batch -> `OK, reply [call first; call target]
         | 1 when boundary = Cancel_batch -> fail "the interrupted tool did not stop the turn"
         | 0 -> `OK, reply [call (if boundary = Reused_id then target else first)]
         | 1 -> `OK, reply [call target]
         | 2 ->
           let seen = results body target in
           check int "the original model read the result"
             (if boundary = Reused_id then 2 else 1) (List.length seen);
           if boundary = Deferred then check_before_exit session_dir;
           Out_channel.with_open_bin (original_path root) (fun ch ->
             output_string ch body);
           if boundary <> Completed then Unix._exit exit_code;
           `OK, reply []
         | _ -> fail "unexpected request before restart"))
  in
  let place : Keeper_turn_log_recorder.place =
    { keepers_dir = Workspace.keepers_runtime_dir config; base_path = root
    ; keeper_name; session_dir; session_id }
  in
  let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
  let run () =
    Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:model_id
      ~task:Keeper_turn_log.No_task ~stimuli:[] ~succeeded:(fun () -> true)
      (fun turn_log ->
        let seed = Keeper_context_core.create ~eio:true ~system_prompt:prompt
          |> Keeper_context_core.resume_checkpoint_of_context in
        let checkpoints = Checkpoints.create ~base_path:root ~keeper_name ~session_dir
            ~trace_id:meta.runtime.trace_id ~turn_id:1 ~turn_log ~source:(Checkpoints.Keeper_checkpoint None)
            ~history:(Keeper_turn_history.Full seed) ~working_context:None () in
        let config = runtime ~boundary root server.base_url in
        let sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
          let saved = Checkpoints.sink checkpoints snapshot in
          if snapshot.stage = After_tool_results_appended && snapshot.turn = 2 then
            check int "one result checkpoint for both quick calls" 1
              (Keeper_checkpoint_progress.tool_result_saves (Checkpoints.progress checkpoints));
          saved
        in
        let config = { config with checkpoint_sink = Some sink
          ; hooks = Some (Checkpoints.observe_stop_reason checkpoints Agent_core.Hooks.empty) } in
        let history_trace_id = if boundary = Unlinked then None else Some session_id in
        let journal, config = Journal.prepare ?history_trace_id ~first_message:0
            ~base_path:root ~keeper_name ~config () |> get in
        Out_channel.with_open_bin (Filename.concat root "call") (fun ch ->
          output_string ch (Journal.call_id journal));
        Checkpoints.with_dispatch checkpoints (fun () -> ask ~sw ~net:env#net config)
        |> Result.map_error Agent_core.Error.to_string |> get)
  in
  let owned () =
    match run () with
    | () when boundary = Cancel_batch -> fail "the turn should have been interrupted"
    | () -> ()
    | exception Eio.Cancel.Cancelled Interrupted_tool when boundary = Cancel_batch -> ()
  in
  match Keeper_owner_registry.run_autonomous_turn ~base_path:root ~keeper_name owned with
  | Ok (`Ran ()) -> ()
  | Ok (`Busy _) -> fail "fixture Owner did not start the autonomous turn"
  | Ok `Interrupted -> fail "fixture Owner interrupted the autonomous turn"
  | Error error -> fail (Keeper_owner_registry.command_error_to_string error)
;;

let interrupted root boundary =
  let cut = List.find_map (fun (cut, phase) -> if phase = boundary then Some cut else None) cuts
    |> Option.to_result ~none:"not a crash boundary" |> get in
  interrupt ~writer:Sys.executable_name ~timeout:Exact_output_fixture.fixture_wait_seconds ~cut root
;;

let disturb ~root ~config ~call_id ~boundary fault =
  let directory = List.fold_left Filename.concat (Workspace.keepers_runtime_dir config)
    [ keeper_name; "request-executions"; call_id ] in
  let locator = Filename.concat directory "locator.json" in
  let set_aside path = Unix.rename path (path ^ ".aside") in
  (* A previous run already stored the image. Move that copy away so
     only the bytes settled in the journal can reach the new request. *)
  let blobs = Tool_blob_store.root_dir (Tool_blob_store.create ~base_path:root) in
  if boundary = Attachment then set_aside blobs;
  match fault with
  | Available -> ()
  | Missing -> set_aside locator
  | Broken -> Out_channel.with_open_bin locator (fun ch -> output_string ch "{")
  | Journal_gone -> set_aside (Filename.concat directory "journal")
  | Blob_store_blocked -> Out_channel.with_open_bin blobs (fun ch -> output_string ch "occupied")
;;

let check_attachment root (checkpoint : Agent_core.Checkpoint.t) =
  let media = Tool_blob_media_store.of_base_path ~base_path:root in
  let stored =
    List.concat_map (fun (message : Agent_core.Types.message) ->
      List.concat_map Agent_core.History.stored_media message.content) checkpoint.messages in
  match stored with
  | [mime, reference] ->
    check string "the result names its image type" image_type mime;
    let bytes = media.get reference
      |> Result.map_error (fun error -> Agent_core.Error.to_string (Agent_core.Error.Media error))
      |> get in
    check string "the result resolves to the original bytes" (Base64.decode_exn png) bytes
  | _ -> fail "expected one stored image after boot"
;;

(* No boot sweep. Let the turn read the saved history and pass the messages
   through the same check as a fresh Keeper request. *)
let next_turn config =
  let meta =
    match Keeper_meta_store.read_meta config keeper_name |> get with
    | Some meta -> meta
    | None -> fail "the Keeper disappeared after the cancellation"
  in
  let start =
    Keeper_turn_start.read ~config ~meta ~base_dir:(Keeper_types_support.session_base_dir_ config)
      ~runtime_id:model_id ~model_choice:None
    |> Result.map_error Keeper_checkpoint_store.checkpoint_load_error_to_string |> get
  in
  let restored =
    match start.saved with
    | Keeper_turn_start.Loaded history -> Keeper_context_runtime.context_of_turn_history history
    | Absent | Superseded -> fail "the interrupted turn lost its checkpoint"
  in
  let checkpoint =
    Keeper_context_runtime.append_many restored start.unsaved
    |> Keeper_context_runtime.checkpoint_of_context
  in
  match Keeper_transcript_admission.admit ~checkpoint:(Some checkpoint) checkpoint.messages with
  | Ok (Some admitted, _) -> admitted
  | Ok (None, _) -> fail "the next request lost its checkpoint"
  | Error error -> fail (Agent_core.Error.to_string error)
;;

let with_stopped_run boundary f =
  let root = Filename.temp_dir "autonomous-results-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
  @@ fun () ->
  (match boundary with
   | Completed | Cancel_batch -> begin_run boundary root
   | Deferred | Unlinked | Failed | In_batch | Reused_id | Attachment -> interrupted root boundary);
  with_runtime @@ fun env sw ->
  let config = Workspace.default_config root in
  let session_dir = Keeper_fs.keeper_session_dir config session_id in
  f ~root ~config ~session_dir env sw
;;

let test_two_readers () =
  with_stopped_run Cancel_batch @@ fun ~root ~config ~session_dir _env _sw ->
  (* Both readers have already observed the same open head. Neither gets
     to reload the other reader's result before it tries to install. *)
  let original = Keeper_turn_history.Full (load session_dir) in
  let trace_id = Keeper_id.Trace_id.of_string session_id |> get in
  let recover () =
    Eio.Fiber.yield ();
    match Recovery.recover_before_turn ~base_path:root ~keeper_name ~session_dir
            ~trace_id original with
    | Ok history -> Some (Keeper_turn_history.checkpoint history)
    | Error (Keeper_checkpoint_store.Store_error _) -> None
    | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  in
  let left, right = Eio.Fiber.pair recover recover in
  let winner = match left, right with
    | Some saved, None | None, Some saved -> saved
    | None, None -> fail "neither reader installed the closed transcript"
    | Some _, Some _ -> fail "two readers installed from the same open head" in
  check bool "the saved checkpoint matches the only successful installation" true
    ((load session_dir).messages = winner.messages);
  check bool "a fresh turn reads the winning result once" true
    ((next_turn config).messages = winner.messages);
  check int "neither reader re-executed the tools" 2 (effect_count root)
;;

(* The run these tests stop is an autonomous turn's. *)
let recover_open_tails config =
  Recovery.recover_open_tails ~operation_was_cut_off:(fun (_ : string) -> Ok false) config
;;

let test_restart ?(fault=Available) boundary () =
  with_stopped_run boundary @@ fun ~root ~config ~session_dir env sw ->
  let call_id = In_channel.with_open_bin (Filename.concat root "call") In_channel.input_all in
  let projection = Journal.reopen ~base_path:root ~keeper_name ~call_id |> get
    |> Journal.projection |> get in
  let module Projection = Agent_core.Agent.Execution_projection in
  let settled = Projection.settled_tool_invocations projection
    |> Result.map_error Projection.error_to_string |> get in
  let partial = boundary = In_batch || boundary = Cancel_batch in
  check int "settlements before recovery" (if partial then 1 else 2)
    (List.length settled);
  let pending = match boundary with
    | In_batch | Cancel_batch -> [first; target]
    | Completed -> []
    | Deferred | Unlinked | Failed | Reused_id | Attachment -> [target] in
  let checkpoint = load session_dir in
  let linked checkpoint = Option.is_some (Keeper_native_result_link.read checkpoint |> get) in
  check bool "only a linked open tool round names its journal"
    (boundary <> Completed && boundary <> Unlinked) (linked checkpoint);
  let live = Keeper_context_core.context_of_agent_core_checkpoint checkpoint
    |> Keeper_context_core.resume_checkpoint_of_context in
  check bool "the live agent never sees the journal reference" false (linked live);
  check (list string) "requests still open on disk" pending
    (match Keeper_transcript_unit.validate_provider_transcript checkpoint.messages with
     | Ok () -> []
     | Error (Unresolved_tool_results {tool_use_ids}) -> tool_use_ids
     | Error (Invalid_transcript_structure error) ->
       fail (Keeper_transcript_unit.show_structural_error error));
  disturb ~root ~config ~call_id ~boundary fault;
  let recovered =
    if boundary = Cancel_batch then (
      let admitted = next_turn config in
      let trace_id = Keeper_id.Trace_id.of_string session_id |> get in
      (match Recovery.recover_before_turn ~base_path:root ~keeper_name ~session_dir
               ~trace_id (Keeper_turn_history.Full checkpoint) with
       | Error (Keeper_checkpoint_store.Store_error _) -> ()
       | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
       | Ok _ -> fail "a stale open checkpoint was allowed to replace the recovered history");
      check bool "a second reader has the same settled and unknown results" true
        ((load session_dir).messages = admitted.messages);
      admitted)
    else (
      let report = recover_open_tails config in
      check int "inaccessible evidence is reported" (if fault = Available then 0 else 1) report.failed;
      check int "each missing result is appended once" (List.length pending) report.tool_results_appended;
      load session_dir)
  in
  check int "a later boot changes nothing" 0 (recover_open_tails config).closed;
  check int "recovery never ran a tool" 2 (effect_count root);
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index _ ->
        `OK, reply (if index = 0 then [call fresh] else []))) in
  let config = runtime root server.base_url in
  check bool "the closed checkpoint no longer names the journal" false (linked recovered);
  if boundary = Attachment && fault = Available then check_attachment root recovered;
  let unknown = fault <> Available || partial || boundary = Unlinked in
  let open Agent_core.Types in
  let outcomes = List.concat_map (fun (message : message) ->
    List.filter_map (function
      | ToolResult {tool_use_id; outcome; _} when String.equal tool_use_id target -> Some outcome
      | ToolResult _ | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
      | ToolUse _ | ToolReference _ | Image _ | Document _ | Audio _ -> None)
      message.content) recovered.messages in
  (match List.rev outcomes with
   | Tool_failed {failure_kind=Unattributed_tool_error; error_class=Some Unknown} :: _ ->
     check bool "only unconfirmed effects are unknown" true unknown
   | Tool_failed _ :: _ -> check bool "a settled failure stays a failure" true (boundary = Failed)
   | Tool_succeeded :: _ -> check bool "a settled success stays successful" true
       (not unknown && boundary <> Failed)
   | [] -> fail "result missing after recovery");
  ask ~sw ~net:env#net ~agent_core_checkpoint:recovered config
  |> Result.map_error Agent_core.Error.to_string |> get;
  match Exact_output_fixture.request_bodies server with
  | [before; after] ->
    if boundary <> Reused_id then
      check (list string) "the first result is unchanged" ["effect-1"] (results before first);
    if unknown then check int "one answer to the uncertain call" 1 (List.length (results before target))
    else (
      let original = In_channel.with_open_bin (original_path root) In_channel.input_all in
      check (list string) "the model reads exactly the results it received before"
        (results original target) (results before target));
    check (list string) "a new ID runs the same arguments" ["effect-3"] (results after fresh);
    check int "only the new request ran" 3 (effect_count root)
  | _ -> fail "expected one new call and a final answer"
;;

let () =
  match Array.to_list Sys.argv with
  | [_; flag; cut; root] when String.equal flag child_flag ->
    (match List.assoc_opt cut cuts with
     | Some boundary -> begin_run boundary root
     | None -> fail "unknown crash boundary")
  | _ -> run "Keeper autonomous tool results"
      [ "restart",
        [ test_case "normal completion keeps both results" `Quick (test_restart Completed)
        ; test_case "an unlinked checkpoint cannot recover the settled result" `Quick
            (test_restart Unlinked)
        ; test_case "hard exit after the second result" `Quick (test_restart Deferred)
        ; test_case "same ID in two rounds" `Quick (test_restart Reused_id)
        ; test_case "a settled tool error" `Quick (test_restart Failed)
        ; test_case "a batch interrupted inside its second effect" `Quick (test_restart In_batch)
        ; test_case "a cancelled second effect keeps the first result without a boot" `Quick
            (test_restart Cancel_batch)
        ; test_case "concurrent readers of one open head install once" `Quick test_two_readers
        ; test_case "missing locator" `Quick (test_restart ~fault:Missing Deferred)
        ; test_case "corrupt locator" `Quick (test_restart ~fault:Broken Deferred)
        ; test_case "a locator with a missing journal" `Quick (test_restart ~fault:Journal_gone Deferred)
        ; test_case "restore the attached image from its settlement" `Quick (test_restart Attachment)
        ; test_case "the restored image cannot be written" `Quick
            (test_restart ~fault:Blob_store_blocked Attachment)
        ] ]
