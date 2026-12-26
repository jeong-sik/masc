(* A planned restart keeps the chat operation that was running (RFC
   restart-resumes-running-chat-operations 4.2, 4.3). A first process runs a
   real Owner and a real Core execution against an HTTP provider fixture and is
   stopped the way the server shutdown hook stops it. A second process image
   (this one) installs the same workspace again and has to finish the
   operation. The provider requests and the tool runs of both processes are
   counted in files of the workspace. An operation cut after its claim and
   before anything was sent is kept as well, after a stop and after a crash. One
   whose official client was entered is not: that client may have run tools
   nobody here can read. An answer whose send to an outside channel began is
   never sent again, and its operation says what is known of its arrival. A turn
   whose Owner command the stop refuses tells nobody that it failed. Assertions
   are on typed states. *)
open Alcotest
open Masc
module Native = Keeper_direct_native_continuation
module Registry = Keeper_owner_registry
module Operation = Keeper_chat_operation
module Store = Keeper_chat_operation_store

(* What the operation's child is doing when it is cut. *)
type point =
  | Nothing_sent
  | Command_refused
  | Client_entered
  | Provider_streams
  | Tool_runs
  | Answer_unused
  | Answer_sent
  | Answer_confirmed

type ending =
  | Server_stop
  | Process_death
  | Operator_interrupt

(* [waiting] requests are submitted behind the running one before the cut. *)
type cut = { point : point; ending : ending; waiting : int }

type phase =
  | First_process of cut
  | Next_process of { waiting : int }

let point_name = function
  | Nothing_sent -> "nothing-sent"
  | Command_refused -> "command-refused"
  | Client_entered -> "client-entered"
  | Provider_streams -> "provider-streams"
  | Tool_runs -> "tool-runs"
  | Answer_unused -> "answer-unused"
  | Answer_sent -> "answer-sent"
  | Answer_confirmed -> "answer-confirmed"

let ending_name = function
  | Server_stop -> "server-stop"
  | Process_death -> "process-death"
  | Operator_interrupt -> "operator-interrupt"

let waiting_counts = [0; 1; 2; 5]
let cuts =
  List.concat_map
    (fun point ->
      List.concat_map
        (fun ending -> List.map (fun waiting -> {point; ending; waiting}) waiting_counts)
        [Server_stop; Process_death; Operator_interrupt])
    [Nothing_sent; Command_refused; Client_entered; Provider_streams; Tool_runs; Answer_unused; Answer_sent; Answer_confirmed]

let cut_name {point; ending; waiting} =
  Printf.sprintf "%s/%s/%d-waiting" (point_name point) (ending_name ending) waiting
let child_flag = "--first-process"
let keeper_name = "server-stop-proof"
let session_id = "server-stop-session"
let model_id = "server-stop-model"
let runtime_id = "server-stop.runtime"
let tool_name = "record_effect"
let tool_call_id = "server-stop-effect"
let goal = "Do the work once."
let client_poll_seconds = 0.02
let told_failure_wait_seconds = 1.
let turn_reaches_transcript_seconds = 0.2
let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
let operation_id =
  Operation.Operation_id.of_string "server-stop-operation" |> require "operation ID"

let waiting_ids count =
  List.init count (fun index ->
    Operation.Operation_id.of_string (Printf.sprintf "server-stop-waiting-%d" index)
    |> require "operation ID")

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

let submitted_source point =
  let thread_id = "keeper:" ^ keeper_name in
  let continuation_channel, surface, channel, channel_user_id, workspace_id = match point with
    | Nothing_sent | Command_refused | Client_entered | Provider_streams | Tool_runs ->
      ( Keeper_continuation_channel.dashboard ~thread_id |> require "continuation channel"
      , Surface_ref.Dashboard {session_id=None}, "", "", None )
    | Answer_unused | Answer_sent | Answer_confirmed ->
      let team_id = "T0TEST" and channel_id = "C0TEST" and user_id = "U0TEST" in
      ( Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some team_id)
          ~channel_id ~thread_ts:None ~user_id |> require "continuation channel"
      , Surface_ref.Slack {team_id=Some team_id; channel_id; channel_name=None; thread_ts=None}
      , "slack", user_id, Some team_id ) in
  Keeper_chat_operation_payload.source_to_json ~submitted_by:"operator" ~thread_id
    ~continuation_channel ~surface ~channel ~channel_user_id ~channel_user_name:""
    ~channel_workspace_id:(Option.value ~default:"" workspace_id)
    ~conversation_id:None ~external_message_id:None ~workspace_id ~extra_mentions:[]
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

