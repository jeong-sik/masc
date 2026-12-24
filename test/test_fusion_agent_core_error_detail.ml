open Masc

let () = Mirage_crypto_rng_unix.use_default ()

let test_prefixes_attributed_provider_error () =
  let detail =
    Fusion_agent_core.provider_error_detail ~runtime_id:"ollama_cloud.kimi-k2-6"
      "Provider 'ollama_cloud' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout"
  in
  Alcotest.(check string)
    "runtime id prefixed without rewriting provider label"
    "ollama_cloud.kimi-k2-6: Provider 'ollama_cloud' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout"
    detail
;;

let test_prefixes_unattributed_provider_error () =
  let detail =
    Fusion_agent_core.provider_error_detail ~runtime_id:"ollama_cloud.minimax-m3"
      "HTTP 503 from provider"
  in
  Alcotest.(check string)
    "runtime context prefixed"
    "ollama_cloud.minimax-m3: HTTP 503 from provider"
    detail
;;

let test_keeps_already_runtime_scoped_error () =
  let detail =
    Fusion_agent_core.provider_error_detail ~runtime_id:"ollama_cloud.minimax-m3"
      "ollama_cloud.minimax-m3: Provider 'ollama_cloud' timeout phase=http_operation"
  in
  Alcotest.(check string)
    "already runtime scoped"
    "ollama_cloud.minimax-m3: Provider 'ollama_cloud' timeout phase=http_operation"
    detail
;;

let test_panel_failure_detail_prefixes_runtime_context () =
  let detail =
    Fusion_agent_core.panel_failure_detail ~runtime_id:"ollama_cloud.kimi-k2-6"
      (Fusion_types.Provider_error
         "Provider 'ollama_cloud' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout")
  in
  Alcotest.(check string)
    "panel failure detail"
    "ollama_cloud.kimi-k2-6: Provider 'ollama_cloud' timeout phase=http_operation: HTTP operation exceeded wall-clock timeout"
    detail
;;

let test_panel_failure_yojson_rejects_bare_string_shapes () =
  (* Both used to decode. `String "Empty_response" also invented the detail
     "empty response", which no producer ever sent. *)
  let rejects label json =
    match Fusion_types.panel_failure_of_yojson json with
    | Error _ -> ()
    | Ok failure ->
      Alcotest.failf "%s decoded as %s" label
        (Fusion_types.show_panel_failure failure)
  in
  rejects "bare Empty_response" (`String "Empty_response");
  rejects "bare Timeout" (`String "Timeout");
  (* An [`Int] in the float slot was accepted for hand-written records and
     earlier wire. *)
  rejects "Invalid_timeout_s carrying an Int"
    (`List [ `String "Invalid_timeout_s"; `Int 3 ])
;;

let test_panel_failure_yojson_round_trips_current_shapes () =
  let check_round_trip label failure =
    let json = Fusion_types.panel_failure_to_yojson failure in
    match Fusion_types.panel_failure_of_yojson json with
    | Ok actual ->
      Alcotest.(check string)
        label
        (Fusion_types.show_panel_failure failure)
        (Fusion_types.show_panel_failure actual)
    | Error err -> Alcotest.failf "%s failed to decode: %s" label err
  in
  check_round_trip "timeout" Fusion_types.Timeout;
  check_round_trip "provider error"
    (Fusion_types.Provider_error "Provider 'runtime': quota");
  check_round_trip "empty response"
    (Fusion_types.Empty_response "empty response (stop_reason=max_tokens)");
  check_round_trip "invalid max output tokens"
    (Fusion_types.Invalid_max_output_tokens 0);
  (* Every constructor must decode what it encodes. [Bridge_error] had an
     encoder arm and no decoder arm, so a stored bridge failure failed to
     read back. *)
  check_round_trip "bridge error" (Fusion_types.Bridge_error "bootstrap failed");
  check_round_trip "invalid structured response"
    (Fusion_types.Invalid_structured_response "not an object");
  check_round_trip "invalid timeout" (Fusion_types.Invalid_timeout_s 0.5);
  check_round_trip "unknown route" (Fusion_types.Unknown_route "fusion-judge");
  Alcotest.(check bool)
    "detail empty response serializes as tagged payload, not legacy string"
    true
    (Yojson.Safe.equal
       (`List
         [ `String "Empty_response"
         ; `String "empty response (stop_reason=max_tokens)"
         ])
       (Fusion_types.panel_failure_to_yojson
          (Fusion_types.Empty_response "empty response (stop_reason=max_tokens)")))
