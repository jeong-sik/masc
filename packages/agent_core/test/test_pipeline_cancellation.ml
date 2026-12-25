open Agent_core
open Test_pipeline_fixture

module Internal = Agent_core__

module Internal_runtime = Internal.Execution_runtime
module Internal_codec = Internal.Execution_codec_executor
module Internal_writer = Internal.Execution_lane_writer
module Internal_scope = Internal.Execution_agent_scope

exception Native_parent_interrupt

type native_cancel_source = Parent_switch | Nested_context | Losing_race

type native_cancel_boundary = Before_callback | Provider_wait | Tool_effect

(* Raising Cancelled directly does not cancel the writer's parent context.
   Exercise real cancellation while the provider or a tool is in flight, then
   read the canonical journal after the caller has finished unwinding. *)
let test_native_parent_cancellation ?(resumed = false) ?(tracer = Tracing.null) source boundary () =
  with_execution_test_dir "agent_core-native-parent-cancel-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let locator = ref None in
  let terminal_dispositions = ref [] in
  let provider_calls = ref 0 in
  let tool_effects = ref 0 in
  let caller_binding = Eio.Fiber.create_key () in
  let interrupt_before_callback = ref None in
  let interrupted_publication_completed = ref false in
  let resume =
    if not resumed then None
    else
      let internal_runtime =
        match Internal_runtime.create ~sw ~domain_mgr:(Eio.Stdenv.domain_mgr env)
            ~domain_count:1 with
        | Ok runtime -> runtime
        | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
      in
      let codec = Internal_codec.of_runtime internal_runtime in
      let saved =
        match Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
          match Internal_scope.start ~writer ~agent_name:"native-parent-cancel" with
          | Ok scope -> Internal_scope.scope_locator_to_yojson
              (input_locator scope "wait for cancellation")
          | Error error -> Alcotest.fail (Internal_scope.error_to_string error)) with
        | Ok locator -> locator
        | Error error -> Alcotest.fail (Internal_writer.scope_failure_to_string error)
      in
      match Agent.execution_locator_of_yojson saved with
      | Ok locator -> Some (Agent.Resume_writer_exit_unproven locator)
      | Error detail -> Alcotest.fail detail
  in
  let execution_store =
    Agent.execution_store ~runtime ~dir ?resume
      ~on_scope_ready:(fun value ->
        locator := Some value;
        (match boundary with
         | Before_callback ->
           (match !interrupt_before_callback with
            | Some interrupt ->
              interrupt ();
              interrupted_publication_completed := true
            | None -> Alcotest.fail "pre-callback cancellation is not installed")
         | Provider_wait | Tool_effect -> ());
        Ok ())
      ~on_terminal_disposition:(fun disposition ->
        Eio.Fiber.check ();
        terminal_dispositions := disposition :: !terminal_dispositions;
        Ok ()) ()
  in
  let run ~sw interrupt =
    interrupt_before_callback := Some interrupt;
    let response () =
      incr provider_calls;
      Alcotest.(check bool) "provider retains the caller's fiber binding" true
        (Eio.Fiber.get caller_binding = Some ());
      Alcotest.(check bool) "provider retains its native scope" true
        (Option.is_some (Internal.Execution_context.agent_scope ()));
      match boundary with
      | Before_callback -> Alcotest.fail "pre-callback cancellation dispatched a provider"
      | Provider_wait ->
        interrupt ();
        Alcotest.fail "provider ignored cancellation"
      | Tool_effect ->
        Provider_mock.tool_use_response
          ~tool_name:"interrupted_effect" ~tool_input:(`Assoc []) () []
    in
    let transport : Llm_provider.Llm_transport.t =
      Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ ->
          { Llm_provider.Llm_transport.response=Ok (response ()); latency_ms=Some 0 })
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Ok (response ()))
      })
    in
    let tool = Tool.create ~name:"interrupted_effect"
        ~description:"Effect whose completion is interrupted" ~parameters:[]
        (fun _ ->
          incr tool_effects;
          Alcotest.(check bool) "tool retains the caller's fiber binding" true
            (Eio.Fiber.get caller_binding = Some ());
          Alcotest.(check bool) "tool retains its child execution authority" true
            (Option.is_some (Internal.Execution_context.child_scope_factory ()));
          interrupt ();
          Alcotest.fail "tool ignored cancellation")
    in
    let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env)
        ~config:{(Types.default_config ~model:"test-model") with name="native-parent-cancel"}
        ~tools:[tool]
        ~options:{Agent.default_options with transport=Some transport;tracer;
          provider_config=Some (Provider_mock.to_provider_config ())} ()
    in
    if resumed then Agent.set_state agent
        {(Agent.state agent) with messages=[Types.user_msg "wait for cancellation"]};
    match Eio.Fiber.with_binding caller_binding () (fun () ->
      Agent.run ~sw ~execution_store agent "wait for cancellation") with
    | Ok _ | Error _ -> Alcotest.fail "cancelled native call returned normally"
  in
  (match source with
   | Parent_switch ->
     (match Eio.Switch.run (fun call_sw ->
        run ~sw:call_sw (fun () ->
          Eio.Switch.fail call_sw Native_parent_interrupt;
          Eio.Fiber.yield ())) with
      | () -> Alcotest.fail "parent switch cancellation disappeared"
      | exception Native_parent_interrupt -> ())
   | Nested_context ->
     (match Eio.Cancel.sub (fun context ->
        run ~sw (fun () ->
          Eio.Cancel.cancel context Native_parent_interrupt;
          Eio.Fiber.yield ())) with
      | () -> Alcotest.fail "nested cancellation disappeared"
      | exception Eio.Cancel.Cancelled Native_parent_interrupt -> ())
   | Losing_race ->
     let started, notify_started = Eio.Promise.create () in
     Eio.Fiber.first
       (fun () -> run ~sw (fun () ->
          Eio.Promise.resolve notify_started ();
          Eio.Fiber.await_cancel ()))
       (fun () -> Eio.Promise.await started));
  Alcotest.(check int) "terminal callback runs exactly once" 1
    (List.length !terminal_dispositions);
  (match boundary with
   | Before_callback ->
     Alcotest.(check bool) "locator publication finishes before cancelled callback admission"
       true !interrupted_publication_completed
   | Provider_wait | Tool_effect -> ());
  let disposition = match !terminal_dispositions with
    | [disposition] -> disposition
    | _ -> Alcotest.fail "missing or repeated terminal disposition"
  in
  let recovery = match boundary with
    | Before_callback | Provider_wait -> "retire"
    | Tool_effect -> "operator_repair:effect_outcome_unknown"
  in
  check_terminal_disposition ~outcome:"cancelled" ~recovery (Some disposition);
  Alcotest.(check int) "provider dispatch follows admission"
    (match boundary with Before_callback -> 0 | Provider_wait | Tool_effect -> 1)
    !provider_calls;
  Alcotest.(check int) "tool effect is never repeated"
    (match boundary with Before_callback | Provider_wait -> 0 | Tool_effect -> 1) !tool_effects;
  (match resume, !locator with
   | None, Some _ -> ()
   | Some (Agent.Resume_writer_exit_unproven expected | Agent.Resume_after_writer_exit expected), Some actual ->
     Alcotest.(check bool) "resume preserves the admitted locator" true
       (Agent.execution_locator_to_yojson expected = Agent.execution_locator_to_yojson actual)
   | None, None | Some _, None -> Alcotest.fail "native locator was not published");
  let projection = match !locator with
    | None -> Alcotest.fail "native locator was not published"
    | Some locator ->
      (match Agent.open_execution_projection ~runtime ~dir locator with
       | Ok projection -> projection
       | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error))
  in
  let terminal = match Agent.read_execution_terminal projection with
    | Ok (Some terminal) -> terminal
    | Ok None -> Alcotest.fail "parent cancellation left an open native journal"
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  Alcotest.(check bool) "callback agrees with canonical terminal evidence" true
    (terminal.disposition = disposition);
  Alcotest.(check bool) "unknown effect keeps its admitted tool attempt"
    (boundary = Tool_effect) terminal.has_tool_attempts;
  Alcotest.(check int) "cancellation invents no settled tool result" 0
    (List.length terminal.settled_tool_results)
;;

let test_durable_cancelled_tool_emits_paired_bus_and_finished_observer () =
  with_execution_test_dir "agent_core-tool-cancel-observation-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let trace_path = Filename.temp_file "agent_core-cancel-trace-" ".jsonl" in
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists trace_path then Sys.remove trace_path);
  let trace = unwrap_raw_trace (Raw_trace.create ~path:trace_path ()) in
  let bus = Event_bus.create () in
  let subscription =
    Event_bus.subscribe
      ~filter:Event_bus.filter_tools_only
      ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:16 ~overflow:Drop_newest))
      bus
  in
  let locator = ref None in
  let terminal_disposition = ref None in
  let cancel_ref = ref (fun () -> ()) in
  let tool =
    Tool.create
      ~name:"cancelled_durable_tool"
      ~description:"cancels while running"
      ~parameters:[]
      (fun _ ->
         !cancel_ref ();
         Alcotest.fail "cancelled durable tool ignored cancellation")
  in
  let responses = ref [ durable_tool_response [ "cancel-id", "cancelled_durable_tool", `Assoc [] ] ] in
  let next () =
    match !responses with
    | response :: rest ->
      responses := rest;
      Ok response
    | [] -> Alcotest.fail "cancel provider fixture exhausted"
  in
  let transport =
    Llm_provider.Llm_transport.custom
      { complete_sync = (fun _ -> { Llm_provider.Llm_transport.response = next (); latency_ms = None })
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> next ())
      }
  in
  let agent =
    Agent.create
      ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~tools:[ tool ]
      ~config:{ (Types.default_config ~model:"test-model") with name = "durable-cancel-observation" }
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; event_bus = Some bus
        ; raw_trace = Some trace
        ; provider_config = Some (Provider_mock.to_provider_config ())
        }
      ()
  in
  let store =
    Agent.execution_store
      ~runtime
      ~dir
      ~on_scope_ready:(fun value ->
        locator := Some value;
        Ok ())
      ~on_terminal_disposition:(fun disposition ->
        terminal_disposition := Some disposition;
        Ok ())
      ()
  in
  (match
     Eio.Cancel.sub (fun context ->
       cancel_ref := (fun () ->
         Eio.Cancel.cancel context Native_parent_interrupt;
         Eio.Fiber.yield ());
       Agent.run ~sw ~execution_store:store agent "cancel during tool")
   with
   | exception Eio.Cancel.Cancelled Native_parent_interrupt -> ()
   | exception exn ->
     Alcotest.failf "unexpected cancellation exception: %s" (Printexc.to_string exn)
   | Ok _ | Error _ -> Alcotest.fail "cancelled durable run returned normally");
  check_terminal_disposition
    ~outcome:"cancelled"
    ~recovery:"operator_repair:effect_outcome_unknown"
    !terminal_disposition;
  let live_events = Event_bus.drain subscription in
  let count_tool_events events =
    List.fold_left
      (fun (called, completed_err) (event : Event_bus.event) ->
         match event.payload with
         | ToolCalled _ -> called + 1, completed_err
         | ToolCompleted { output = Error _; _ } -> called, completed_err + 1
         | ToolCompleted { output = Ok _; _ }
         | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _
         | AgentFailed _ | AgentCancelled _ | TurnStarted _ | TurnReady _ | TurnCompleted _
         | ElicitationCompleted _
         | ToolApprovalCompleted _ | InferenceTelemetry _ | Custom _ ->
           called, completed_err)
      (0, 0)
      events
  in
  let live_called, live_completed_err = count_tool_events live_events in
  Alcotest.(check int) "durable cancel emits one live ToolCalled" 1 live_called;
  Alcotest.(check int)
    "durable cancel emits one live error ToolCompleted"
    1
    live_completed_err;
  let projection =
    match Agent.open_execution_projection ~runtime ~dir (Option.get !locator) with
    | Ok projection -> projection
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  let projected_events =
    match
      Agent.Execution_projection.read_tool_observations
        projection
        ~after:(Agent.Execution_projection.beginning_cursor projection)
        ~limit:1024
        ()
    with
    | Ok page -> List.map (fun (o : Agent.Execution_projection.tool_observation) -> o.event) page.observations
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  let proj_called, proj_completed_err = count_tool_events projected_events in
  Alcotest.(check int) "canonical projection records one ToolCalled" 1 proj_called;
  Alcotest.(check int)
    "canonical projection records one error ToolCompleted"
    1
    proj_completed_err;
  let records = unwrap_raw_trace (Raw_trace.read_all ~path:trace_path ()) in
  let finished_errors =
    List.filter
      (fun (r : Raw_trace.record) ->
         r.record_type = Raw_trace.Tool_execution_finished && r.tool_error = Some true)
      records
  in
  Alcotest.(check int)
    "durable cancel invokes on_tool_execution_finished once with is_error=true"
    1
    (List.length finished_errors)