let fresh_context operation_id =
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
  | First_process {point=Provider_streams; ending=(Server_stop | Process_death | Operator_interrupt); _} ->
    streams ()
  | First_process
      { point=(Answer_unused | Answer_sent | Answer_confirmed)
      ; ending=(Server_stop | Process_death | Operator_interrupt); _ } ->
    replies final_reply
  | First_process
      { point=(Nothing_sent | Command_refused | Client_entered | Tool_runs)
      ; ending=(Server_stop | Process_death | Operator_interrupt); _ } -> replies tool_reply
  | Next_process _ -> replies final_reply

(* The turn's real walk with an official client that starts and never answers. *)
let ask_silent_codex env ~root ~binding ~reached ~sw =
  let client = Filename.concat root "codex" in
  let started = events root "client" in
  Out_channel.with_open_gen [Open_wronly; Open_creat; Open_excl] 0o700 client (fun channel ->
    Printf.fprintf channel "#!/bin/sh\necho started >> %s\nexec cat > /dev/null\n"
      (Filename.quote started));
  let config_path = Filename.concat root "runtime.toml" in
  Out_channel.with_open_bin config_path (fun channel ->
    Printf.fprintf channel
      "[providers.codex]\nprotocol = \"codex-app-server\"\ncommand = %S\n\n\
       [runtime]\ndefault = \"main\"\n\n\
       [runtime.orders.main]\nsteps = [{ service = \"codex\", model = \"silent\" }]\n\n\
       [runtime.services.codex.models.silent]\nmax-context = 400000\n" client);
  Runtime.init_default ~config_path |> require "runtime config";
  Eio.Fiber.fork ~sw (fun () ->
    let rec wait () =
      if Sys.file_exists started then reached ()
      else (Eio.Time.sleep env#clock client_poll_seconds; wait ()) in
    wait ());
  Masc_test_deps.declare_fixture_keeper ~base_path:root ~sandbox_profile:None keeper_name;
  Eio_context.set_env env;
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock
  @@ fun () ->
  match
    Keeper_turn_driver.run_named
      ~input_source:(Keeper_request_source.Keeper_history {trace_id=session_id})
      ~walk_owner:Keeper_walk_owner.One_shot_walk ~runtime_id:"main" ~keeper_name
      ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
      ~native_binding:binding ~goal ~system_prompt:"Answer the operator." ~tools:[]
      ~agent_core_tools:[] ~initial_messages:[] ~raw_trace:None ~sw ~net:env#net ()
  with
  | Ok _ -> fail "a client that never answers answered"
  | Error error -> fail (Agent_core.Error.to_string error)

(* The server's own turn, which asks the Owner for its turn number first. *)
let run_server_turn env ~root ~reached ~sw (operation : Operation.t) =
  let state = Mcp_server.For_testing.create_state ~base_path:root in
  let config = Mcp_server.workspace_config state in
  let meta = Keeper_meta_store.read_meta config keeper_name |> require "read meta" |> Option.get in
  ignore (Keeper_registry.register_offline ~base_path:root keeper_name meta);
  let input_marker =
    Server_keeper_chat_operation_input.input_marker_of_operation ~base_path:root operation_id
    |> require "input marker" in
  let chat_writer = Keeper_chat_writer.of_route ~keeper_name None in
  let payload =
    Server_keeper_chat_operation_input.operation_payload_of_json
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root) ~keeper_name ~operation_id
      ~input_marker ~chat_writer ~received_at:operation.created_at ~source:operation.source
      ~input:(Option.get operation.input) ()
    |> require "operation payload" in
  let events = Keeper_chat_events.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec read () = match Keeper_chat_events.subscribe_published events with
      | Keeper_chat_events.Closed -> `Stop_daemon
      | Keeper_chat_events.Next _ -> reached (); read () in
    read ());
  match
    Keeper_turn_dispatch_authority.run (fun admission_token ->
      Server_keeper_chat_turn.process_single_turn ~batch_binding:None
        ~user_row_origin:payload.source.user_row_origin
        ~submission:
          { operation_id; admission_token; surface=payload.source.surface
          ; speaker=Server_keeper_chat_request.chat_speaker_of_request ~chat_writer payload.payload
          ; conversation_id=None; external_message_id=None; workspace_id=None; extra_mentions=[]
          ; passive_quote=None; dashboard_sender=None; input_writers=payload.input_writers
          ; input_marker; chat_writer }
        ~state ~clock:env#clock ~thread_id:payload.source.thread_id
        ~continuation_channel:payload.source.continuation_channel ~payload:payload.payload
        ~run_id:"server-stop-run" ~message_id:"server-stop-message" ~agent_name:"operator" ~events)
  with
  | Server_keeper_chat_turn.Failed {kind; detail; _} ->
    Keeper_operation_runner.Operation_failed
      { kind=Server_keeper_chat_turn.chat_operation_failure_kind_of_queued kind; detail
      ; issue=None; outcome_ref=None }
  | Delivered _ | Handed_over _ -> fail "a turn without a model was answered"

(* The connector's part of a turn: the answer's row in the conversation, then a
   channel that keeps what it gets and has no key to know a repeat by. *)
let send_answer ~root ~phase ~reached (operation : Operation.t) =
  let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:1 in
  let operation_id = operation.operation_id in
  let cut_at point = match phase with
    | First_process cut when cut.point = point -> reached (); Eio.Fiber.await_cancel ()
    | First_process _ | Next_process _ -> () in
  cut_at Answer_unused;
  Keeper_chat_store.append_assistant_message_once ~base_dir:root ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Operation
      (Keeper_chat_delivery_identity.Request_id.of_string
         (Operation.Operation_id.to_string operation_id) |> require "request id"))
    ~content:"finished after the restart" ~turn_ref () |> require "answer row" |> ignore;
  Registry.begin_answer_send ~base_path:root ~keeper_name ~operation_id
    ~turn_ref:(Some (Ids.Turn_ref.to_string turn_ref)) |> require "begin the send";
  record root "sent" (Operation.Operation_id.to_string operation_id);
  cut_at Answer_sent;
  Registry.confirm_answer_send ~base_path:root ~keeper_name ~operation_id |> require "confirm the send";
  cut_at Answer_confirmed;
  Keeper_operation_runner.Operation_succeeded {outcome_ref=Ids.Turn_ref.to_string turn_ref}

(* The claimed operation's turn: load what an earlier process left, then run or
   continue the native call. *)
let run_native_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw
    (operation : Operation.t) =
  let binding : Native.binding =
    {base_path=root; keeper_name; operation_id=operation.operation_id;
     execution_digest=operation.execution_digest; session_dir; session_id} in
  (match phase with
   | First_process {point=Nothing_sent; _} -> reached (); Eio.Fiber.await_cancel ()
   | First_process {point=Client_entered; _} ->
     ask_silent_codex env ~root ~binding ~reached ~sw
   | First_process
       { point=(Command_refused | Provider_streams | Tool_runs | Answer_unused | Answer_sent
               | Answer_confirmed); _ }
   | Next_process _ -> ());
  let context, checkpoint, input =
    match Native.load ~binding |> require "load native admission" with
    | Native.No_pending ->
      ( fresh_context operation.operation_id, None
      , Native.New_input {blocks=[Agent_core.Types.Text goal]; metadata=[]} )
    | Native.Resume resumed ->
      Native.restored_context resumed, Some (Native.checkpoint resumed), Native.input resumed
    | Native.Terminal_pending _ -> fail "the claimed operation holds a finished native call" in
  let tool = Agent_core.Tool.create ~name:tool_name ~description:"Record one fixture effect"
      ~parameters:[] (fun _ ->
        record root "tool" tool_name;
        match phase with
        | First_process _ -> reached (); Eio.Fiber.await_cancel ()
        | Next_process _ ->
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
  let on_event event = match phase, event with
    | First_process {point=Provider_streams; _}, Agent_core.Types.ContentBlockDelta {delta=TextDelta _; _} ->
      reached ()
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
  | Ok _ -> send_answer ~root ~phase ~reached operation
  | Error failure ->
    Keeper_operation_runner.Operation_failed
      { kind=Operation.Turn_exception
      ; detail=Agent_core.Error.to_string (Runtime_agent.run_failure_error failure)
      ; issue=None; outcome_ref=None }

let run_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw ~claim =
  let operation : Operation.t = claim () |> require "claim operation" |> Option.get in
  record root "claims" (Operation.Operation_id.to_string operation.operation_id);
  match phase with
  | First_process {point=Command_refused; _} -> run_server_turn env ~root ~reached ~sw operation
  | First_process
      { point=(Nothing_sent | Client_entered | Provider_streams | Tool_runs | Answer_unused
              | Answer_sent | Answer_confirmed); _ }
  | Next_process _ -> run_native_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw operation

let told_failures root =
  Keeper_chat_store.load ~base_dir:root ~keeper_name
  |> List.filter (fun (row : Keeper_chat_store.chat_message) ->
    Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Request_failure)

(* Returns as soon as the reader is told a failure, or after the time a turn
   that tells one needs many times over. *)
let wait_for_told_failure env ~root =
  let rec wait () =
    if told_failures root = [] then (Eio.Time.sleep env#clock client_poll_seconds; wait ()) in
  match Eio.Time.with_timeout env#clock told_failure_wait_seconds (fun () -> wait (); Ok ()) with
  | Ok () | Error `Timeout -> ()

(* Another writer of the Keeper's transcript, until the returned function is
   called. *)
let hold_transcript ~sw ~root =
  let held, tell_held = Unix.pipe ~cloexec:true () in
  let released, release = Unix.pipe ~cloexec:true () in
  let one = Bytes.make 1 '.' in
  Eio.Fiber.fork ~sw (fun () ->
    match
      Fs_compat.reconcile_private_file_durable_locked_result
        (Keeper_chat_store.chat_path ~base_dir:root ~keeper_name)
        (fun _ ->
          ignore (Unix.write tell_held one 0 1 : int);
          ignore (Unix.read released one 0 1 : int);
          Fs_compat.Refuse_update ())
    with
    | Fs_compat.Private_file_succeeded () -> ()
    | Fs_compat.Private_file_succeeded_with_cleanup_failure _ | Fs_compat.Private_file_failed _
    | Fs_compat.Private_file_failed_with_cleanup_failure _ -> fail "the transcript was not held");
  Eio_unix.await_readable held;
  fun () -> ignore (Unix.write release one 0 1 : int)

(* The turn waits for the transcript to store the person's message and the
   Owner for another writer of its store. The stop starts there: the fence is
   up, the turn goes on, and its cancellation waits behind the Owner's write. *)
let stop_while_the_owner_is_busy env ~sw ~root ~owner ~release_transcript stop =
  let exec db sql = check bool sql true (Sqlite3.Rc.is_success (Sqlite3.exec db sql)) in
  let db = Sqlite3.db_open
      (Store.path_for_keeper ~keeper_name
         ~keepers_runtime_dir:(Workspace.keepers_runtime_dir (Workspace.default_config root))) in
  Eio.Time.sleep env#clock turn_reaches_transcript_seconds;
  exec db "BEGIN IMMEDIATE";
  Eio.Fiber.fork ~sw (fun () ->
    Keeper_owner.submit_operation owner
      ~operation_id:(Operation.Operation_id.of_string "server-stop-later" |> require "operation ID")
      ~source:(submitted_source Command_refused) ~input:(submitted_input ())
    |> require "submit the later operation" |> ignore);
  Eio.Fiber.fork ~sw stop;
  release_transcript ();
  wait_for_told_failure env ~root;
  exec db "ROLLBACK";
  ignore (Sqlite3.db_close db : bool)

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
   | Next_process _ -> ()
   | First_process _ ->
     ignore (Workspace.init workspace ~agent_name:(Some "server-stop-test"));
     Masc_test_deps.meta_of_json_fixture (`Assoc [
       "name", `String keeper_name; "trace_id", `String session_id;
       "activation_mode", `String "manual"]) |> require "meta"
     |> Keeper_meta_store.replace_snapshot workspace |> require "persist meta";
     Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 Eio.Path.(env#fs / session_dir));
  let at_cut, resolve_at_cut = Eio.Promise.create () in
  let reached () = ignore (Eio.Promise.try_resolve resolve_at_cut () : bool) in
  let settled = Eio.Stream.create max_int in
  let runner : Keeper_operation_runner.operation_runner =
    { ready=(fun ~keeper_name:_ -> true)
    ; execute=(fun ~sw ~keeper_name:_ ~claim ->
        run_turn env ~root ~session_dir ~provider_cfg ~phase ~reached ~sw ~claim)
    ; on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
        Eio.Stream.add settled execution)
    ; on_interrupted_by_restart=(fun ~keeper_name:_ ~operations:_ -> ())
    ; on_queued_operation_cancelled=(fun ~keeper_name:_ ~operations:_ -> ()) } in
  Registry.install_from_store ~sw ~operation_runner:(Some runner) workspace
  |> require "install Owner" |> ignore;
  Native.complete_restart_settlements ~runtime ~base_path:root
  |> require "complete startup native journal settlement" |> ignore;
  match phase with
  | First_process ({ending; _} as cut) ->
    let owner = Registry.get ~base_path:root ~keeper_name |> require "Owner handle" in
    let release_transcript = match cut.point with
      | Command_refused -> hold_transcript ~sw ~root
      | Nothing_sent | Client_entered | Provider_streams | Tool_runs | Answer_unused | Answer_sent
      | Answer_confirmed -> Fun.id in
    Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
      ~source:(submitted_source cut.point) ~input:(submitted_input ())
    |> require "submit operation" |> ignore;
    within (fun () -> Eio.Promise.await at_cut);
    List.iter (fun operation_id ->
      Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
        ~source:(submitted_source cut.point) ~input:(submitted_input ())
      |> require "submit waiting operation" |> ignore) (waiting_ids cut.waiting);
    (match ending with
     | Server_stop ->
       let stop () =
         within (fun () -> Registry.begin_stopping_all ~base_path:root)
         |> require "stop the inventory" |> List.iter (require "stop the Owner") in
       (match cut.point with
        | Nothing_sent | Client_entered | Provider_streams | Tool_runs | Answer_unused | Answer_sent
        | Answer_confirmed -> stop ()
        | Command_refused ->
          stop_while_the_owner_is_busy env ~sw ~root ~owner ~release_transcript stop)
     | Process_death -> Unix.kill (Unix.getpid ()) Sys.sigkill
     | Operator_interrupt ->
       Keeper_owner.interrupt_turn owner (Keeper_turn_slot.Direct_operation operation_id)
       |> require "interrupt the turn" |> ignore;
       within (fun () -> Eio.Stream.take settled) |> ignore)
  | Next_process {waiting} ->
    let rec finish () =
      let left = List.exists (fun operation_id ->
        match (Registry.exact_operation ~base_path:root ~keeper_name operation_id
               |> require "read operation" |> Option.get).state with
        | Operation.Queued | Operation.Running _ -> true
        | Operation.Succeeded _ | Operation.Failed _ | Operation.Cancelled _ -> false)
        (operation_id :: waiting_ids waiting) in
      if left then
        match within (fun () -> Eio.Stream.take settled) with
        | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail
        | Operation_succeeded _ | Operation_handed_over _ | Operation_deferred -> finish () in
    finish ()

let stored_operation ?(operation_id=operation_id) root =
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
  (* The official client's own folder is made here. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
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
        | `Exited code ->
          check bool "the first process ended on its own" true
            (code = 0 && cut.ending <> Process_death)
        | `Signaled signal ->
          check bool "the first process was killed" true
            (signal = Sys.sigkill && cut.ending = Process_death)));
      let left = stored_operation root in
      let posts_before = List.length (recorded root "posts") in
      run_phase (Next_process {waiting=cut.waiting}) root;
      check_after ~root ~left ~posts_before ~final:(stored_operation root))

