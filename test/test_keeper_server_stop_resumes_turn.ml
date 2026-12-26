(* A planned restart keeps the chat operation that was running (RFC
   restart-resumes-running-chat-operations 4.2, 4.3). A first process runs a
   real Owner and a real Core execution against an HTTP provider fixture and is
   stopped the way the server shutdown hook stops it. A second process image
   (this one) installs the same workspace again and has to finish the
   operation. The provider requests and the tool runs of both processes are
   counted in files of the workspace. Assertions are on typed states. *)
open Alcotest
open Masc
module Native = Keeper_direct_native_continuation
module Registry = Keeper_owner_registry
module Operation = Keeper_chat_operation
module Store = Keeper_chat_operation_store

(* What the operation's child is doing when it is cut. *)
type point =
  | Provider_streams
  | Tool_runs

type ending =
  | Server_stop
  | Operator_interrupt

type cut = { point : point; ending : ending }

type phase =
  | First_process of cut
  | Next_process

let point_name = function
  | Provider_streams -> "provider-streams"
  | Tool_runs -> "tool-runs"

let ending_name = function
  | Server_stop -> "server-stop"
  | Operator_interrupt -> "operator-interrupt"

let cuts =
  List.concat_map
    (fun point -> List.map (fun ending -> {point; ending}) [Server_stop; Operator_interrupt])
    [Provider_streams; Tool_runs]

let cut_name {point; ending} = point_name point ^ "/" ^ ending_name ending
let child_flag = "--first-process"
let keeper_name = "server-stop-proof"
let session_id = "server-stop-session"
let model_id = "server-stop-model"
let runtime_id = "server-stop.runtime"
let tool_name = "record_effect"
let tool_call_id = "server-stop-effect"
let goal = "Do the work once."
let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
let operation_id =
  Operation.Operation_id.of_string "server-stop-operation" |> require "operation ID"

let tool_reply =
  {|{"id":"stop-tool","model":"server-stop-model","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"server-stop-effect","type":"function","function":{"name":"record_effect","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
let final_reply =
  {|{"id":"stop-final","model":"server-stop-model","choices":[{"index":0,"message":{"role":"assistant","content":"finished after the restart"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
let first_words =
  "data: {\"id\":\"stop-stream\",\"object\":\"chat.completion.chunk\",\"created\":1,\"model\":\"server-stop-model\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"The first words\"},\"finish_reason\":null}]}\n\n"

let events root name = Filename.concat root (name ^ ".events")
let record root name line =
  Out_channel.with_open_gen [Open_wronly; Open_creat; Open_append; Open_binary] 0o600
    (events root name) (fun channel -> Out_channel.output_string channel (line ^ "\n"))
let recorded root name =
  let path = events root name in
  if Sys.file_exists path
  then In_channel.with_open_bin path In_channel.input_all
       |> String.split_on_char '\n' |> List.filter (fun line -> line <> "")
  else []

let submitted_input () =
  Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
    ~turn_instructions:None ~surface_context:None ~attachments:[]
  |> Operation.canonical_json |> require "canonical input"

let submitted_source () =
  let thread_id = "keeper:" ^ keeper_name in
  Keeper_chat_operation_payload.source_to_json ~submitted_by:"operator" ~thread_id
    ~continuation_channel:
      (Keeper_continuation_channel.dashboard ~thread_id |> require "continuation channel")
    ~surface:(Surface_ref.Dashboard {session_id=None})
    ~channel:"" ~channel_user_id:"" ~channel_user_name:"" ~channel_workspace_id:""
    ~conversation_id:None ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
    ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
  |> require "operation source"

let install_catalog ~sw ~streams =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous);
  Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = %b\n"
    model_id streams
  |> Llm_provider.Model_catalog.of_toml_string ~source:"server-stop-test"
  |> require "model catalog"
  |> fun models ->
  Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models))

let fresh_context () =
  let context = Agent_core.Context.create () in
  Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
    (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation operation_id))
  |> require "direct scope"
  |> Keeper_repetition_scope.save context;
  context

let provider_behavior ~root phase =
  let streams () =
    Exact_output_fixture.Stream_then_stall first_words, true in
  let replies body =
    Exact_output_fixture.Reply_with (fun _ request ->
      record root "requests" request;
      `OK, body), false in
  match phase with
  | First_process {point=Provider_streams; ending=(Server_stop | Operator_interrupt)} -> streams ()
  | First_process {point=Tool_runs; ending=(Server_stop | Operator_interrupt)} -> replies tool_reply
  | Next_process -> replies final_reply

(* The claimed operation's turn: load what an earlier process left, then run or
   continue the native call. *)
let run_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw ~claim =
  let operation : Operation.t = claim () |> require "claim operation" |> Option.get in
  let binding : Native.binding =
    {base_path=root; keeper_name; operation_id;
     execution_digest=operation.execution_digest; session_dir; session_id} in
  let context, checkpoint, input =
    match Native.load ~binding |> require "load native admission" with
    | Native.No_pending ->
      ( fresh_context (), None
      , Native.New_input {blocks=[Agent_core.Types.Text goal]; metadata=[]} )
    | Native.Resume resumed ->
      Native.restored_context resumed, Some (Native.checkpoint resumed), Native.input resumed
    | Native.Terminal_pending _ -> fail "the claimed operation holds a finished native call" in
  let tool = Agent_core.Tool.create ~name:tool_name ~description:"Record one fixture effect"
      ~parameters:[] (fun _ ->
        record root "tool" tool_name;
        match phase with
        | First_process _ -> reached (); Eio.Fiber.await_cancel ()
        | Next_process ->
          Ok {Agent_core.Types.content="recorded"; content_blocks=None; _meta=None}) in
  let config = Runtime_agent.default_config
      ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name ~provider_cfg
      ~system_prompt:"Answer the operator." ~tools:[tool] in
  let agent_ref = ref None in
  let prepared = Native.prepare ~binding ~front:Keeper_turn_history.starts_whole ~runtime_id
      ~config:{config with context=Some context} ~agent_core_checkpoint:checkpoint ~input
      ~agent_ref () |> require "prepare native call" in
  let config = Native.config prepared in
  let checkpoint = Native.prepared_checkpoint prepared in
  let execution_capture = Runtime_agent.execution_capture config in
  let on_event = function
    | Agent_core.Types.ContentBlockDelta {delta=TextDelta _; _} -> reached ()
    | _ -> () in
  let ran = Native.reconcile_after_dispatch binding (fun () ->
    match Native.prepared_input prepared with
    | Native.New_input {blocks; metadata} ->
      Runtime_agent.run_blocks ~sw ~net:env#net ~config ~agent_ref ~on_event
        ?agent_core_checkpoint:checkpoint ~input_metadata:metadata ~execution_capture blocks
    | Native.Continue_from_checkpoint ->
      Runtime_agent.continue_from_checkpoint ~sw ~net:env#net ~config ~agent_ref ~on_event
        ~checkpoint:(Option.get checkpoint) ~execution_capture ()) in
  match ran with
  | Ok _ -> Keeper_operation_runner.Operation_succeeded {outcome_ref="turn-answered"}
  | Error failure ->
    Keeper_operation_runner.Operation_failed
      { kind=Operation.Turn_exception
      ; detail=Agent_core.Error.to_string (Runtime_agent.run_failure_error failure)
      ; issue=None; outcome_ref=None }

let run_phase phase root =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  ignore (Server_startup_state.mark_state_ready ());
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
  |> require "native execution runtime";
  let runtime = Runtime_agent_execution_runtime.get () |> Option.get in
  let within f = Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds f in
  let behavior, streams = provider_behavior ~root phase in
  install_catalog ~sw ~streams;
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      ~on_request_before_reply:(fun () -> record root "posts" "post") behavior in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" () in
  let workspace = Workspace.default_config root in
  let session_dir = Filename.concat (Keeper_fs.session_store_path workspace) session_id in
  (match phase with
   | Next_process -> ()
   | First_process _ ->
     ignore (Workspace.init workspace ~agent_name:(Some "server-stop-test"));
     Masc_test_deps.meta_of_json_fixture (`Assoc [
       "name", `String keeper_name; "trace_id", `String session_id;
       "activation_mode", `String "manual"]) |> require "meta"
     |> Keeper_meta_store.replace_snapshot workspace |> require "persist meta";
     Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 Eio.Path.(env#fs / session_dir));
  let at_cut, resolve_at_cut = Eio.Promise.create () in
  let reached () = ignore (Eio.Promise.try_resolve resolve_at_cut () : bool) in
  let settled, resolve_settled = Eio.Promise.create () in
  let runner : Keeper_operation_runner.operation_runner =
    { ready=(fun ~keeper_name:_ -> true)
    ; execute=(fun ~sw ~keeper_name:_ ~claim ->
        run_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw ~claim)
    ; on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
        Eio.Promise.resolve resolve_settled execution)
    ; on_interrupted_by_restart=(fun ~keeper_name:_ ~operations:_ -> ())
    ; on_queued_operation_cancelled=(fun ~keeper_name:_ ~operations:_ -> ()) } in
  Registry.install_from_store ~sw ~operation_runner:(Some runner) workspace
  |> require "install Owner" |> ignore;
  Native.complete_restart_settlements ~runtime ~base_path:root
  |> require "complete startup native journal settlement" |> ignore;
  match phase with
  | First_process {ending; _} ->
    let owner = Registry.get ~base_path:root ~keeper_name |> require "Owner handle" in
    Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
      ~source:(submitted_source ()) ~input:(submitted_input ())
    |> require "submit operation" |> ignore;
    within (fun () -> Eio.Promise.await at_cut);
    (match ending with
     | Server_stop ->
       within (fun () -> Registry.begin_stopping_all ~base_path:root)
       |> require "stop the inventory" |> List.iter (require "stop the Owner")
     | Operator_interrupt ->
       Keeper_owner.interrupt_turn owner (Keeper_turn_slot.Direct_operation operation_id)
       |> require "interrupt the turn" |> ignore;
       within (fun () -> Eio.Promise.await settled) |> ignore)
  | Next_process ->
    (match (Registry.exact_operation ~base_path:root ~keeper_name operation_id
            |> require "read operation" |> Option.get).state with
     | Operation.Queued | Operation.Running _ ->
       (match within (fun () -> Eio.Promise.await settled) with
        | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail
        | Operation_succeeded _ | Operation_handed_over _ | Operation_deferred -> ())
     | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> ())

let stored_operation root =
  let store = Store.open_existing
      ~path:(Store.path_for_keeper
               ~keepers_runtime_dir:(Workspace.keepers_runtime_dir (Workspace.default_config root))
               ~keeper_name)
    |> require "open the operation store" in
  Fun.protect ~finally:(fun () -> Store.close store |> require "close the operation store")
    (fun () -> Store.get store operation_id |> require "read operation" |> Option.get)

let state_name (operation : Operation.t) =
  match operation.state with
  | Operation.Queued -> "queued"
  | Operation.Running _ -> "running"
  | Operation.Succeeded _ -> "succeeded"
  | Operation.Failed {failure; _} -> "failed: " ^ Operation.failure_kind_to_string failure.kind
  | Operation.Cancelled _ -> "cancelled"

let keeps_input (operation : Operation.t) = operation.input = Some (submitted_input ())

(* The results the provider got for the cut tool call, over all requests of the
   second process. *)
let tool_results_sent root =
  recorded root "requests"
  |> List.concat_map (fun request ->
    Yojson.Safe.Util.(Yojson.Safe.from_string request |> member "messages" |> to_list))
  |> List.filter (fun message ->
    Yojson.Safe.Util.member "tool_call_id" message = `String tool_call_id)

let with_cut cut check_after =
  let root = Filename.temp_dir "keeper-server-stop-" "" in
  Fun.protect
    ~finally:(fun () ->
      Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
    (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let process = Eio.Process.spawn ~sw env#process_mgr
            [Sys.executable_name; child_flag; cut_name cut; root] in
        match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
                (fun () -> Eio.Process.await process) with
        | `Exited code -> check int "the first process ended on its own" 0 code
        | `Signaled signal -> failf "the first process died from signal %d" signal));
      let left = stored_operation root in
      let posts_before = List.length (recorded root "posts") in
      run_phase Next_process root;
      check_after ~root ~left ~posts_before ~final:(stored_operation root))

let test_stop_while_the_provider_streams () =
  with_cut {point=Provider_streams; ending=Server_stop}
    (fun ~root ~left ~posts_before ~final ->
      check string "the stop leaves the operation running" "running" (state_name left);
      check bool "the stop keeps the input" true (keeps_input left);
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the first process sent one request" 1 posts_before;
      check int "the cut request is sent once more" 2 (List.length (recorded root "posts")))

let test_stop_while_a_tool_runs () =
  with_cut {point=Tool_runs; ending=Server_stop}
    (fun ~root ~left ~posts_before ~final ->
      check string "the stop leaves the operation running" "running" (state_name left);
      check bool "the stop keeps the input" true (keeps_input left);
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the first process sent one request" 1 posts_before;
      check int "the next process sends only the request after the tool" 2
        (List.length (recorded root "posts"));
      check int "the cut tool is not run again" 1 (List.length (recorded root "tool"));
      check int "the model gets one result for the cut call" 1
        (List.length (tool_results_sent root)))

let test_operator_interrupt point () =
  with_cut {point; ending=Operator_interrupt}
    (fun ~root ~left ~posts_before ~final ->
      let cancelled = "failed: " ^ Operation.failure_kind_to_string Operation.Turn_cancelled in
      check string "the interrupt ends the operation" cancelled (state_name left);
      check string "the next process leaves it ended" cancelled (state_name final);
      check int "the next process sends no request" posts_before
        (List.length (recorded root "posts")))

let () = match Array.to_list Sys.argv with
  | [_; flag; name; root] when String.equal flag child_flag ->
    (match List.find_opt (fun cut -> String.equal name (cut_name cut)) cuts with
     | Some cut -> run_phase (First_process cut) root
     | None -> invalid_arg name)
  | _ -> run "a server stop keeps the running chat operation"
      [ "server stop",
        [ test_case "while the provider streams" `Quick test_stop_while_the_provider_streams
        ; test_case "while a tool runs" `Quick test_stop_while_a_tool_runs ]
      ; "operator interrupt",
        [ test_case "while the provider streams" `Quick (test_operator_interrupt Provider_streams)
        ; test_case "while a tool runs" `Quick (test_operator_interrupt Tool_runs) ] ]