;;

let suites =
  [ ( "cancellation"
    , [ Alcotest.test_case
            "durable cancelled tool emits paired error ToolCompleted and finished observer"
            `Quick
            test_durable_cancelled_tool_emits_paired_bus_and_finished_observer
      ; Alcotest.test_case
            "parent switch cancellation commits native terminal"
            `Quick
            (test_native_parent_cancellation Parent_switch Provider_wait)
      ; Alcotest.test_case
            "cancellation before fresh callback commits native terminal"
            `Quick
            (test_native_parent_cancellation Parent_switch Before_callback)
      ; Alcotest.test_case
            "cancellation before resumed callback commits native terminal"
            `Quick
            (test_native_parent_cancellation ~resumed:true Parent_switch Before_callback)
      ; Alcotest.test_case
            "nested cancellation retains the caller context"
            `Quick
            (test_native_parent_cancellation Nested_context Provider_wait)
      ; Alcotest.test_case
            "losing provider race commits native terminal"
            `Quick
            (test_native_parent_cancellation Losing_race Provider_wait)
      ; Alcotest.test_case
            "parent cancellation preserves unknown tool effects"
            `Quick
            (test_native_parent_cancellation Parent_switch Tool_effect)
      ; Alcotest.test_case
            "tracer failure preserves real nested provider cancellation"
            `Quick
            (test_native_parent_cancellation ~tracer:failing_scope_observer
              Nested_context Provider_wait)
      ; Alcotest.test_case
            "tracer failure preserves real cancelled tool uncertainty"
            `Quick
            (test_native_parent_cancellation ~tracer:failing_scope_observer
              Parent_switch Tool_effect)
      ] )
  ]