;;

let test_tool_observer_captures_actual_call_and_failure () =
  Eio_main.run @@ fun _env ->
  let actor = Fusion_types.Panel_actor "skeptic (claude)" in
  let observer = Fusion_agent_core.create_tool_observer ~actor in
  let bus = Fusion_agent_core.tool_observer_event_bus observer in
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"web-1"
      ~turn:2
      ~schedule:
        { planned_index = 1
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Serial
        }
      ~completion:Agent_core.Tool_contract.Continue_after_success
  in
  let event payload =
    { Agent_core.Event_bus.meta =
        Agent_core.Event_bus.mk_envelope
          ~event_id:(Agent_core.Event_bus.payload_kind payload)
          ~correlation_id:"fusion-test"
          ~run_id:"fusion-test-run"
          ()
    ; payload
    }
  in
  let input_text = String.make 1200 'x' in
  Agent_core.Event_bus.publish bus
    (event
       (Agent_core.Event_bus.ToolCalled
          { invocation
          ; agent_name = "skeptic (claude)"
          ; tool_name = "masc_web_search"
          ; input = `Assoc [ "query", `String input_text ]
          }));
  Agent_core.Event_bus.publish bus
    (event
       (Agent_core.Event_bus.ToolCompleted
          { invocation
          ; agent_name = "skeptic (claude)"
          ; tool_name = "masc_web_search"
          ; output =
              Error
                { Agent_core.Types.message = "provider refused"
                ; recoverable = false
                ; error_class = Some Agent_core.Types.Deterministic
                }
          }));
  match Fusion_agent_core.finish_tool_observer observer with
  | { Fusion_types.observed_actors = [ Fusion_types.Panel_actor observed_actor ]
    ; events =
        [ Fusion_types.Tool_called called
        ; Fusion_types.Tool_completed completed
        ]
    ; dropped_events = 0
    ; gaps = []
    } ->
    Alcotest.(check string) "observed actor retained" "skeptic (claude)"
      observed_actor;
    Alcotest.(check string) "exact tool name" "masc_web_search" called.tool_name;
    Alcotest.(check bool) "large input is explicitly truncated" true
      called.input.truncated;
    Alcotest.(check bool) "source byte count exceeds preview" true
      (called.input.bytes > String.length called.input.text);
    (match completed.completion with
     | Fusion_types.Tool_trace_failed failure ->
       Alcotest.(check string) "failure output" "provider refused"
         failure.output.text;
       Alcotest.(check bool) "recoverability retained" false failure.recoverable;
       Alcotest.(check bool) "typed error class retained" true
         (failure.error_class = Some Fusion_types.Trace_deterministic)
     | Fusion_types.Tool_trace_succeeded _ ->
       Alcotest.fail "failed Tool completion was flattened to success")
  | trace ->
    Alcotest.failf "expected called+completed ledger, got %d event(s)"
      (List.length trace.events)
;;

let () =
  Alcotest.run
    "Fusion_agent_core_error_detail"
    [ ( "provider attribution"
      , [ Alcotest.test_case
            "prefixes attributed provider error"
            `Quick
            test_prefixes_attributed_provider_error
        ; Alcotest.test_case
            "prefixes unattributed provider error"
            `Quick
            test_prefixes_unattributed_provider_error
        ; Alcotest.test_case
            "keeps already runtime-scoped error"
            `Quick
            test_keeps_already_runtime_scoped_error
        ; Alcotest.test_case
            "panel failure detail prefixes runtime context"
            `Quick
            test_panel_failure_detail_prefixes_runtime_context
        ; Alcotest.test_case
            "panel failure yojson rejects bare string shapes"
            `Quick
            test_panel_failure_yojson_rejects_bare_string_shapes
        ; Alcotest.test_case
            "panel failure yojson round-trips current shapes"
            `Quick
            test_panel_failure_yojson_round_trips_current_shapes
        ; Alcotest.test_case
            "tool observer captures actual call and failure"
            `Quick
            test_tool_observer_captures_actual_call_and_failure
        ] )
    ]
;;
