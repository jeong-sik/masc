open Agent_core
open Test_pipeline_fixture

module Internal = Agent_core__
module Internal_agent = Agent_core__Agent_types
module Internal_pipeline = Agent_core__Pipeline
module Internal_runtime = Internal.Execution_runtime
module Internal_codec = Internal.Execution_codec_executor
module Internal_writer = Internal.Execution_lane_writer
module Internal_scope = Internal.Execution_agent_scope

module Internal_binding = Binding_identity
module Internal_settlement = Internal.Execution_tool_settlement

type terminal_resume_entry =
  | Resume_regular
  | Resume_streaming
  | Resume_advanced
  | Resume_single_turn of { after_failure : bool }

let restore_single_turn ~sw ~store ~after_failure agent =
  if after_failure then (
    Agent.set_lifecycle agent Accepted;
    Agent.set_lifecycle agent ~finished_at:1. ~last_error:"earlier invocation" Failed);
  match Agent.run_turn_stream ~sw ~execution_store:store
          ~on_event:(fun _ -> Alcotest.fail "replay invented provider output") agent with
  | Ok (`Complete response) -> Ok response
  | Ok (`TerminalToolCompleted _ | `ToolsExecuted) ->
    Alcotest.fail "replayed response changed to tool execution"
  | Error error -> Error error
;;

type terminal_resume_case =
  | Exact_terminal
  | Invalid_terminal_stop of Types.stop_reason
  | Accepted_stop_hook
  | Raising_stop_hook
  | Illegal_stop_hook
  | Replayed_stop_hook
  | Provider_closed_stop_hook
  | Stale_terminal_counter
  | Different_terminal_content
  | Unexpected_terminal_invocation

let test_active_terminal_resumes_committed_checkpoint
    ?(case=Exact_terminal) entry () =
  with_execution_test_dir "agent-core-active-terminal-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let scope_ok = function
    | Ok value -> value | Error error -> Alcotest.fail (Internal_scope.error_to_string error) in
  let config = {(Types.default_config ~model:"test-model") with name="active-terminal"} in
  let provider_config = Provider_mock.to_provider_config () in
  let binding = match Internal_binding.of_provider_config ~transport:Internal_binding.Injected provider_config with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let response = {(Provider_mock.text_response "committed final answer" []) with
    Types.id="active-terminal-seven";
    stop_reason=(match case with Invalid_terminal_stop reason->reason | _->Types.EndTurn);
    usage=Some {Types.input_tokens=17;output_tokens=23;cache_creation_input_tokens=5;
      cache_read_input_tokens=7;cost_usd=Some 0.125}} in
  let provider_calls = ref 0 and after_turns = ref 0 and on_stops = ref 0 in
  let on_stop = match case with
    | Accepted_stop_hook | Replayed_stop_hook -> Some (fun _->incr on_stops;Hooks.Continue)
    | Raising_stop_hook | Provider_closed_stop_hook ->
      Some (fun _->incr on_stops;failwith "stop hook failed")
    | Illegal_stop_hook -> Some (fun _->incr on_stops;Hooks.Block "illegal stop decision")
    | Exact_terminal | Invalid_terminal_stop _ | Stale_terminal_counter
    | Different_terminal_content | Unexpected_terminal_invocation -> None in
  let next () = incr provider_calls; Ok (Provider_mock.text_response "unexpected redispatch" []) in
  let transport = Llm_provider.Llm_transport.custom
    {complete_sync=(fun _->{Llm_provider.Llm_transport.response=next ();latency_ms=None});
     complete_stream=(fun ?on_telemetry:_ ~on_event:_ _->next ())} in
  let bus = Event_bus.create () in
  let subscription = Event_bus.subscribe bus
      ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:16 ~overflow:Drop_newest)) in
  let options = {Agent.default_options with transport=Some transport;provider_config=Some provider_config;
    event_bus=Some bus;hooks={Hooks.empty with on_stop;
      after_turn=Some (fun _->incr after_turns;Hooks.Continue)}} in
  let media_store = Agent_core.History.Memory_store.create () in
  let original = Agent.create ~media_store ~net:env#net ~config ~options () in
  let checkpoint_content = match case with
    | Different_terminal_content -> [Llm_provider.Types.Text "another response"]
    | Exact_terminal | Invalid_terminal_stop _ | Accepted_stop_hook | Raising_stop_hook
    | Illegal_stop_hook | Replayed_stop_hook | Provider_closed_stop_hook
    | Stale_terminal_counter | Unexpected_terminal_invocation -> response.content in
  let content = History.of_wire_blocks media_store checkpoint_content |> Result.get_ok in
  let usage = Types.add_usage Types.empty_usage (Option.get response.usage) in
  let collected_turn_count = match case with Stale_terminal_counter->9 | _->8 in
  Agent.set_state original {provider_binding=None;config;turn_count=collected_turn_count;usage;
    messages=[Types.user_msg "finish this request";Types.make_message ~role:Types.Assistant content]};
  let checkpoint = Agent.checkpoint original in
  let writer_runtime = match Internal_runtime.create ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
    | Ok value -> value | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error) in
  let locator_json = ref None in
  (match Internal_writer.run ~codec:(Internal_codec.of_runtime writer_runtime) ~dir (fun ~sw:_ writer ->
    let scope = scope_ok (Internal_scope.start ~writer ~agent_name:config.name) in
    locator_json:=Some (Internal_scope.scope_locator_to_yojson (input_locator scope "finish this request"));
    let turn = scope_ok (Internal_scope.open_turn scope ~ordinal:7) in
    let provider = scope_ok (Internal_scope.open_provider_attempt turn ~ordinal:0 binding) in
    record_durable_provider_response provider response;
    let fact = match Checkpoint_snapshot.create ~stage:After_assistant_collected checkpoint with
      | Ok value -> value | Error error -> Alcotest.fail (Checkpoint_snapshot.error_to_string error) in
    scope_ok (Internal_scope.record_checkpoint scope fact);
    (match case with
     | Replayed_stop_hook ->
       (* Model a callback that returned before interruption, with its provider
          still open: recovery must not silently assume its success. *)
       (match Hooks.invoke_validated on_stop (Hooks.OnStop {reason=response.stop_reason;response}) with
        | Hooks.Continue -> ()
        | _ -> Alcotest.fail "replay fixture's first stop decision failed")
     | Provider_closed_stop_hook ->
       scope_ok (Internal_scope.close_provider_attempt provider Internal.Execution_event.Succeeded)
     | Unexpected_terminal_invocation ->
       let schedule : Tool_contract.schedule = {planned_index=0;batch_index=0;batch_size=1;
         execution_mode=Tool_contract.Serial} in
       let invocation = Tool_contract.Invocation.create ~tool_use_id:"unexpected-tool"
           ~turn:7 ~schedule ~completion:Tool_contract.Continue_after_success in
       ignore (scope_ok (Internal_scope.open_invocation provider ~invocation
         ~tool_name:"unexpected-tool" ~input:(`Assoc [])))
     | Exact_terminal | Invalid_terminal_stop _ | Accepted_stop_hook | Raising_stop_hook
     | Illegal_stop_hook | Stale_terminal_counter | Different_terminal_content -> ())) with
   | Ok () -> () | Error error -> Alcotest.fail (Internal_writer.scope_failure_to_string error));
  let locator = match Agent.execution_locator_of_yojson (Option.get !locator_json) with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let open_projection () = match Agent.open_execution_projection ~runtime ~dir locator with
    | Ok value -> value | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let snapshot = match Agent.Execution_projection.latest_checkpoint (open_projection ()) with
    | Ok (Some value) -> value.snapshot
    | Ok None -> Alcotest.fail "committed assistant checkpoint missing"
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let checkpoint = match Checkpoint_snapshot.checkpoint snapshot with
    | Ok value -> value | Error error -> Alcotest.fail (Checkpoint_snapshot.error_to_string error) in
  let agent = match Agent.resume ~media_store ~net:env#net ~checkpoint ~config ~options () with
    | Ok value -> value | Error error -> Alcotest.fail (Agent_checkpoint.resume_error_to_string error) in
  let store = Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_writer_exit_unproven locator) () in
  let result = match entry with
    | Resume_single_turn {after_failure} -> restore_single_turn ~sw ~store ~after_failure agent
    | Resume_regular -> Agent.run ~sw ~execution_store:store agent "finish this request"
    | Resume_streaming -> Agent.run_stream ~sw ~execution_store:store ~on_event:(fun _->
        Alcotest.fail "recovery invented a new provider stream") agent "finish this request"
    | Resume_advanced ->
      (match Agent.Advanced.run_blocks ~sw ~execution_store:store ~api_strategy:Agent.Sync
          ~on_tool_boundary:(fun _->Alcotest.fail "terminal recovery reached a tool boundary")
          agent [Types.Text "finish this request"] with
       | Ok (Agent.Advanced.Completed completed) ->
         Alcotest.(check int) "terminal recovery keeps canonical nonzero ordinal" 7 completed.provider_turn_ordinal;
         Ok completed.response
       | Ok (Agent.Advanced.Yielded _ | Agent.Advanced.Terminal_tool_completed _) ->
         Alcotest.fail "terminal recovery changed outcome kind"
       | Error error -> Error error) in
  Alcotest.(check int) "terminal recovery does not redispatch provider" 0 !provider_calls;
  Alcotest.(check int) "terminal recovery does not repeat AfterTurn" 0 !after_turns;
  let expect_success = match case with
    | Exact_terminal | Accepted_stop_hook | Replayed_stop_hook | Provider_closed_stop_hook -> true
    | Invalid_terminal_stop _ | Raising_stop_hook | Illegal_stop_hook
    | Stale_terminal_counter | Different_terminal_content | Unexpected_terminal_invocation -> false in
  check_recovered_terminal agent expect_success;
  (match case, result with
   | (Exact_terminal | Accepted_stop_hook | Replayed_stop_hook | Provider_closed_stop_hook), Ok restored ->
     Alcotest.(check bool) "response identity, content, model and usage are exact" true (restored=response)
   | Invalid_terminal_stop _, Error (Error.Agent (UnrecognizedStopReason _)) -> ()
   | (Raising_stop_hook | Illegal_stop_hook), Error (Error.Agent
       (HookExecutionFailed {hook_name;stage;_})) ->
     Alcotest.(check string) "stop hook identity" "on_stop" hook_name;
     Alcotest.(check string) "stop hook stage" "on_stop" stage
   | (Stale_terminal_counter | Different_terminal_content | Unexpected_terminal_invocation),
     Error (Error.Internal _) -> ()
   | _, Error error -> Alcotest.fail (Error.to_string error)
   | _, Ok _ -> Alcotest.fail "invalid terminal frontier was accepted");
  Alcotest.(check int) "stop callback follows the pending output contract"
    (match case with Replayed_stop_hook->2 | Accepted_stop_hook | Raising_stop_hook | Illegal_stop_hook->1
     | Exact_terminal | Invalid_terminal_stop _ | Provider_closed_stop_hook
     | Stale_terminal_counter | Different_terminal_content | Unexpected_terminal_invocation->0)
    !on_stops;
  Alcotest.(check int) "collected checkpoint counter is not advanced again" collected_turn_count (Agent.state agent).turn_count;
  Alcotest.(check bool) "collected checkpoint usage is not charged twice" true ((Agent.state agent).usage=usage);
  let projection = open_projection () in
  (match Agent.read_execution_terminal projection with
   | Ok (Some terminal) -> Alcotest.(check bool) "resumed root matches validated outcome" expect_success
       (terminal.disposition.outcome=Agent.Terminal_succeeded)
   | Ok None -> Alcotest.fail "terminal recovery left root running"
   | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error));
  let completed = Event_bus.drain subscription |> List.filter (fun event ->
    match event.Event_bus.payload with TurnCompleted {turn=7;_}->true | _->false) in
  let page = match Agent.Execution_projection.read_bus_observations projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
    | Ok value -> value | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  Alcotest.(check int) "only accepted output emits successful turn close"
    (if expect_success then 1 else 0) (List.length completed);
  List.iter (fun event -> Alcotest.(check bool) "completion keeps committed source envelope" true
    (List.exists (fun (source:Agent.Execution_projection.bus_observation)->source.event=event) page.observations)) completed