let test_stop_while_the_provider_streams () =
  with_cut {point=Provider_streams; ending=Server_stop; waiting=0}
    (fun ~root ~left ~posts_before ~final ->
      check string "the stop leaves the operation running" "running" (state_name left);
      check bool "the stop keeps the input" true (keeps_input left);
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the first process sent one request" 1 posts_before;
      check int "the cut request is sent once more" 2 (List.length (recorded root "posts")))

let test_stop_while_a_tool_runs () =
  with_cut {point=Tool_runs; ending=Server_stop; waiting=0}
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

(* The answer is in the call's journal: it is read there, not asked for again. *)
let test_cut_before_the_answer_is_used ending () =
  with_cut {point=Answer_unused; ending; waiting=0}
    (fun ~root ~left ~posts_before ~final ->
      check string "the cut leaves the operation running" "running" (state_name left);
      check int "the first process sent one request" 1 posts_before;
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the request is not sent again" 1 (List.length (recorded root "posts"));
      check int "the channel gets the answer once" 1 (List.length (recorded root "sent")))

let sent_turn = Ids.Turn_ref.(make ~trace_id:session_id ~absolute_turn:1 |> to_string)
(* The channel may or may not have the message: only its send is known to have
   begun. *)
let test_cut_after_the_answer_was_sent ending () =
  with_cut {point=Answer_sent; ending; waiting=0}
    (fun ~root ~left:_ ~posts_before:_ ~final ->
      (match final.state with
       | Operation.Failed {failure={kind=Delivery_failed; issue=Some Connector_laws.Check_effect; outcome_ref; _}; _} ->
         check (option string) "it names the answer's turn" (Some sent_turn) outcome_ref
       | _ -> fail ("the delivery is not told as unknown: " ^ state_name final));
      check int "the answer stays in the conversation" 1
        (List.length (List.filter (fun (row : Keeper_chat_store.chat_message) ->
           Keeper_chat_store.Role.equal row.role Keeper_chat_store.Role.Assistant)
           (Keeper_chat_store.load ~base_dir:root ~keeper_name)));
      check int "the channel gets the answer once" 1
        (List.length (recorded root "sent")))

let test_cut_after_the_answer_was_confirmed ending () =
  with_cut {point=Answer_confirmed; ending; waiting=0}
    (fun ~root ~left:_ ~posts_before:_ ~final ->
      (match final.state with
       | Operation.Succeeded {outcome_ref; _} -> check string "it names the answer's turn" sent_turn outcome_ref
       | _ -> fail (state_name final));
      check int "the channel gets the answer once" 1 (List.length (recorded root "sent")))

let test_cut_before_the_request ending () =
  with_cut {point=Nothing_sent; ending; waiting=0}
    (fun ~root ~left ~posts_before ~final ->
      check string "the cut leaves the operation running" "running" (state_name left);
      check bool "the cut keeps the input" true (keeps_input left);
      check int "the first process sent nothing" 0 posts_before;
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the request is sent once" 1 (List.length (recorded root "posts")))

(* The person's row stands and no failure is told, so the answer the next
   process gives is the only thing they read. *)
let test_a_refused_command_tells_no_failure () =
  with_cut {point=Command_refused; ending=Server_stop; waiting=0}
    (fun ~root ~left ~posts_before:_ ~final ->
      check int "the reader is told no failure" 0 (List.length (told_failures root));
      check string "the stop leaves the operation running" "running" (state_name left);
      check string "the next process finishes it" "succeeded" (state_name final);
      check int "the request is sent once" 1 (List.length (recorded root "posts")))

(* The store lets one execution of a Keeper run at a time. The cut request and
   the ones behind it each get their turn, in the order they came. *)
let test_requests_waiting_behind_the_cut_one () =
  let operation_name = Operation.Operation_id.to_string in
  List.iter (fun ({point; ending; waiting} as cut) ->
    if waiting > 0 && ending <> Operator_interrupt then
      let label = cut_name cut ^ ": " in
      (* Requests of one person that wait together share a turn, which is claimed
         under the first one's name. A message that was sent has its own. *)
      let run ~turns =
        with_cut cut (fun ~root ~left:_ ~posts_before:_ ~final ->
          check string (label ^ "the cut request is answered") "succeeded" (state_name final);
          List.iter (fun operation_id ->
            check string (label ^ operation_name operation_id ^ " is answered") "succeeded"
              (state_name (stored_operation ~operation_id root))) (waiting_ids waiting);
          check (list string) (label ^ "the turns after the cut") (List.map operation_name turns)
            (List.tl (recorded root "claims"))) in
      match point with
      | Nothing_sent -> run ~turns:[operation_id]
      | Provider_streams | Tool_runs | Answer_unused -> run ~turns:[operation_id; List.hd (waiting_ids waiting)]
      | Command_refused | Client_entered | Answer_sent | Answer_confirmed -> ()) cuts

let test_cut_in_an_official_client ending () =
  with_cut {point=Client_entered; ending; waiting=0}
    (fun ~root ~left:_ ~posts_before:_ ~final ->
      check bool "the client was started" true (recorded root "client" <> []);
      check string "the operation ends as interrupted"
        ("failed: " ^ Operation.failure_kind_to_string Operation.Interrupted_by_restart)
        (state_name final);
      check int "the next process does not answer it" 0 (List.length (recorded root "posts")))

let test_operator_interrupt point () =
  with_cut {point; ending=Operator_interrupt; waiting=0}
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
        ; test_case "while a tool runs" `Quick test_stop_while_a_tool_runs
        ; test_case "before anything was sent" `Quick (test_cut_before_the_request Server_stop)
        ; test_case "before the answer is used" `Quick
            (test_cut_before_the_answer_is_used Server_stop)
        ; test_case "after the answer was sent" `Quick (test_cut_after_the_answer_was_sent Server_stop)
        ; test_case "after the answer was confirmed" `Quick
            (test_cut_after_the_answer_was_confirmed Server_stop)
        ; test_case "while the Owner refuses the turn" `Quick test_a_refused_command_tells_no_failure
        ; test_case "in an official client" `Quick (test_cut_in_an_official_client Server_stop) ]
      ; "waiting requests",
        [ test_case "behind a request a restart cut" `Quick test_requests_waiting_behind_the_cut_one ]
      ; "process death",
        [ test_case "before anything was sent" `Quick (test_cut_before_the_request Process_death)
        ; test_case "before the answer is used" `Quick
            (test_cut_before_the_answer_is_used Process_death)
        ; test_case "after the answer was sent" `Quick (test_cut_after_the_answer_was_sent Process_death)
        ; test_case "after the answer was confirmed" `Quick
            (test_cut_after_the_answer_was_confirmed Process_death)
        ; test_case "in an official client" `Quick (test_cut_in_an_official_client Process_death) ]
      ; "operator interrupt",
        [ test_case "before anything was sent" `Quick (test_operator_interrupt Nothing_sent)
        ; test_case "while the provider streams" `Quick (test_operator_interrupt Provider_streams)
        ; test_case "while a tool runs" `Quick (test_operator_interrupt Tool_runs) ] ]
