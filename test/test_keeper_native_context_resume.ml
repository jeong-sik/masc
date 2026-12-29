(* Stop with a real Active native receipt, then resume through Owner and the
   adapter. Tools/hooks capture the shared context before Native.prepare, as
   Keeper_run_tools_setup does. Their new state must reach Core's checkpoints. *)
open Alcotest
open Masc
module Native = Keeper_direct_native_continuation
module Registry = Keeper_owner_registry

let keeper_name = "native-context-proof"
let session_id = "native-context-session"
let model_id = "native-context-model"
let runtime_id = "native-context.runtime"
let goal = "Update the shared context."
let crash_exit = 87
let require label = function Ok value -> value | Error _ -> fail (label ^ " failed")
let operation_id = Keeper_chat_operation.Operation_id.of_string "native-context-operation"
  |> require "operation ID"

(* Three closed turns. A turn that reads the end of them holds the last one,
   from message 4 on. *)
let closed_history = Closed_turns_fixture.exchanges ~session_id 3
let tail_first_message = 4

let read_history_end ~session_dir =
  Closed_turns_fixture.save ~keeper_name ~session_dir ~session_id closed_history [2; 4; 6];
  match Keeper_turn_history.load ~keeper_name ~session_dir ~session_id ~from:tail_first_message with
  | Ok (Keeper_turn_history.Tail _ as history) ->
    check int "the turn holds its history from the last closed turn on" tail_first_message
      (Keeper_turn_history.first_message history);
    history
  | Ok (Keeper_turn_history.Full _) -> fail "the turn read its whole history"
  | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)

let texts messages = List.map (fun (message : Agent_core.Types.message) ->
  Llm_provider.Types.text_of_content message.content) messages