;;

type terminal_stop_window =
  | Stop_provider_open
  | Stop_provider_closed
  | Stop_turn_closed
  | Stop_run_finished

type terminal_surface_change =
  | Keep_terminal_surface
  | Remove_terminal_surface
  | Extend_terminal_surface

let test_terminal_stop_reason_owns_tool_content
      ?(only_unregistered_tools=false)
      ?(canonical_only=false)
      ?(surface_change=Keep_terminal_surface)
      ~stop_reason ~window entry () =
  with_execution_test_dir "agent-core-terminal-tool-content-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let scope_ok = function
    | Ok value -> value | Error error -> Alcotest.fail (Internal_scope.error_to_string error) in
  let accepted = match stop_reason with
    | Types.Unknown _ | Types.UnmatchedToolCalls -> false
    | Types.StopToolUse -> Alcotest.fail "this fixture needs a terminal or invalid stop reason"
    | Types.EndTurn | Types.MaxTokens | Types.StopSequence | Types.Refusal | Types.ContentFilter
    | Types.RepetitionTruncation | Types.PauseTurn | Types.Compaction
    | Types.ContextWindowExceeded -> true in
  let effect_count = ref 0 and provider_calls = ref 0 and after_turns = ref 0 and on_stops = ref 0 in
  let on_stop_responses = ref [] in
  let after_turn_responses = ref [] in
  let tool = Tool.create ~name:"must_not_execute" ~description:"Observe an unintended terminal effect"
      ~parameters:[] (fun _ -> incr effect_count;
        Ok {Types.content="unintended effect";content_blocks=None;_meta=None}) in
  let tools = [tool] in
  let config = {(Types.default_config ~model:"test-model") with name="terminal-tool-content"} in
  let provider_config = Provider_mock.to_provider_config () in
  let binding = match Internal_binding.of_provider_config ~transport:Internal_binding.Injected provider_config with
    | Ok value -> value | Error detail -> Alcotest.fail detail in
  let raw_content, admitted_content =
    if canonical_only then
      [Llm_provider.Types.Text "terminal with tool content";
        ToolUse {id="not-a-tool-turn";name="must_not_execute";input=`Assoc []}],
      [Llm_provider.Types.Text "terminal with tool content"]
    else if only_unregistered_tools then
      [Llm_provider.Types.Text "terminal with tool content";
        ToolUse {id="dropped-unknown-tool";name="unregistered_terminal_tool";input=`Assoc []}],
      [Llm_provider.Types.Text "terminal with tool content"]
    else
      [Llm_provider.Types.Text "terminal with tool content";
        ToolUse {id="not-a-tool-turn";name="must_not_execute1";input=`Assoc []};
        ToolUse {id="dropped-unknown-tool";name="unregistered_terminal_tool";input=`Assoc []}],
      [Llm_provider.Types.Text "terminal with tool content"] in
  let response = {(Provider_mock.text_response "terminal with tool content" []) with
    Types.id="terminal-tool-content-seven";stop_reason;
    content=raw_content;
    usage=Some {Types.input_tokens=17;output_tokens=23;cache_creation_input_tokens=5;
      cache_read_input_tokens=7;cost_usd=Some 0.125}} in
  let next () = incr provider_calls; Ok response in
  let transport = Llm_provider.Llm_transport.custom
    {complete_sync=(fun _->{Llm_provider.Llm_transport.response=next ();latency_ms=None});
     complete_stream=(fun ?on_telemetry:_ ~on_event:_ _->next ())} in
  let active_agent = ref None in
  let extra_tools = List.map (fun name ->
      Tool.create ~name ~description:"Added after response admission" ~parameters:[]
        (fun _ -> incr effect_count;
          Ok {Types.content="unintended added effect";content_blocks=None;_meta=None}))
      ["must_not_execute1";"unregistered_terminal_tool"] in
  let options = {Agent.default_options with transport=Some transport;provider_config=Some provider_config;
    hooks={Hooks.empty with
      on_stop=Some (function
        | Hooks.OnStop {response=stop_response;_} ->
          incr on_stops; on_stop_responses := stop_response :: !on_stop_responses; Hooks.Continue
        | _ -> Hooks.Continue);
      after_turn=Some (function
        | Hooks.AfterTurn {response=actual;_} ->
          incr after_turns;
          after_turn_responses := actual :: !after_turn_responses;
          (match surface_change, !active_agent with
           | Extend_terminal_surface, Some agent -> Agent.extend_tools agent extra_tools
           | Extend_terminal_surface, None -> Alcotest.fail "AfterTurn lost its agent"
           | (Keep_terminal_surface | Remove_terminal_surface), (Some _ | None) -> ());
          Hooks.Continue
        | _ -> Hooks.Continue)}} in
  let media_store = Agent_core.History.Memory_store.create () in
  let create () =
    let agent = Agent.create ~media_store ~net:env#net ~tools ~config ~options () in
    active_agent := Some agent;
    agent in
  (* Establish the fresh public pipeline behavior before constructing a crash. *)
  let fresh = create () in
  let fresh_dir = Eio.Path.(dir / "fresh") in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 fresh_dir;
  let fresh_locator = ref None in
  let fresh_store = Agent.execution_store ~runtime ~dir:fresh_dir
      ~on_scope_ready:(fun value -> fresh_locator:=Some value;Ok ()) () in
  let fresh_result = Agent.run ~sw ~execution_store:fresh_store fresh "finish this request" in
  let admitted_response = match !after_turn_responses with
    | [actual] -> actual
    | _ -> Alcotest.fail "fresh execution did not observe one collected response" in
  (* Public completion adds telemetry to the transport result. Independently
     check the expected admission, then keep that actual complete response as
     the exact authority for hooks, persistence and restart. *)
  Alcotest.(check string) "fresh collection preserves response identity" response.id admitted_response.id;
  Alcotest.(check bool) "fresh collection preserves stop reason" true
    (admitted_response.stop_reason=stop_reason);
  Alcotest.(check bool) "fresh collection applies the expected name admission" true
    (admitted_response.content=admitted_content);
  Alcotest.(check bool) "fresh collection preserves reported usage" true
    (admitted_response.usage=response.usage);
  (match fresh_result with
   | Ok actual when accepted ->
     Alcotest.(check bool) "fresh output keeps terminal stop without executable tool content" true
       (actual=admitted_response);
     Alcotest.(check bool) "fresh OnStop receives admitted response" true
       (!on_stop_responses=[admitted_response])
   | Error (Error.Agent (UnrecognizedStopReason _)) when not accepted -> ()
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok _ -> Alcotest.fail "fresh output treated terminal content as a tool turn");
  Alcotest.(check int) "fresh control dispatches exactly one provider call" 1 !provider_calls;
  Alcotest.(check int) "fresh terminal content never invokes the registered tool" 0 !effect_count;
  Alcotest.(check int) "fresh output invokes OnStop only for accepted terminal reasons"
    (if accepted then 1 else 0) !on_stops;
  if accepted then (
    let projection = Agent.open_execution_projection ~runtime ~dir:fresh_dir
        (Option.get !fresh_locator) |> Result.get_ok in
    let page = Agent.Execution_projection.read_page projection
        ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 ()
      |> Result.get_ok in
    let responses = List.filter_map (fun (event:Agent.Execution_projection.event) ->
        match event.payload with
        | Node_updated {update=Provider_response_snapshot stored;_} -> Some (event.seq,stored)
        | _ -> None) page.events in
    match responses with
    | [(response_seq,stored)] ->
      Alcotest.(check bool) "durable response freezes the actual admission result" true
        (stored=admitted_response);
      Alcotest.(check bool) "response authority precedes the collected checkpoint" true
        (List.exists (fun (event:Agent.Execution_projection.event) -> match event.payload with
           | Node_updated {update=Checkpoint_snapshot snapshot;_} ->
             Checkpoint_snapshot.stage snapshot=After_assistant_collected && response_seq<event.seq
           | _ -> false) page.events)
    | _ -> Alcotest.fail "fresh execution did not persist one provider response");
  provider_calls:=0;after_turns:=0;on_stops:=0;on_stop_responses:=[];after_turn_responses:=[];
  let collected_state = Agent.state fresh in
  let usage = collected_state.usage in
  Agent.set_state fresh {collected_state with turn_count=8};
  let checkpoint = Agent.checkpoint fresh in
  let writer_runtime = match Internal_runtime.create ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
    | Ok value -> value | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error) in
  let locator_json = ref None in
  (match Internal_writer.run ~codec:(Internal_codec.of_runtime writer_runtime) ~dir (fun ~sw:_ writer ->
    let scope = scope_ok (Internal_scope.start ~writer ~agent_name:config.name) in
    locator_json:=Some (Internal_scope.scope_locator_to_yojson (input_locator scope "finish this request"));
    let turn = scope_ok (Internal_scope.open_turn scope ~ordinal:7) in
    let provider = scope_ok (Internal_scope.open_provider_attempt turn ~ordinal:0 binding) in
    record_durable_provider_response provider admitted_response;
    let fact = match Checkpoint_snapshot.create ~stage:After_assistant_collected checkpoint with
      | Ok value -> value | Error error -> Alcotest.fail (Checkpoint_snapshot.error_to_string error) in
    scope_ok (Internal_scope.record_checkpoint scope fact);
    match window with
    | Stop_provider_open -> ()
    | Stop_provider_closed | Stop_turn_closed | Stop_run_finished ->
      scope_ok (Internal_scope.close_provider_attempt provider Internal.Execution_event.Succeeded);
      (match window with
       | Stop_turn_closed -> scope_ok (Internal_scope.close_turn turn Internal.Execution_event.Succeeded)
       | Stop_run_finished ->
         scope_ok (Internal_scope.close_turn turn Internal.Execution_event.Succeeded);
         scope_ok (Internal_scope.finish scope Internal.Execution_event.Succeeded)
       | Stop_provider_open | Stop_provider_closed -> ())) with
   | Ok () -> () | Error error -> Alcotest.fail (Internal_writer.scope_failure_to_string error));
  let locator = Agent.execution_locator_of_yojson (Option.get !locator_json) |> Result.get_ok in
  let resume_tools = match surface_change with
    | Remove_terminal_surface -> []
    | Keep_terminal_surface -> tools
    | Extend_terminal_surface -> tools @ extra_tools in
  let agent = match Agent.resume ~media_store ~net:env#net ~tools:resume_tools ~checkpoint ~config ~options () with
    | Ok value -> value | Error error -> Alcotest.fail (Agent_checkpoint.resume_error_to_string error) in
  let store = Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_writer_exit_unproven locator) () in
  let result = match entry with
    | Resume_single_turn {after_failure} -> restore_single_turn ~sw ~store ~after_failure agent
    | Resume_regular -> Agent.run ~sw ~execution_store:store agent "finish this request"
    | Resume_streaming -> Agent.run_stream ~sw ~execution_store:store ~on_event:(fun _->
        Alcotest.fail "terminal recovery invented a provider stream") agent "finish this request"
    | Resume_advanced ->
      (match Agent.Advanced.run_blocks ~sw ~execution_store:store ~api_strategy:Agent.Sync
          ~on_tool_boundary:(fun _->Alcotest.fail "terminal recovery reached a tool boundary")
          agent [Types.Text "finish this request"] with
       | Ok (Agent.Advanced.Completed completed) ->
         Alcotest.(check int) "restored terminal keeps its nonzero ordinal" 7 completed.provider_turn_ordinal;
         Ok completed.response
       | Ok _ -> Alcotest.fail "terminal recovery changed the outcome kind"
       | Error error -> Error error) in
  (match result with
   | Ok actual when accepted -> Alcotest.(check bool) "recovery returns the admitted persisted response"
       true (actual=admitted_response)
   | Error (Error.Agent (UnrecognizedStopReason _)) when not accepted -> ()
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok _ -> Alcotest.fail "invalid terminal stop was accepted");
  check_recovered_terminal agent accepted;
  Alcotest.(check int) "recovery never invokes the registered tool" 0 !effect_count;
  Alcotest.(check int) "recovery never redispatches provider" 0 !provider_calls;
  Alcotest.(check int) "recovery never repeats AfterTurn" 0 !after_turns;
  Alcotest.(check int) "only an active accepted provider runs pending OnStop"
    (match accepted,window with true,Stop_provider_open->1 | _->0) !on_stops;
  Alcotest.(check bool) "active recovery passes admitted response to OnStop" true
    (match accepted,window with true,Stop_provider_open-> !on_stop_responses=[admitted_response] | _-> !on_stop_responses=[]);
  Alcotest.(check int) "collected counter is unchanged" 8 (Agent.state agent).turn_count;
  Alcotest.(check bool) "collected usage is not charged twice" true ((Agent.state agent).usage=usage);
  let projection = Agent.open_execution_projection ~runtime ~dir locator |> Result.get_ok in
  let page = Agent.Execution_projection.read_tool_observations projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () |> Result.get_ok in
  Alcotest.(check int) "terminal content creates no canonical tool observation" 0 (List.length page.observations);
  match Agent.read_execution_terminal projection with
  | Ok (Some terminal) -> Alcotest.(check bool) "root outcome follows the persisted stop reason" accepted
      (terminal.disposition.outcome=Agent.Terminal_succeeded)
  | Ok None -> Alcotest.fail "terminal recovery left the root running"
  | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
