open Agent_core
open Test_pipeline_fixture

module Internal = Agent_core__

let test_terminal_disposition_retires_settled_provider_failure () =
  with_execution_test_dir "agent_core-agent-terminal-failure-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let checkpoint_count = ref 0 in
  let locator_persisted = ref false in
  let terminal_disposition = ref None in
  let responses =
    ref
      [ Ok
          (Provider_mock.tool_use_response
             ~tool_name:"durable_tool"
             ~tool_input:(`Assoc [])
             ()
             [])
      ; Error
          (Llm_provider.Http_error.AcceptRejected
             { reason = "provider failed after persisted checkpoint" })
      ]
  in
  let next_response () =
    match !responses with
    | response :: rest ->
      responses := rest;
      response
    | [] -> Alcotest.fail "provider failure fixture exhausted responses"
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun _request ->
          { Llm_provider.Llm_transport.response = next_response (); latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ())
    })
  in
  let tool =
    Tool.create
      ~name:"durable_tool"
      ~description:"settled before provider failure"
      ~parameters:[]
      (fun _input -> Ok { Types.content = "settled"; content_blocks = None; _meta = None })
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "terminal-provider-failure-test"
        }
      ~tools:[ tool ]
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        }
      ~checkpoint_sink:(fun _snapshot ->
        incr checkpoint_count;
        Ok ())
      ()
  in
  let execution_store =
    Agent.execution_store
      ~runtime
      ~dir
      ~on_scope_ready:(fun _locator ->
        locator_persisted := true;
        Ok ())
      ~on_terminal_disposition:(fun disposition ->
        terminal_disposition := Some disposition;
        Ok ())
      ()
  in
  (match Agent.run ~sw ~execution_store agent "run the tool" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "provider failure unexpectedly completed");
  Alcotest.(check bool) "locator persisted" true !locator_persisted;
  Alcotest.(check bool) "checkpoint persisted" true (!checkpoint_count > 0);
  check_terminal_disposition ~outcome:"failed" ~recovery:"retire" !terminal_disposition
;;

let test_terminal_disposition_sink_failure_fails_call () =
  with_execution_test_dir "agent_core-agent-terminal-sink-failure-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let callback_count = ref 0 in
  let response = Provider_mock.text_response "done" [] in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun _request ->
          { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
    })
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "terminal-sink-failure-test"
        }
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        }
      ()
  in
  let execution_store =
    Agent.execution_store
      ~runtime
      ~dir
      ~on_terminal_disposition:(fun _disposition ->
        incr callback_count;
        Error "injected persistence failure")
      ()
  in
  (match Agent.run ~sw ~execution_store agent "complete" with
   | Error (Error.Internal _) -> ()
   | Error error ->
     Alcotest.failf "terminal sink failure changed category: %s" (Error.to_string error)
   | Ok _ -> Alcotest.fail "terminal sink failure unexpectedly completed");
  Alcotest.(check int) "terminal sink called once" 1 !callback_count;
  Alcotest.(check bool)
    "terminal journal committed before sink failure"
    true
    (Eio.Path.is_file Eio.Path.(dir / "events.v1.commit"))
;;

let test_terminal_disposition_observes_cancellation () =
  with_execution_test_dir "agent_core-agent-terminal-cancel-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let terminal_disposition = ref None in
  let cancel () = raise (Eio.Cancel.Cancelled Exit) in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync = (fun _request -> cancel ())
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> cancel ())
    })
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "terminal-cancellation-test"
        }
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        }
      ()
  in
  let execution_store =
    Agent.execution_store
      ~runtime
      ~dir
      ~on_terminal_disposition:(fun disposition ->
        terminal_disposition := Some disposition;
        Ok ())
      ()
  in
  (match Agent.run ~sw ~execution_store agent "cancel" with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | exception exn ->
     Alcotest.failf "unexpected cancellation exception: %s" (Printexc.to_string exn)
   | Ok _ | Error _ -> Alcotest.fail "cancellation did not propagate");
  check_terminal_disposition ~outcome:"cancelled" ~recovery:"retire" !terminal_disposition
;;

let test_agent_run_reports_unknown_effect_for_operator_repair () =
  test_agent_run_resumes_tool_without_duplicate_effects ~settled:false ()
;;

let suites =
  [ ( "terminal disposition"
    , [ Alcotest.test_case
            "terminal disposition retires settled provider failure"
            `Quick
            test_terminal_disposition_retires_settled_provider_failure
      ; Alcotest.test_case
            "terminal disposition requires operator repair for unknown effect"
            `Quick
            test_agent_run_reports_unknown_effect_for_operator_repair
      ; Alcotest.test_case
            "terminal disposition sink failure fails call"
            `Quick
            test_terminal_disposition_sink_failure_fails_call
      ; Alcotest.test_case
            "terminal disposition observes cancellation"
            `Quick
            test_terminal_disposition_observes_cancellation
      ] )
  ]