let tool_reply =
  {|{"id":"context-tool","model":"native-context-model","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"context-call","type":"function","function":{"name":"update_context","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
let final_reply =
  {|{"id":"context-final","model":"native-context-model","choices":[{"index":0,"message":{"role":"assistant","content":"context saved"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}

(* Where the restarted call's history is read back to, and the first message it
   then holds. [repacked] stores the call's checkpoint again as one open turn
   before the restart reads it. *)
type reads =
  { from : int
  ; first_message : int
  ; repacked : bool
  }

let reads_whole = { from = 0; first_message = 0; repacked = false }

(* A head can close other turns over the same messages: its content and so its
   reference stay. Retained while the session has no canonical to follow, the
   call's checkpoint has no closed turn to read back to, and its seed has. *)
let repack_call_checkpoint ~root ~session_dir =
  let module Store = Keeper_checkpoint_store in
  let reference =
    match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
          |> require "read the cut call" with
    | Keeper_native_call.Active call -> call.checkpoint
    | Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _ ->
      fail "the restart lost its Active call" in
  let snapshot = Store.load_retained_exact_snapshot ~session_dir ~reference
    |> require "read the call's checkpoint" in
  let canonical = Store.agent_core_checkpoint_path ~session_dir ~session_id in
  let aside = canonical ^ ".aside" in
  Unix.rename canonical aside;
  let retained =
    Fun.protect ~finally:(fun () -> Unix.rename aside canonical) (fun () ->
      Store.retain_exact_snapshot ~session_dir snapshot
      |> Store.require_confirmed_installation |> require "retain it as one open turn") in
  check bool "the same content keeps its reference" true
    (Keeper_checkpoint_ref.equal reference retained);
  let tail = Store.load_retained_tail ~session_dir ~reference ~from:tail_first_message
    |> require "read its end" in
  check int "it has no closed turn to read back to" 0 tail.base.base_messages

let run_phase ?(reads = reads_whole) ~child root =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> require "native execution runtime";
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous_catalog);
  let catalog = Printf.sprintf
      "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n" model_id in
  Llm_provider.Model_catalog.of_toml_string ~source:"native-context-test" catalog
    |> require "model catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  let provider_calls = ref 0 and tool_calls = ref 0 and hook_calls = ref 0 in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun _ _ ->
        incr provider_calls;
        `OK, if child then tool_reply else final_reply)) in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" () in
  let workspace = Workspace.default_config root in
  (* Where production keeps the session (keeper_turn.ml). Restart settlement
     reads the call's journal under this root; a session kept anywhere else
     looks to it like a journal it cannot read. *)
  let session_dir = Filename.concat (Keeper_fs.session_store_path workspace) session_id in
  if child then (
    ignore (Workspace.init workspace ~agent_name:(Some "native-context-test"));
    let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
      "name", `String keeper_name; "trace_id", `String session_id;
      "activation_mode", `String "manual"]) |> require "meta" in
    Keeper_meta_store.replace_snapshot workspace meta |> require "persist meta";
    Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 Eio.Path.(env#fs / session_dir));
  let settled, resolve_settled = Eio.Promise.create () in
  let execute ~sw:turn_sw ~keeper_name:_ ~claim =
    let operation : Keeper_chat_operation.t =
      claim () |> require "claim original operation" |> Option.get in
    check bool "original operation resumes" true
      (Keeper_chat_operation.Operation_id.equal operation_id operation.operation_id);
    let binding : Native.binding =
      {base_path=root; keeper_name; operation_id;
       execution_digest=operation.execution_digest; session_dir; session_id} in
    if reads.repacked then repack_call_checkpoint ~root ~session_dir;
    let admission = Native.load ~binding ~from:(fun () -> reads.from)
      |> require "load native admission" in
    let context, history, input = match child, admission with
      | true, Native.No_pending ->
        let context = Agent_core.Context.create () in
        let scope = Keeper_execution_scope_id.direct_operation operation_id in
        let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
            (Keeper_repetition_snapshot.Fresh scope) |> require "direct scope" in
        Keeper_repetition_scope.save context frame;
        Agent_core.Context.set context "before-restart" (`String "retained");
        context, read_history_end ~session_dir,
        Native.New_input {blocks=[Agent_core.Types.Text goal]; metadata=[]}
      | false, Native.Resume resumed ->
        (* The production restore point precedes all closures below. *)
        let history = Native.history resumed in
        check int "the restarted call reads its history back to a closed turn" reads.first_message
          (Keeper_turn_history.first_message history);
        check (list string) "it holds what its turn held from there on, and its input"
          (texts (List.drop reads.first_message closed_history) @ [goal])
          (texts (Native.initial_messages resumed)
           @ (match Native.input resumed with
              | Native.New_input {blocks; metadata=_} -> [Llm_provider.Types.text_of_content blocks]
              | Native.Continue_from_checkpoint -> fail "the call began with an input"));
        Native.restored_context resumed, history, Native.input resumed
      | true, (Native.Resume _ | Native.Effect_unknown)
      | false, (Native.No_pending | Native.Effect_unknown) ->
        fail "expected a fresh child scope and an Active parent continuation" in
    check bool "checkpoint entries restored before tool setup" true
      (Agent_core.Context.get context "before-restart" = Some (`String "retained"));
    Agent_core.Context.set context "setup-receipt"
      (`String (if child then "child-setup" else "restored-before-hooks"));
    let tool = Agent_core.Tool.create ~name:"update_context"
        ~description:"Update captured shared state" ~parameters:[] (fun _ ->
          if child then fail "child reached the tool before its crash boundary";
          incr tool_calls;
          Agent_core.Context.set context "tool-receipt" (`String "resumed-tool");
          Ok {Agent_core.Types.content="context updated"; content_blocks=None; _meta=None}) in
    let hooks = {Agent_core.Hooks.empty with post_tool_use=Some (fun _ ->
      incr hook_calls;
      Agent_core.Context.set context "hook-receipt" (`String "resumed-hook");
      Agent_core.Hooks.Continue)} in
    let context_injector ~tool_name:_ ~input:_ ~output:_ =
      check bool "injector sees the resumed tool mutation" true
        (Agent_core.Context.get context "tool-receipt" = Some (`String "resumed-tool"));
      Some {Agent_core.Hooks.context_updates=["injected-receipt", `String "resumed-injector"];
            extra_messages=[]} in
    let checkpoint_sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
      if child && snapshot.stage = Agent_core.Agent.After_assistant_collected
      then Unix._exit crash_exit else Ok () in
    let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name ~provider_cfg
        ~system_prompt:"Persist the shared context." ~tools:[tool] in
    let config = {config with context=Some context; hooks=Some hooks;
      context_injector=Some context_injector; checkpoint_sink=Some checkpoint_sink} in
    let agent_ref = ref None in
    let prepared = Native.prepare ~binding ~front:(Keeper_turn_history.front ~session_dir history)
        ~runtime_id ~config ~agent_core_checkpoint:(Some (Keeper_turn_history.checkpoint history))
        ~input ~agent_ref () |> require "prepare native call" in
    let config = Native.config prepared in
    let checkpoint = Native.prepared_checkpoint prepared in
    let result = match Native.prepared_input prepared with
      | Native.New_input {blocks; metadata} ->
        Runtime_agent.run_blocks ~sw:turn_sw ~net:env#net ~config ~agent_ref
          ?agent_core_checkpoint:checkpoint ~input_metadata:metadata
          ~execution_capture:(Runtime_agent.execution_capture config) blocks
      | Native.Continue_from_checkpoint ->
        Runtime_agent.continue_from_checkpoint ~sw:turn_sw ~net:env#net ~config ~agent_ref
          ~checkpoint:(Option.get checkpoint) ~execution_capture:(Runtime_agent.execution_capture config) () in
    let result = Result.map_error Runtime_agent.run_failure_error result in
    let result = match result with
      | Ok result -> result
      | Error error -> fail (Agent_core.Error.to_string error) in
    check string "resumed provider completes" "context saved"
      (Llm_provider.Types.text_of_content result.response.content);
    let call = match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
        |> require "read terminal native call" with
      | Keeper_native_call.Terminal_unacknowledged (call,
          {Agent_core.Agent.outcome=Terminal_succeeded; recovery=Retire}) -> call
      | Keeper_native_call.No_native_call | Keeper_native_call.Active _
      | Keeper_native_call.Terminal_unacknowledged (_,
          {Agent_core.Agent.outcome=(Terminal_failed | Terminal_cancelled); _})
      | Keeper_native_call.Terminal_unacknowledged (_,
          {Agent_core.Agent.outcome=Terminal_succeeded;
           recovery=Operator_repair_required Effect_outcome_unknown}) ->
        fail "native call did not durably finish" in
    let retained = Keeper_checkpoint_store.load_retained_exact_snapshot
        ~session_dir ~reference:call.checkpoint |> require "retained final checkpoint"
      |> Keeper_checkpoint_store.exact_snapshot_checkpoint in
    check (list string) "the retained checkpoint is the whole history, whatever the call read"
      (texts closed_history @ [goal])
      (texts (List.take (List.length closed_history + 1) retained.messages));
    List.iter (fun (key, value) ->
      check bool (key ^ " persists in the retained native checkpoint") true
        (Agent_core.Context.get retained.context key = Some (`String value)))
      ["before-restart", "retained"; "setup-receipt", "restored-before-hooks";
       "tool-receipt", "resumed-tool"; "hook-receipt", "resumed-hook";
       "injected-receipt", "resumed-injector"];
    check bool "Core injector updates reach the tool-owned shared object" true
      (Agent_core.Context.get context "injected-receipt" = Some (`String "resumed-injector"));
    Keeper_operation_runner.Operation_succeeded {outcome_ref="shared-context-checkpointed"}
  in
  let runner : Keeper_operation_runner.operation_runner =
    {ready=(fun ~keeper_name:_ -> true); execute;
     on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
       Eio.Promise.resolve resolve_settled execution); on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
  Registry.install_from_store ~sw ~operation_runner:(Some runner)
    workspace |> require "install Owner" |> ignore;
  Keeper_direct_native_continuation.complete_restart_settlements
    ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path:root
    |> require "complete startup native journal settlement" |> ignore;
  if child then (
    let input = Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
        ~turn_instructions:None ~surface_context:None ~attachments:[]
      |> Keeper_chat_operation.canonical_json |> require "canonical input" in
    let continuation_channel =
      Keeper_continuation_channel.keeper ~keeper_name |> require "continuation channel" in
    let source = Keeper_chat_operation_payload.source_to_json
        ~submitted_by:"fixture" ~thread_id:("keeper:" ^ keeper_name) ~continuation_channel
        ~surface:Surface_ref.Agent ~channel:"agent" ~channel_user_id:""
        ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
        ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
        ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
      |> require "encode operation source" in
    Registry.submit_operation ~base_path:root ~keeper_name ~operation_id ~source ~input
    |> require "submit operation" |> ignore);
  (match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Promise.await settled) with
   | Keeper_operation_runner.Operation_succeeded _ when not child -> ()
   | Keeper_operation_runner.Operation_failed {detail; _} -> fail detail
   | Keeper_operation_runner.Operation_succeeded _ | Keeper_operation_runner.Operation_handed_over _
   | Keeper_operation_runner.Operation_deferred ->
     fail "native context continuation did not complete");
  check int "the resumed tool executes once" 1 !tool_calls;
  check int "the resumed observer executes once" 1 !hook_calls;
  check int "only the final provider request follows replay" 1 !provider_calls;
  check bool "Owner acknowledges the completed native call" true
    (Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
     |> require "read Owner acceptance"
     |> Keeper_native_call.equal_state Keeper_native_call.No_native_call)

let test_active_context_restart reads () =
  let root = Filename.temp_dir "keeper-native-context-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
    (fun () ->
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        let process = Eio.Process.spawn ~sw env#process_mgr
            [Sys.executable_name; "--native-context-child"; root] in
        match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
            (fun () -> Eio.Process.await process) with
        | `Exited code -> check int "interrupted with Active receipt before tool execution" crash_exit code
        | `Signaled signal -> failf "child died from signal %d" signal));
      run_phase ~reads ~child:false root)

let test_native_input_checkpoint_order ?(fail_before_canonical=false) ~uncertain_consume () =
  let root = Filename.temp_dir "keeper-native-input-" "" in
  Fun.protect ~finally:(fun () ->
    Eio_main.run (fun env -> Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root)))
  @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
  |> require "native execution runtime";
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous_catalog);
  let catalog = Printf.sprintf
      "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n" model_id in
  Llm_provider.Model_catalog.of_toml_string ~source:"native-input-test" catalog
  |> require "model catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  let workspace = Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "native-input-test"));
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
    "name", `String keeper_name; "trace_id", `String session_id;
    "activation_mode", `String "manual"]) |> require "meta" in
  Keeper_meta_store.replace_snapshot workspace meta |> require "persist meta";
  let session_dir = Filename.concat root session_id in
  Unix.mkdir session_dir 0o700;
  let settled, resolve_settled = Eio.Promise.create () in
  let provider_calls = ref 0 in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun _ _ -> incr provider_calls; `OK, final_reply)) in
  let provider_cfg = Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" () in
  let execute ~sw:turn_sw ~keeper_name:_ ~claim =
    let operation : Keeper_chat_operation.t = claim () |> require "claim operation" |> Option.get in
    let binding : Native.binding = {base_path=root;keeper_name;operation_id;
      execution_digest=operation.execution_digest;session_dir;session_id} in
    let context = Agent_core.Context.create () in
    let scope = Keeper_execution_scope_id.direct_operation operation_id in
    let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
        (Keeper_repetition_snapshot.Fresh scope) |> require "direct scope" in
    Keeper_repetition_scope.save context frame;
    let resume = ref false in
    let request : Agent_core.Hooks.elicitation_request =
      {question="Which environment?";schema=None;timeout_s=None} in
    let hooks = {Agent_core.Hooks.empty with before_turn=Some (fun _ ->
      if !resume then Agent_core.Hooks.Continue else Agent_core.Hooks.ElicitInput request)} in
    let sink (snapshot : Agent_core.Agent.checkpoint_snapshot) =
      if !resume && fail_before_canonical then Error "canonical write refused before installation" else
      let saved = Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
          ~history_retained:0 ~session_dir snapshot.checkpoint in
      match saved with
      | Error detail -> Error detail
      | Ok (Keeper_checkpoint_store.Stale_noop _) -> Error "fixture source changed"
      | Ok (Keeper_checkpoint_store.Saved _) ->
        if !resume then Error "canonical write committed; acknowledgement uncertain" else Ok () in
    let config = Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name ~provider_cfg
        ~system_prompt:"Ask before proceeding." ~tools:[] in
    let config = {config with context=Some context;hooks=Some hooks;checkpoint_sink=Some sink;
      session_id=Some session_id} in
    let dispatch checkpoint blocks =
      let agent_ref = ref None in
      let prepared = Native.prepare ~binding ~front:Keeper_turn_history.starts_whole ~runtime_id ~config
          ~agent_core_checkpoint:checkpoint ~input:(Native.New_input {blocks;metadata=[]})
          ~agent_ref () |> (function Ok prepared -> prepared
            | Error detail -> failf "prepare owned input call failed: %s" detail) in
      Runtime_agent.run_blocks ~sw:turn_sw ~net:env#net ~config:(Native.config prepared)
        ~agent_ref ?agent_core_checkpoint:(Native.prepared_checkpoint prepared)
        ~execution_capture:(Runtime_agent.execution_capture (Native.config prepared)) blocks
      |> Result.map_error Runtime_agent.run_failure_error in
    let first = dispatch None [Agent_core.Types.Text goal] |> require "first input pause" in
    let checkpoint = Option.get first.checkpoint in
    let pending = Option.get checkpoint.pending_input in
    check bool "first BeforeTurn pause preserves its typed request" true
      (match first.stop_reason with
       | Runtime_agent.InputRequired {request;_} -> request.request_id = pending.request.request_id
       | Completed _ | Yielded_to_durable_stimulus _ | Rolled_over _ -> false);
    let retained_pending () =
      let call = match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
          |> require "read native terminal" with
        | Keeper_native_call.Terminal_unacknowledged (call, _) -> call
        | No_native_call | Active _ -> fail "native input call omitted its terminal receipt" in
      Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference:call.checkpoint
      |> require "read retained input checkpoint" |> Keeper_checkpoint_store.exact_snapshot_checkpoint in
    check bool "terminal retains newly installed input rather than its seed" true
      ((retained_pending ()).pending_input = Some pending);
    if uncertain_consume then (
      resume := true;
      check bool "uncertain consumed write is a failure" true
        (Result.is_error (dispatch (Some checkpoint) [Agent_core.Types.Text "continue"]));
      check bool "terminal cannot resurrect the old pending request" true
        ((retained_pending ()).pending_input = None));
    let input_owner = Registry.input_checkpoint ~base_path:root ~keeper_name ~trace_id:meta.runtime.trace_id
        |> require "read durable input owner" |> (function
          | Keeper_chat_operation_store.Input_observed reference -> reference
          | Input_unobserved | Prior_input_unavailable -> fail "input owner was not observed") in
    let input_snapshot = Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference:input_owner
        |> (function Ok snapshot -> snapshot | Error _ -> fail "input owner artifact unavailable") in
    let owned_input = Keeper_checkpoint_store.exact_snapshot_checkpoint input_snapshot in
    check bool "durable input owner agrees with native receipt" true
      (owned_input.pending_input = (retained_pending ()).pending_input);
    if uncertain_consume then (
      let stale = Native.prepare ~binding ~front:Keeper_turn_history.starts_whole ~runtime_id ~config
          ~agent_core_checkpoint:(Some checkpoint)
          ~input:(Native.New_input {blocks=[Agent_core.Types.Text "stale retry"];metadata=[]})
          ~agent_ref:(ref None) () in
      check bool "stale original wait cannot dispatch after consumed owner" true (Result.is_error stale));
    let canonical = Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id
        |> require "read canonical input checkpoint" in
    if fail_before_canonical then
      check bool "canonical remains stale while durable input owner records consumption" true
        (canonical.pending_input <> owned_input.pending_input)
    else check bool "canonical and retained input observations agree" true
      (canonical.pending_input = owned_input.pending_input);
    check int "no provider dispatch is needed for either input boundary" 0 !provider_calls;
    Keeper_operation_runner.Operation_succeeded {outcome_ref="input-checkpoint-observed"} in
  let runner : Keeper_operation_runner.operation_runner =
    {ready=(fun ~keeper_name:_ -> true);execute;
     on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
       Eio.Promise.resolve resolve_settled execution); on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
  Registry.install_from_store ~sw ~operation_runner:(Some runner)
    workspace |> require "install Owner" |> ignore;
  Keeper_direct_native_continuation.complete_restart_settlements
    ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path:root
    |> require "complete startup native journal settlement" |> ignore;
  let input = Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Keeper_chat_operation.canonical_json |> require "canonical input" in
  Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
    ~source:(`Assoc ["kind", `String "fixture"]) ~input |> require "submit operation" |> ignore;
  match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Promise.await settled) with
  | Keeper_operation_runner.Operation_succeeded _ -> ()
  | Keeper_operation_runner.Operation_failed {detail;_} -> fail detail
  | Keeper_operation_runner.Operation_handed_over _ | Keeper_operation_runner.Operation_deferred ->
    fail "input checkpoint observation deferred"

(* What the turn holds when it starts: no history, or the end of one. *)
type turn_start = No_history | History_end

(* A direct operation the Owner claimed, and what its turn holds. *)
type claimed =
  { turn_sw : Eio.Switch.t
  ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  ; root : string
  ; trace_id : Keeper_id.Trace_id.t
  ; operation : Keeper_chat_operation.t
  ; binding : Native.binding
  ; before : Agent_core.Types.message list
  ; front : Keeper_turn_history.front
  ; agent_core_checkpoint : Agent_core.Checkpoint.t option
  ; provider_cfg : Llm_provider.Provider_config.t
  ; context : Agent_core.Context.t
  }

let with_claimed_operation turn_start ~reply body =
  let root=Filename.temp_dir "keeper-native-cut-" "" in
  Fun.protect ~finally:(fun () -> Eio_main.run (fun env ->
    Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Server_startup_state.mark_state_ready ();
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> require "native runtime";
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () -> Llm_provider.Catalog_snapshot.publish previous_catalog);
  let catalog=Printf.sprintf
      "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 8192\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = false\n" model_id in
  Llm_provider.Model_catalog.of_toml_string ~source:"native-cut-test" catalog
    |> require "model catalog" |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models)));
  let workspace=Workspace.default_config root in
  ignore (Workspace.init workspace ~agent_name:(Some "native-cut-test"));
  let meta=Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper_name;
      "trace_id",`String session_id;"activation_mode",`String "manual"]) |> require "meta" in
  Keeper_meta_store.replace_snapshot workspace meta |> require "persist meta";
  let session_dir=Filename.concat (Keeper_fs.session_store_path workspace) session_id in
  Fs_compat.mkdir_p session_dir;
  let before, front, agent_core_checkpoint = match turn_start with
    | No_history -> [], Keeper_turn_history.starts_whole, None
    | History_end ->
      let history = read_history_end ~session_dir in
      closed_history, Keeper_turn_history.front ~session_dir history,
      Some (Keeper_turn_history.checkpoint history) in
  let server=Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with reply) in
  let provider_cfg=Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat
      ~provider_id:"fixture" ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions" () in
  let settled,resolve_settled=Eio.Promise.create () in
  let execute ~sw:turn_sw ~keeper_name:_ ~claim =
    let operation:Keeper_chat_operation.t=claim () |> require "claim" |> Option.get in
    let binding:Native.binding={base_path=root;keeper_name;operation_id;session_id;session_dir;
                               execution_digest=operation.execution_digest} in
    let context=Agent_core.Context.create () in
    let frame=Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
        (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation operation_id))
      |> require "scope" in
    Keeper_repetition_scope.save context frame;
    body {turn_sw; net=env#net; root; trace_id=meta.runtime.trace_id; operation; binding;
      before; front; agent_core_checkpoint; provider_cfg; context};
    Keeper_operation_runner.Operation_succeeded {outcome_ref="native-calls-verified"} in
  let runner:Keeper_operation_runner.operation_runner={ready=(fun ~keeper_name:_ -> true);execute;
    on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution ->
      Eio.Promise.resolve resolve_settled execution); on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())} in
  Registry.install_from_store ~sw ~operation_runner:(Some runner) workspace
    |> require "install Owner" |> ignore;
  Keeper_direct_native_continuation.complete_restart_settlements
    ~runtime:(Runtime_agent_execution_runtime.get () |> Option.get) ~base_path:root
    |> require "complete startup native journal settlement" |> ignore;
  let input=Keeper_chat_operation_payload.input_to_json ~message:goal ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Keeper_chat_operation.canonical_json |> require "input" in
  Registry.submit_operation ~base_path:root ~keeper_name ~operation_id
    ~source:(`Assoc ["kind",`String "fixture"]) ~input |> require "submit" |> ignore;
  match Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
      (fun () -> Eio.Promise.await settled) with
  | Keeper_operation_runner.Operation_succeeded _ -> ()
  | Operation_failed {detail;_} -> fail detail
  | Operation_handed_over _ | Operation_deferred -> fail "cut dispatch deferred"

let test_retired_input_history_cut turn_start () =
  let provider_calls=ref 0 in
  with_claimed_operation turn_start ~reply:(fun _ _ -> incr provider_calls; `OK,final_reply)
  @@ fun {turn_sw; net; root; trace_id; operation; binding; before; front; agent_core_checkpoint;
          provider_cfg; context} ->
  let {Native.session_dir; _}=binding in
  let publish_input=ref true in
  let sink (snapshot:Agent_core.Agent.checkpoint_snapshot)=
    if !publish_input && snapshot.stage=Agent_core.Agent.After_assistant_collected then (
      let checkpoint={snapshot.checkpoint with Agent_core.Checkpoint.session_id=session_id} in
      let call=match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
          |> require "active native call" with
        | Keeper_native_call.Active call -> call
        | No_native_call | Terminal_unacknowledged _ -> fail "publication requires Active call" in
      let history = Keeper_turn_history.on_front front checkpoint in
      let producer=Keeper_input_checkpoint_producer.prepare ~base_path:root ~keeper_name
          ~session_dir ~trace_id ~source:(Some history)
        |> require "input producer" in
      Keeper_input_checkpoint_producer.publish_direct producer ~operation_id
        ~execution_digest:operation.execution_digest ~call_id:call.call_id ~observed:call.checkpoint history
        |> require "publish observed input history" |> ignore);
    Ok () in
  let config=Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ()) ~name:keeper_name ~provider_cfg
      ~system_prompt:"Complete the response." ~tools:[] in
  let config={config with context=Some context;session_id=Some session_id;checkpoint_sink=Some sink} in
  let agent_ref=ref None in
  let prepared=Native.prepare ~binding ~front ~runtime_id ~config ~agent_core_checkpoint
      ~input:(Native.New_input {blocks=[Agent_core.Types.Text goal];metadata=[]}) ~agent_ref ()
    |> require "first native preparation" in
  Runtime_agent.run_blocks ~sw:turn_sw ~net ~config:(Native.config prepared)
    ~agent_ref ?agent_core_checkpoint:(Native.prepared_checkpoint prepared)
    ~execution_capture:(Runtime_agent.execution_capture (Native.config prepared)) [Agent_core.Types.Text goal]
    |> Result.map_error Runtime_agent.run_failure_error |> require "first provider dispatch" |> ignore;
  publish_input:=false;
  let previous=match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id
      |> require "retired native state" with
    | Keeper_native_call.Terminal_unacknowledged (call,{Agent_core.Agent.recovery=Retire;_}) -> call
    | No_native_call | Active _
    | Terminal_unacknowledged (_, {Agent_core.Agent.recovery=Operator_repair_required Effect_outcome_unknown;_}) ->
      fail "first call did not retire" in
  (* The call ran no tool, so there is nothing to look for in its history. *)
  let objects=Filename.concat binding.session_dir Keeper_checkpoint_object_store.dirname in
  let away=objects ^ "-away" in
  Unix.rename objects away;
  let effect_left=Native.binding_effect_observation ~binding in
  Unix.rename away objects;
  check bool "a call without a tool left no effect, read without its history" true
    (effect_left=Keeper_provider_attempt_effect.No_effect_observed);
  check bool "the call names its seed on the whole history" true
    (match previous.api with
     | Keeper_native_call.New_input {seed_message_count} -> seed_message_count = List.length before
     | Keeper_native_call.Continue_from_checkpoint -> false);
  let retained reference = Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir ~reference
    |> require "retained checkpoint" |> Keeper_checkpoint_store.exact_snapshot_checkpoint in
  check (list string) "the call's seed is retained whole" (texts before @ [goal])
    (texts (retained previous.seed_checkpoint).messages);
  let original=retained previous.checkpoint in
  check (list string) "the call's checkpoint is retained whole" (texts before @ [goal; "context saved"])
    (texts original.messages);
  let whole_cut={original with messages=List.take (List.length original.messages-1) original.messages} in
  let cut={whole_cut with messages=Keeper_turn_history.from_front front ~first_message:0 whole_cut.messages |> Option.get} in
  let config={config with context=Some cut.context} in
  let prepare ?retired_history_cut candidate=Native.prepare ~binding ~front ~runtime_id ~config
      ~agent_core_checkpoint:(Some candidate) ~input:Native.Continue_from_checkpoint
      ~agent_ref:(ref None) ?retired_history_cut () in
  check bool "ordinary input owner refuses unproven history cut" true (Result.is_error (prepare cut));
  check bool "cut cannot replace earlier messages" true
    (Result.is_error (Native.authorize_incomplete_response_cut ~binding ~front
       ~checkpoint:{cut with messages=[]} ()));
  let proof=Native.authorize_incomplete_response_cut ~binding ~front ~checkpoint:cut ()
    |> require "authorize exact response cut" in
  check bool "authorized proof cannot be reused for edited candidate" true
    (Result.is_error (prepare ~retired_history_cut:proof {cut with model="changed-model"}));
  let expected=Keeper_checkpoint_store.exact_snapshot_of_value ~expected_session_id:trace_id whole_cut
    |> require "cut reference" |> Keeper_checkpoint_store.exact_snapshot_reference in
  let agent_ref=ref None in
  let prepared=Native.prepare ~binding ~front ~runtime_id ~config ~agent_core_checkpoint:(Some cut)
      ~input:Native.Continue_from_checkpoint ~agent_ref ~retired_history_cut:proof ()
    |> require "verified cut preparation" in
  Runtime_agent.continue_from_checkpoint ~sw:turn_sw ~net ~config:(Native.config prepared)
    ~agent_ref ~checkpoint:(Option.get (Native.prepared_checkpoint prepared))
    ~execution_capture:(Runtime_agent.execution_capture (Native.config prepared)) ()
    |> Result.map_error Runtime_agent.run_failure_error
    |> require "dispatch after exact cut" |> ignore;
  let owned=Registry.input_checkpoint ~base_path:root ~keeper_name ~trace_id
    |> require "cut input owner" in
  check bool "durable input owner advances to the exact cut" true
    (match owned with Keeper_chat_operation_store.Input_observed reference ->
       Keeper_checkpoint_ref.equal reference expected
     | Input_unobserved | Prior_input_unavailable -> false);
  check int "only the two intended provider calls execute" 2 !provider_calls

(* The first call runs a tool and its next request is refused. The second call
   goes on from what the first one left, on the end of the history. *)
let test_a_second_call_keeps_the_first_ones_tool_result () =
  let refused = {|{"error":{"message":"fixture refused input","type":"invalid_request_error"}}|} in
  let requests = ref 0 in
  with_claimed_operation History_end ~reply:(fun _ _ ->
    incr requests;
    match !requests with
    | 1 -> `OK, tool_reply
    | 2 -> `Bad_request, refused
    | _ -> `OK, final_reply)
  @@ fun { turn_sw; net; root; binding; before; front; agent_core_checkpoint; provider_cfg; context; _ } ->
  let tool =
    Agent_core.Tool.create ~name:"update_context" ~description:"Update captured shared state"
      ~parameters:[] (fun _ ->
        Ok { Agent_core.Types.content = "context updated"; content_blocks = None; _meta = None })
  in
  let config =
    { (Runtime_agent.default_config
         ~media_store:(Agent_core.History.Memory_store.create ())
         ~name:keeper_name ~provider_cfg ~system_prompt:"Persist the shared context." ~tools:[ tool ])
      with context = Some context; session_id = Some session_id }
  in
  let agent_ref = ref None in
  let first =
    Native.prepare ~binding ~front ~runtime_id ~config ~agent_core_checkpoint
      ~input:(Native.New_input { blocks = [ Agent_core.Types.Text goal ]; metadata = [] })
      ~agent_ref ()
    |> require "prepare the first call"
  in
  check bool "the request after the tool is refused" true
    (Result.is_error
       (Runtime_agent.run_blocks ~sw:turn_sw ~net ~config:(Native.config first) ~agent_ref
          ?agent_core_checkpoint:(Native.prepared_checkpoint first)
          ~execution_capture:(Runtime_agent.execution_capture (Native.config first))
          [ Agent_core.Types.Text goal ]));
  check bool "the first call's checkpoint holds its tool result" true
    (Native.binding_effect_observation ~binding = Keeper_provider_attempt_effect.No_effect_observed);
  let left = Agent_core.Agent.checkpoint ~session_id (Option.get !agent_ref) in
  let go_on (checkpoint : Agent_core.Checkpoint.t) =
    let agent_ref = ref None in
    let next =
      Native.prepare ~binding ~front ~runtime_id ~config ~agent_core_checkpoint:(Some checkpoint)
        ~input:Native.Continue_from_checkpoint ~agent_ref ()
      |> require "prepare the next call"
    in
    Runtime_agent.continue_from_checkpoint ~sw:turn_sw ~net ~config:(Native.config next) ~agent_ref
      ~checkpoint:(Option.get (Native.prepared_checkpoint next))
      ~execution_capture:(Runtime_agent.execution_capture (Native.config next)) ()
  in
  let call_and_result = 2 in
  check bool "a call that lost the tool result does not start" true
    (Result.is_error
       (go_on { left with messages = List.take (List.length left.messages - call_and_result) left.messages }));
  check int "and asks the provider nothing" 2 !requests;
  (match go_on left with
   | Ok result ->
     check string "the next call answers" "context saved"
       (Llm_provider.Types.text_of_content result.response.content)
   | Error failure -> fail (Agent_core.Error.to_string (Runtime_agent.run_failure_error failure)));
  match Registry.direct_native_call ~base_path:root ~keeper_name ~operation_id |> require "the next call" with
  | Keeper_native_call.Terminal_unacknowledged (call, { Agent_core.Agent.recovery = Retire; _ }) ->
    let kept =
      Keeper_checkpoint_store.load_retained_exact_snapshot ~session_dir:binding.session_dir
        ~reference:call.checkpoint
      |> require "the next call's checkpoint" |> Keeper_checkpoint_store.exact_snapshot_checkpoint
    in
    let request_and_answer = 2 in
    check int "its checkpoint is the whole history"
      (List.length before + request_and_answer + call_and_result) (List.length kept.messages)
  | Keeper_native_call.No_native_call
  | Active _
  | Terminal_unacknowledged
      (_, { Agent_core.Agent.recovery = Operator_repair_required Effect_outcome_unknown; _ }) ->
    fail "the next call did not retire"

(* The cut is a value in hand and the next seed a decode of saved bytes. The
   checkpoint codec does not keep a tool result's structured [json], so the
   two compare as the codec writes them: the seed keeps the cut. *)
let test_a_decoded_seed_keeps_the_cut () =
  let trace_id = Keeper_id.Trace_id.of_string session_id |> require "trace" in
  let message role content : Agent_core.Types.message =
    { origin = Llm_provider.Types.Conversation; role; content; name = None
    ; tool_call_id = None; metadata = [] }
  in
  let messages =
    [ message User [ Agent_core.Types.Text "look it up" ]
    ; message Assistant
        [ Agent_core.Types.ToolUse { id = "lookup-1"; name = "lookup"; input = `Assoc [] } ]
    ; message Tool
        [ Agent_core.Types.ToolResult
            { tool_use_id = "lookup-1"; content = {|{"found":true}|}
            ; outcome = Llm_provider.Types.Tool_succeeded
            ; json = Some (`Assoc [ "found", `Bool true ]); content_blocks = None } ]
    ; message Assistant [ Agent_core.Types.Text "an answer cut short" ]
    ]
  in
  let source : Agent_core.Checkpoint.t =
    { provider_binding = None; version = Agent_core.Checkpoint.checkpoint_version; session_id
    ; agent_name = "cut-agent"; model = model_id; system_prompt = None; messages
    ; usage = Agent_core.Types.empty_usage; turn_count = 2; created_at = 1000.0; tools = []
    ; tool_choice = None; disable_parallel_tool_use = false; temperature = None; top_p = None
    ; top_k = None; min_p = None; reasoning_effort = None; enable_thinking = None
    ; preserve_thinking = None; response_format = Agent_core.Types.Off
    ; cache_system_prompt = false; context = Agent_core.Context.create_sync ()
    ; pending_input = None; working_context = None }
  in
  let snapshot value =
    match Keeper_checkpoint_store.exact_snapshot_of_value ~expected_session_id:trace_id value with
    | Ok snapshot -> snapshot
    | Error error -> fail (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error)
  in
  let cut_value = { source with messages = List.take 3 messages } in
  let cut = Keeper_input_history_cut.prepare ~source:(snapshot source) ~candidate:cut_value
    |> require "prepare the cut" in
  let decoded =
    Agent_core.Checkpoint.of_string (Agent_core.Checkpoint.to_string cut_value)
    |> require "decode the cut"
  in
  check bool "the decode drops the structured payload" false
    (List.equal ( = ) decoded.messages cut_value.messages);
  let seed = { decoded with messages = decoded.messages @ [ message Assistant [ Agent_core.Types.Text "the full answer" ] ] } in
  match Keeper_input_history_cut.bind_seed cut ~seed:(snapshot seed) with
  | Ok (_ : Keeper_input_history_cut.binding) -> ()
  | Error detail -> fail detail