;;

let test_agent_run_resumes_terminal_after_descriptor_drift () =
  test_agent_run_resumes_settled_closed_turn
    ~persisted_completion:
      (Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown)
    ~resume_tool_present:true
    ~expect_terminal:true
    ~window:Window_turn_closed
    ()
;;

let test_agent_run_resumes_terminal_after_tool_removal () =
  test_agent_run_resumes_settled_closed_turn
    ~persisted_completion:
      (Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown)
    ~resume_tool_present:false
    ~expect_terminal:true
    ~window:Window_turn_closed
    ()
;;

let test_terminal_durability_failure_is_typed_non_retryable () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime runtime in
  let native_path = Filename.temp_file "agent_core-terminal-durability-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let provider_calls = ref 0 in
       let effect_count = ref 0 in
       let tool_input = `Assoc [ "value", `Int 1 ] in
       let response =
         Provider_mock.tool_use_response ~tool_name:"terminal_tool" ~tool_input () []
       in
       let persisted_tool_use_id =
         match response.content with
         | [ Llm_provider.Types.ToolUse { id; _ } ] -> id
         | _ -> Alcotest.fail "terminal fixture did not produce one exact ToolUse"
       in
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom ({ complete_sync =
             (fun _request ->
               incr provider_calls;
               { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
         ; complete_stream =
             (fun ?on_telemetry:_ ~on_event:_ _request ->
               incr provider_calls;
               Ok response)
         })
       in
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "terminal-durability-production-path"
         }
       in
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         }
       in
       match
         Internal_writer.run ~codec ~dir (fun ~sw writer ->
           let scope =
             match Internal_scope.start ~writer ~agent_name:config.name with
             | Ok scope -> scope
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
           in
           let tool =
             Tool.create
               ~descriptor:(Tool.terminal_descriptor Tool_contract.Proven_post_effect)
               ~name:"terminal_tool"
               ~description:"closes durable writer after the effect"
               ~parameters:[]
               (fun _input ->
                  incr effect_count;
                  Internal_writer.close writer;
                  Ok { Types.content = "effect committed"; content_blocks = None; _meta = None })
           in
           let agent =
             Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
               ~net:(Eio.Stdenv.net env)
               ~config
               ~tools:[ tool ]
               ~options
               ()
           in
           Internal_agent.set_state
             agent
             { (Internal_agent.state agent) with
               messages = [ Types.user_msg "finish exactly once" ]
             };
           let expected_detail =
             Internal_scope.error_to_string
               (Internal_scope.Settlement_failed
                  (Internal_settlement.Receipt_admission_outcome_unknown
                     Internal_writer.Admission_closed))
           in
           (match
              Internal.Execution_context.with_agent_scope scope (fun () ->
                run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent)
            with
            | Error
                (Error.Agent
                   (Error.TerminalToolDurabilityFailed
                      { invocation; effect_disposition; detail }) as error) ->
              let schedule = Tool_contract.Invocation.schedule invocation in
              Alcotest.(check string)
                "exact invocation"
                persisted_tool_use_id
                (Tool_contract.Invocation.tool_use_id invocation);
              Alcotest.(check int)
                "exact invocation turn"
                0
                (Tool_contract.Invocation.turn invocation);
              Alcotest.(check int) "exact planned index" 0 schedule.planned_index;
              Alcotest.(check int) "exact batch index" 0 schedule.batch_index;
              Alcotest.(check int) "exact batch size" 1 schedule.batch_size;
              Alcotest.(check bool)
                "exact serial schedule"
                true
                (schedule.execution_mode = Tool_contract.Serial);
              Alcotest.(check bool)
                "exact closed effect disposition"
                true
                (Error.terminal_effect_disposition effect_disposition
                 = Tool_contract.Proven_post_effect);
              Alcotest.(check string) "exact durability detail" expected_detail detail;
              Alcotest.(check bool)
                "terminal durability failure is not retryable"
                false
                (Error.is_retryable error)
            | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> Alcotest.fail "terminal durability failure unexpectedly succeeded");
           Alcotest.(check int) "provider called once" 1 !provider_calls;
           Alcotest.(check int) "terminal effect ran once" 1 !effect_count)
       with
       | Ok () -> ()
       | Error failure -> Alcotest.fail (Internal_writer.scope_failure_to_string failure))