let () = match Array.to_list Sys.argv with
  | [_; "--native-context-child"; root] -> run_phase ~child:true root
  | _ -> run "native shared context restart"
      ["context ownership", [test_case "exact retired response cut advances input authority" `Quick
         (test_retired_input_history_cut No_history);
       test_case "a turn that holds its history's end retains and cuts the whole one" `Quick
         (test_retired_input_history_cut History_end);
       test_case "a second call keeps the first one's tool result" `Quick
         test_a_second_call_keeps_the_first_ones_tool_result;
       test_case "a decoded seed keeps the cut" `Quick test_a_decoded_seed_keeps_the_cut;
       test_case "resumed tool and hook changes reach durable checkpoint"
        `Quick (test_active_context_restart reads_whole);
       test_case "a restarted call goes on from the end of its history" `Quick
         (test_active_context_restart
            {from=tail_first_message; first_message=tail_first_message; repacked=false});
       test_case "a restarted call whose seed starts elsewhere holds its whole history" `Quick
         (test_active_context_restart {from=tail_first_message; first_message=0; repacked=true});
       test_case "a restarted call read back from past its end holds its last closed turn" `Quick
         (test_active_context_restart
            {from=2 * List.length closed_history; first_message=tail_first_message; repacked=false});
       test_case "first input checkpoint precedes native terminal settlement"
         `Quick (test_native_input_checkpoint_order ~uncertain_consume:false);
       test_case "uncertain input consumption never rolls retained state back"
         `Quick (test_native_input_checkpoint_order ~uncertain_consume:true);
       test_case "canonical refusal preserves consumed ownership and rejects stale source"
         `Quick (test_native_input_checkpoint_order ~fail_before_canonical:true ~uncertain_consume:true)]]