;;

let test_settled_malformed_terminal_topology_does_not_finalize_turn () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime runtime in
  let terminal_input = `Assoc [ "value", `Int 1 ] in
  let valid_terminal_schedule : Tool_contract.schedule =
    { planned_index = 0
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  let run_case label case =
    let native_path =
      Filename.temp_file ("agent_core-agent-malformed-terminal-" ^ label) ".dir"
    in
    Sys.remove native_path;
    let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
    Fun.protect
      ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
      (fun () ->
         Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
         let config =
           { (Types.default_config ~model:"test-model") with
             name = "durable-malformed-terminal-" ^ label
           }
         in
         let provider_config =
           Llm_provider.Provider_config.make
             ~kind:Llm_provider.Provider_config.OpenAI_compat
             ~model_id:"test-model"
             ~base_url:"http://resume.invalid"
             ~api_key:""
             ~request_path:"/v1/chat/completions"
             ()
         in
         let binding =
           match
             Internal_binding.of_provider_config
               ~transport:Internal_binding.Injected
               provider_config
           with
           | Ok binding -> binding
           | Error detail -> Alcotest.fail detail
         in
         match
           Internal_writer.run ~codec ~dir (fun ~sw writer ->
             let scope =
               match Internal_scope.start ~writer ~agent_name:config.name with
               | Ok scope -> scope
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
             in
             let turn =
               match Internal_scope.open_turn scope ~ordinal:0 with
               | Ok turn -> turn
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
             in
             let provider =
               match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
               | Ok provider -> provider
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
             in
             let assert_turn_open () =
               match Internal_scope.resume_current_turn scope with
               | Ok (Internal_scope.Resume_turn_open _) -> ()
               | Ok Internal_scope.Resume_turn_absent ->
                 Alcotest.failf "%s: malformed case removed its durable turn" label
               | Ok (Internal_scope.Resume_turn_settled _) ->
                 Alcotest.failf "%s: malformed case finalized its turn" label
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
             in
             let invocation ~tool_use_id ~schedule ~completion =
               Tool_contract.Invocation.create ~tool_use_id ~turn:0 ~schedule ~completion
             in
             let persist (tool_use_id, tool_name, input, schedule, completion) =
               let invocation = invocation ~tool_use_id ~schedule ~completion in
               let durable =
                 match
                   Internal_scope.open_invocation provider ~invocation ~tool_name ~input
                 with
                 | Ok durable -> durable
                 | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
               in
               match
                 Internal_scope.execute
                   durable
                   ~invoke:(fun ~start_child:_ ~tool_name:_ ~input:_ ->
                     tool_name ^ "-settled", Types.Tool_succeeded)
               with
               | Ok (Internal_scope.Executed _) -> ()
               | Ok (Internal_scope.Replayed _) ->
                 Alcotest.fail "fixture unexpectedly replayed a fresh invocation"
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
             in
             match case with
             | `Invalid_contract (schedule, completion) ->
               let invalid =
                 invocation ~tool_use_id:"terminal-call" ~schedule ~completion
               in
               (match
                  Internal_scope.open_invocation
                    provider
                    ~invocation:invalid
                    ~tool_name:"terminal_tool"
                    ~input:terminal_input
                with
                | Error
                    (Internal_scope.Mutation_failed
                       (Internal_writer.Transaction_rejected
                          (Internal.Execution_journal.Invalid_argument _))) -> ()
                | Error error ->
                  Alcotest.failf
                    "%s: wrong typed contract error: %s"
                    label
                    (Internal_scope.error_to_string error)
                | Ok _ -> Alcotest.failf "%s: invalid terminal contract persisted" label);
               assert_turn_open ()
             | `Response_mismatch settled ->
               let restored =
                 [ "restored-zero-call", "zero_invocation_tool", terminal_input ]
               in
               record_durable_provider_response
                 provider
                 (durable_tool_response
                    [ "persisted-zero-call", "zero_invocation_tool", terminal_input ]);
               if settled
               then (
                 match
                   Internal_scope.close_provider_attempt
                     provider
                     Internal.Execution_event.Succeeded
                 with
                 | Ok () -> ()
                 | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
               let effect_count = ref 0 in
               let tool =
                 Tool.create
                   ~name:"zero_invocation_tool"
                   ~description:"must not execute before response topology validation"
                   ~parameters:[]
                   (fun _input ->
                      incr effect_count;
                      Ok { Types.content = "unexpected-effect"; content_blocks = None; _meta = None })
               in
               let assistant_content =
                 List.map
                   (fun (id, name, input) -> Types.ToolUse { id; name; input })
                   restored
               in
               let messages =
                 let assistant =
                   { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
                   ; content = assistant_content
                   ; name = None
                   ; tool_call_id = None
                   ; metadata = []
                   }
                 in
                 if settled
                 then
                   [ Types.user_msg "run mismatched zero-invocation authority"
                   ; assistant
                   ; { origin = Llm_provider.Types.Conversation;  Types.role = Tool
                     ; content =
                         [ Types.ToolResult
                             { tool_use_id = "restored-zero-call"
                             ; content = "blocked before invocation admission"
                             ; outcome = Types.Tool_succeeded
                             ; json = None
                             ; content_blocks = None
                             }
                         ]
                     ; name = None
                     ; tool_call_id = None
                     ; metadata = []
                     }
                   ]
                 else
                   [ Types.user_msg "run mismatched zero-invocation authority"
                   ; assistant
                   ]
               in
               let options =
                 { Agent.default_options with
                   provider_config = Some (Provider_mock.to_provider_config ())
                 }
               in
               let agent =
                 Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                   ~net:(Eio.Stdenv.net env)
                   ~config
                   ~tools:[ tool ]
                   ~options
                   ()
               in
               Internal_agent.set_state
                 agent
                 { provider_binding = None; config; messages; turn_count = 1; usage = Types.empty_usage };
               let outcome =
                 Internal.Execution_context.with_agent_scope scope (fun () ->
                   Internal.Execution_context.with_resume_once (fun () ->
                     run_pipeline_turn
                       ~sw
                       ~api_strategy:Internal_pipeline.Sync
                       agent))
               in
               Alcotest.(check int)
                 (label ^ ": mismatch executes no tool effect")
                 0
                 !effect_count;
               assert_turn_open ();
               (match outcome with
                | Error (Error.Internal _) -> ()
                | Error error ->
                  Alcotest.failf
                    "%s: wrong typed response mismatch error: %s"
                    label
                    (Error.to_string error)
                | Ok _ ->
                  Alcotest.failf "%s: mismatched response topology was accepted" label)
             | `Resume (turn_count, persisted, restored) ->
               record_durable_provider_response provider (durable_tool_response restored);
               List.iter persist persisted;
               (match
                  Internal_scope.close_provider_attempt
                    provider
                    Internal.Execution_event.Succeeded
                with
                | Ok () -> ()
                | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
               let assistant_content =
                 List.map
                   (fun (id, name, input) -> Types.ToolUse { id; name; input })
                   restored
               in
               let result_content =
                 List.map
                   (fun (tool_use_id, name, _input) ->
                      Types.ToolResult
                        { tool_use_id
                        ; content = name ^ "-settled"
                        ; outcome = Types.Tool_succeeded
                        ; json = None
                        ; content_blocks = None
                        })
                   restored
               in
               let options =
                 { Agent.default_options with
                   provider_config = Some (Provider_mock.to_provider_config ())
                 }
               in
               let agent =
                 Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                   ~net:(Eio.Stdenv.net env)
                   ~config
                   ~tools:[]
                   ~options
                   ()
               in
               Internal_agent.set_state
                 agent
                 { provider_binding = None; config
                 ; messages =
                     [ Types.user_msg "run malformed authority"
                     ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
                       ; content = assistant_content
                       ; name = None
                       ; tool_call_id = None
                       ; metadata = []
                       }
                     ; { origin = Llm_provider.Types.Conversation;  Types.role = Tool
                       ; content = result_content
                       ; name = None
                       ; tool_call_id = None
                       ; metadata = []
                       }
                     ]
                 ; turn_count
                 ; usage = Types.empty_usage
                 };
               (match
                  Internal.Execution_context.with_agent_scope scope (fun () ->
                    Internal.Execution_context.with_resume_once (fun () ->
                      run_pipeline_turn
                        ~sw
                        ~api_strategy:Internal_pipeline.Sync
                        agent))
                with
                | Error (Error.Internal _) -> ()
                | Error error ->
                  Alcotest.failf
                    "%s: wrong typed resume error: %s"
                    label
                    (Error.to_string error)
                | Ok _ ->
                  Alcotest.failf "%s: malformed persisted topology was accepted" label);
               assert_turn_open ())
         with
         | Ok () -> ()
         | Error failure ->
           Alcotest.fail (Internal_writer.scope_failure_to_string failure))
  in
  let terminal_completion =
    Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown
  in
  let terminal_persisted =
    [ ( "terminal-call"
      , "terminal_tool"
      , terminal_input
      , valid_terminal_schedule
      , terminal_completion )
    ]
  in
  let terminal_restored = [ "terminal-call", "terminal_tool", terminal_input ] in
  let resume ?(turn_count = 1) ?(persisted = terminal_persisted) restored =
    `Resume (turn_count, persisted, restored)
  in
  let serial_schedule planned_index : Tool_contract.schedule =
    { planned_index
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  run_case
    "id-drift"
    (resume [ "drifted-terminal-call", "terminal_tool", terminal_input ]);
  let first = "first-call", "first_tool", `Assoc [ "ordinal", `Int 0 ] in
  let second = "second-call", "second_tool", `Assoc [ "ordinal", `Int 1 ] in
  let ordered_persisted =
    [ ( "first-call"
      , "first_tool"
      , `Assoc [ "ordinal", `Int 0 ]
      , serial_schedule 0
      , Tool_contract.Continue_after_success )
    ; ( "second-call"
      , "second_tool"
      , `Assoc [ "ordinal", `Int 1 ]
      , serial_schedule 1
      , Tool_contract.Continue_after_success )
    ]
  in
  run_case "order-drift" (resume ~persisted:ordered_persisted [ second; first ]);
  run_case "turn-drift" (resume ~turn_count:2 terminal_restored);
  run_case
    "name-drift"
    (resume [ "terminal-call", "renamed_terminal_tool", terminal_input ]);
  run_case
    "input-drift"
    (resume [ "terminal-call", "terminal_tool", `Assoc [ "value", `Int 2 ] ]);
  run_case "active-zero-invocation-response-drift" (`Response_mismatch false);
  run_case "settled-zero-invocation-response-drift" (`Response_mismatch true);
  let planned_index_persisted =
    [ ( "ordinary-call"
      , "ordinary_tool"
      , terminal_input
      , serial_schedule 1
      , Tool_contract.Continue_after_success )
    ]
  in
  run_case
    "planned-index-drift"
    (resume
       ~persisted:planned_index_persisted
       [ "ordinary-call", "ordinary_tool", terminal_input ]);
  run_case
    "schedule-planned-index-drift"
    (`Invalid_contract
        ( { valid_terminal_schedule with planned_index = 1 }
        , Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown ));
  run_case
    "schedule-batch-index-drift"
    (`Invalid_contract
        ( { valid_terminal_schedule with batch_index = 1 }
        , Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown ));
  run_case
    "schedule-batch-size-drift"
    (`Invalid_contract
        ( { valid_terminal_schedule with batch_size = 2 }
        , Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown ));
  run_case
    "schedule-execution-mode-drift"
    (`Invalid_contract
        ( { valid_terminal_schedule with execution_mode = Tool_contract.Concurrent }
        , Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown ))
;;

let test_agent_run_replays_stale_checkpoint_terminal_settlement () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Agent.create_execution_runtime ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let internal_runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime internal_runtime in
  let run_case label resume_mode =
    let native_path = Filename.temp_file ("agent_core-agent-precheckpoint-" ^ label) ".dir" in
    Sys.remove native_path;
    let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
    Fun.protect
      ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
      (fun () ->
         Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
         let config =
           { (Types.default_config ~model:"test-model") with
             name = "durable-agent-precheckpoint-" ^ label
           }
         in
         let tool_input = `Assoc [ "value", `Int 7 ] in
         let response =
           Provider_mock.tool_use_response ~tool_name:"durable_tool" ~tool_input () []
         in
         let provider_calls = ref 0 in
         let transport : Llm_provider.Llm_transport.t =
           let next_response () =
             incr provider_calls;
             if !provider_calls = 1
             then response
             else Provider_mock.text_response "unexpected-provider-resume" []
           in
           Llm_provider.Llm_transport.custom ({ complete_sync =
               (fun _request ->
                 { Llm_provider.Llm_transport.response = Ok (next_response ())
                 ; latency_ms = Some 0
                 })
           ; complete_stream =
               (fun ?on_telemetry:_ ~on_event:_ _request -> Ok (next_response ()))
           })
         in
         let options =
           { Agent.default_options with
             transport = Some transport
           ; provider_config = Some (Provider_mock.to_provider_config ())
           ; context_injector =
               Some
                 (fun ~tool_name:_ ~input:_ ~output:_ ->
                    Some { Hooks.context_updates = []; extra_messages = [] })
           }
         in
         let effect_count = ref 0 in
         let initial_tool =
           Tool.create
             ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
             ~name:"durable_tool"
             ~description:"settles before the Agent checkpoint"
             ~parameters:[]
             (fun _ ->
                incr effect_count;
                Ok { Types.content = "settled-before-checkpoint"; content_blocks = None; _meta = None })
         in
         let saved_checkpoint = ref None in
         let initial_agent =
           Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
             ~net:(Eio.Stdenv.net env)
             ~config
             ~tools:[ initial_tool ]
             ~options
             ~checkpoint_sink:(fun snapshot ->
               match snapshot.Agent.stage with
               | Agent.After_assistant_collected ->
                 saved_checkpoint := Some snapshot.checkpoint;
                 Ok ()
               | Agent.After_tool_results_appended ->
                 raise Sys.Break
               | Agent.After_context_injection ->
                 Alcotest.fail "fixture unexpectedly reached context injection"
               | Agent.After_input_wait_changed
               | Agent.After_rejected_response_dropped ->
                 Alcotest.fail "the pipeline never writes the dropped-response stage")
             ()
         in
         Internal_agent.set_state
           initial_agent
           { (Internal_agent.state initial_agent) with
             messages = [ Types.user_msg "run the durable tool" ]
           };
         let locator_json = ref None in
         (match
            Internal_writer.run ~codec ~dir (fun ~sw writer ->
              let scope =
                match Internal_scope.start ~writer ~agent_name:config.name with
                | Ok scope -> scope
                | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
              in
              locator_json
              := Some
                   (Internal_scope.scope_locator_to_yojson
                      (input_locator scope "run the durable tool"));
              match
                Internal.Execution_context.with_agent_scope scope (fun () ->
                  run_pipeline_turn
                    ~sw
                    ~api_strategy:Internal_pipeline.Sync
                    initial_agent)
              with
              | exception Sys.Break -> ()
              | Error error -> Alcotest.fail (Error.to_string error)
              | Ok _ -> Alcotest.fail "reserved checkpoint delivery interruption did not escape")
          with
          | Ok () -> ()
          | Error failure ->
            Alcotest.fail (Internal_writer.scope_failure_to_string failure));
         Alcotest.(check int) "initial provider call" 1 !provider_calls;
         Alcotest.(check int) "initial effect settled once" 1 !effect_count;
         let checkpoint =
           match !saved_checkpoint with
           | Some checkpoint -> checkpoint
           | None -> Alcotest.fail "assistant checkpoint was not captured"
         in
         let locator =
           match Option.get !locator_json |> Agent.execution_locator_of_yojson with
           | Ok locator -> locator
           | Error detail -> Alcotest.fail detail
         in
         let resumed_handler_count = ref 0 in
         let resumed_tools =
           match resume_mode with
           | `Removed -> []
           | `Drifted ->
             [ Tool.create
                 ~descriptor:(Tool.ordinary_descriptor Tool_contract.Concurrent)
                 ~name:"durable_tool"
                 ~description:"current descriptor must not control resume"
                 ~parameters:[]
                 (fun _ ->
                    incr resumed_handler_count;
                    Ok { Types.content = "duplicate"; content_blocks = None; _meta = None })
             ]
         in
         let resumed_stages = ref [] in
         let resumed_agent =
           (Agent.resume ~media_store:(Agent_core.History.Memory_store.create ())
             ~net:(Eio.Stdenv.net env)
             ~checkpoint
             ~tools:resumed_tools
             ~options
             ~config
             ~checkpoint_sink:(fun snapshot ->
               resumed_stages := snapshot.Agent.stage :: !resumed_stages;
               Ok ())
             () |> Result.get_ok)
         in
         let execution_store = Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_writer_exit_unproven locator) () in
         (match
            Agent.run ~sw:runtime_sw ~execution_store resumed_agent "run the durable tool"
          with
          | Error error ->
            Alcotest.failf
              "%s resume ignored persisted settlement authority: %s"
              label
              (Error.to_string error)
          | Ok response ->
            Alcotest.(check bool)
              (label ^ " retains persisted terminal completion")
              true
              (response.stop_reason = Types.StopToolUse));
         Alcotest.(check int) (label ^ " total provider calls") 1 !provider_calls;
         Alcotest.(check bool)
           (label ^ " empty injection preserves the tool-result recovery boundary")
           true
           (List.rev !resumed_stages = [ Agent.After_tool_results_appended ]);
         Alcotest.(check int)
           (label ^ " current handler never runs")
           0
           !resumed_handler_count)
  in
  run_case "removed" `Removed;
  run_case "drifted" `Drifted
;;

let suites =
  [ ( "terminal stop authority",
        List.map (fun (name, stop_reason, window, entry) ->
          Alcotest.test_case name `Quick
            (test_terminal_stop_reason_owns_tool_content ~stop_reason ~window entry))
          ["active MaxTokens with tool content completes without effects", Types.MaxTokens, Stop_provider_open, Resume_regular;
           "active Refusal with tool content completes without effects", Refusal, Stop_provider_open, Resume_regular;
           "active injected EndTurn with tool content completes without effects", EndTurn, Stop_provider_open, Resume_regular;
           "provider-closed MaxTokens with tool content replays without hooks", MaxTokens, Stop_provider_closed, Resume_regular;
           "provider-closed Refusal with tool content replays without hooks", Refusal, Stop_provider_closed, Resume_regular;
           "provider-closed injected EndTurn with tool content replays without hooks", EndTurn, Stop_provider_closed, Resume_regular;
           "turn-closed MaxTokens with tool content replays without hooks", MaxTokens, Stop_turn_closed, Resume_regular;
           "turn-closed Refusal with tool content replays without hooks", Refusal, Stop_turn_closed, Resume_regular;
           "turn-closed injected EndTurn with tool content replays without hooks", EndTurn, Stop_turn_closed, Resume_regular;
           "streaming active MaxTokens with tool content completes without effects", MaxTokens, Stop_provider_open, Resume_streaming;
           "Advanced active MaxTokens with tool content completes without effects", MaxTokens, Stop_provider_open, Resume_advanced;
           "finished run returns its MaxTokens answer again", MaxTokens, Stop_run_finished, Resume_regular;
           "finished run returns its EndTurn answer again to a stream", EndTurn, Stop_run_finished, Resume_streaming;
           "finished run returns its EndTurn answer again to Advanced", EndTurn, Stop_run_finished, Resume_advanced;
           "finished run returns its EndTurn answer again to a single turn", EndTurn, Stop_run_finished, Resume_single_turn {after_failure=false};
           "unknown stop with tool content remains rejected", Unknown "unknown-stop", Stop_provider_open, Resume_regular;
           "unmatched tool calls remain rejected with tool content", UnmatchedToolCalls, Stop_provider_open, Resume_regular]
        @ [ Alcotest.test_case
              "active Refusal with only unregistered tool content completes after admission"
              `Quick
              (test_terminal_stop_reason_owns_tool_content
                 ~only_unregistered_tools:true
                 ~stop_reason:Refusal
                 ~window:Stop_provider_open
                 Resume_regular)
          ; Alcotest.test_case
              "turn-closed Refusal with only unregistered tool content replays after admission"
              `Quick
              (test_terminal_stop_reason_owns_tool_content
                 ~only_unregistered_tools:true
                 ~stop_reason:Refusal
                 ~window:Stop_turn_closed
                 Resume_regular)
          ]
        @ List.concat_map (fun (label,window) ->
            [ Alcotest.test_case (label ^ " canonical terminal survives tool removal") `Quick
                (test_terminal_stop_reason_owns_tool_content
                   ~canonical_only:true ~surface_change:Remove_terminal_surface
                   ~stop_reason:Refusal ~window Resume_regular)
            ; Alcotest.test_case (label ^ " admission survives AfterTurn tool additions") `Quick
                (test_terminal_stop_reason_owns_tool_content
                   ~surface_change:Extend_terminal_surface
                   ~stop_reason:MaxTokens ~window Resume_regular)
            ])
            ["active",Stop_provider_open;
             "provider-closed",Stop_provider_closed;
             "turn-closed",Stop_turn_closed])
  ; ( "terminal resume"
    , [ Alcotest.test_case "single turn finishes a replay" `Quick
            (test_active_terminal_resumes_committed_checkpoint
               (Resume_single_turn {after_failure=false}))
      ; Alcotest.test_case "prior failure cannot close the next resumed root" `Quick
            (test_active_terminal_resumes_committed_checkpoint
               (Resume_single_turn {after_failure=true}))
      ; Alcotest.test_case
            "regular resumes collected terminal before provider close" `Quick
            (test_active_terminal_resumes_committed_checkpoint Resume_regular)
      ; Alcotest.test_case
            "streaming resumes collected terminal before provider close" `Quick
            (test_active_terminal_resumes_committed_checkpoint Resume_streaming)
      ; Alcotest.test_case
            "Advanced resumes collected terminal before provider close" `Quick
            (test_active_terminal_resumes_committed_checkpoint Resume_advanced)
      ; Alcotest.test_case "terminal resume rejects unknown stop" `Quick
            (test_active_terminal_resumes_committed_checkpoint
              ~case:(Invalid_terminal_stop (Types.Unknown "unknown-stop")) Resume_regular)
      ; Alcotest.test_case "terminal resume rejects unmatched tool calls" `Quick
            (test_active_terminal_resumes_committed_checkpoint
              ~case:(Invalid_terminal_stop Types.UnmatchedToolCalls) Resume_regular)
      ; Alcotest.test_case "terminal resume rejects empty tool stop" `Quick
            (test_active_terminal_resumes_committed_checkpoint
              ~case:(Invalid_terminal_stop Types.StopToolUse) Resume_regular)
      ; Alcotest.test_case "terminal resume runs pending OnStop" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Accepted_stop_hook Resume_regular)
      ; Alcotest.test_case "terminal resume propagates OnStop exception" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Raising_stop_hook Resume_regular)
      ; Alcotest.test_case "terminal resume rejects illegal OnStop decision" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Illegal_stop_hook Resume_regular)
      ; Alcotest.test_case "open provider repeats OnStop after interruption" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Replayed_stop_hook Resume_regular)
      ; Alcotest.test_case "closed provider reuses output decision without OnStop" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Provider_closed_stop_hook Resume_regular)
      ; Alcotest.test_case "terminal resume rejects stale collected counter" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Stale_terminal_counter Resume_regular)
      ; Alcotest.test_case "terminal resume rejects different collected content" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Different_terminal_content Resume_regular)
      ; Alcotest.test_case "terminal resume rejects persisted tool invocation" `Quick
            (test_active_terminal_resumes_committed_checkpoint ~case:Unexpected_terminal_invocation Resume_regular)
      ; Alcotest.test_case
            "terminal resume ignores current descriptor drift"
            `Quick
            test_agent_run_resumes_terminal_after_descriptor_drift
      ; Alcotest.test_case
            "terminal resume survives current tool removal"
            `Quick
            test_agent_run_resumes_terminal_after_tool_removal
      ; Alcotest.test_case
            "malformed terminal resume does not finalize its turn"
            `Quick
            test_settled_malformed_terminal_topology_does_not_finalize_turn
      ; Alcotest.test_case
            "terminal durability failure is typed and non-retryable"
            `Quick
            test_terminal_durability_failure_is_typed_non_retryable
      ; Alcotest.test_case
            "stale checkpoint terminal settlement survives removal and drift"
            `Quick
            test_agent_run_replays_stale_checkpoint_terminal_settlement
      ] )
  ]
