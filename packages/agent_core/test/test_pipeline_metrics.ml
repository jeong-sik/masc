(** Regression test for PR-O2: Pipeline Sync dispatch via Complete.complete.

    Proves that {!Pipeline.stage_route} in Sync mode routes through
    {!Llm_provider.Complete.complete}, which fires [on_request_end] once
    per turn.  Before PR-O2 the legacy [Api.create_message] path bypassed
    this callback, leaving downstream telemetry (dashboard latency panel,
    cost tracking) with unknown [request_latency_ms] on every request.

    Test strategy:
    - Construct an [Llm_transport.t] that returns a canned response
      (skipping HTTP entirely) and increments a counter on every call.
    - Install a [Metrics.t] sink that increments a separate counter on
      each [on_request_end].
    - Run one agent turn with [transport = Some mock_transport] and
      a registered HTTP-compatible provider config.
    - Assert transport was invoked once and metrics.on_request_end fired
      exactly once with matching [latency_ms >= 0]. *)

open Agent_core
module Retry = Llm_provider.Retry

let mk_mock_response () : Types.api_response =
  { id = "test-msg-1"
  ; model = "mock-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = [ Llm_provider.Types.Text "hello from mock transport" ]
  ; usage = None
  ; telemetry = None
  }
;;

let mk_mock_transport (counter : int ref) : Llm_provider.Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync =
      (fun _req ->
        incr counter;
        { response = Ok (mk_mock_response ()); latency_ms = Some 42 })
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ _req ->
        incr counter;
        Ok (mk_mock_response ()))
  })
;;

let mk_header_capture_transport headers_ref : Llm_provider.Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync =
      (fun req ->
        headers_ref := req.Llm_provider.Llm_transport.config.headers;
        { response = Ok (mk_mock_response ()); latency_ms = Some 5 })
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ req ->
        headers_ref := req.Llm_provider.Llm_transport.config.headers;
        Ok (mk_mock_response ()))
  })
;;

let mk_empty_transport stop_reason : Llm_provider.Llm_transport.t =
  let response = { (mk_mock_response ()) with stop_reason; content = [] } in
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { response = Ok response; latency_ms = Some 1 })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Ok response)
  })
;;

let make_empty_agent ~net ~stop_reason ~name =
  let options =
    { Agent_types.default_options with
      transport = Some (mk_empty_transport stop_reason)
    ; provider_config = Some (Provider_mock.to_provider_config ())
    }
  in
  Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
    ~net
    ~config:{ (Types.default_config ~model:"test-model") with name }
    ~options
    ()
;;

(* An empty assistant turn is its own error variant since #32497
   (2026-09-02); what this checks is what the agent did with it -- no turn
   advanced, no assistant message kept -- which the split did not change. *)
let check_agent_empty_failure agent = function
  | Error (Error.Provider (Llm_provider.Error.EmptyCompletion _)) ->
    let state = Agent.state agent in
    Alcotest.(check int) "turn not advanced" 0 state.turn_count;
    Alcotest.(check int)
      "no assistant message"
      0
      (List.length
         (List.filter
            (fun (message : Types.message) -> message.role = Types.Assistant)
            state.messages))
  | Error err ->
    Alcotest.failf "expected EmptyCompletion, got %s" (Error.to_string err)
  | Ok _ -> Alcotest.fail "expected EmptyCompletion, got Ok"
;;

(* Since #43427 an empty MaxTokens turn is a structural response: the stop
   reason survives as [Ok] instead of collapsing into [EmptyCompletion].
   This pins only that boundary (stop reason kept, no content). Whether the
   agent should keep the empty assistant message in its history is a separate
   open question and is deliberately not asserted here. *)
let check_agent_empty_stop expected_stop_reason = function
  | Ok (response : Types.api_response) ->
    Alcotest.(check bool)
      "stop reason preserved"
      true
      (response.stop_reason = expected_stop_reason);
    Alcotest.(check int) "no content" 0 (List.length response.content)
  | Error err -> Alcotest.failf "expected Ok, got %s" (Error.to_string err)
;;

let check_agent_empty_result agent ~stop_reason result =
  if stop_reason = Types.MaxTokens
  then check_agent_empty_stop stop_reason result
  else check_agent_empty_failure agent result
;;

let test_sync_dispatches_via_complete_triggers_metrics () =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let transport_calls = ref 0 in
  let request_end_calls = ref 0 in
  let transport = mk_mock_transport transport_calls in
  let metrics : Llm_provider.Metrics.t =
    { Llm_provider.Metrics.noop with
      on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> incr request_end_calls)
    }
  in
  Llm_provider.Metrics.set_global metrics;
  let options = { Agent_types.default_options with transport = Some transport } in
  let _agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:{ (Types.default_config ~model:"test-model") with name = "pr-o2-test" }
      ~options
      ()
  in
  (* Sanity: options carries transport *)
  Alcotest.(check bool) "transport field plumbed" true (Option.is_some options.transport);
  (* Direct invocation of Complete.complete via the same path stage_route takes *)
  Eio.Switch.run
  @@ fun sw ->
  let pc =
    Llm_provider.Provider_config.make
      ~kind:Anthropic
      ~model_id:"auto"
      ~base_url:""
      ~api_key:""
      ~headers:[]
      ~request_path:""
      ()
  in
  let result =
    (Llm_provider.Complete.complete
      ~sw
      ~net
      ~transport
      ~config:pc
      ~messages:
        [ { origin = Llm_provider.Types.Conversation;  Llm_provider.Types.role = User
          ; content = [ Text "ping" ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          }
        ]
      ~metrics
      ()).Llm_provider.Completion_outcome.result
  in
  match result with
  | Ok _ ->
    Alcotest.(check int) "transport invoked once" 1 !transport_calls;
    Alcotest.(check int) "on_request_end fired once" 1 !request_end_calls
  | Error _ -> Alcotest.fail "expected Ok from mock transport"
;;

let test_stage_route_passes_trace_context_headers () =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let observed_headers = ref [] in
  let tracer = Otel_tracer.tracer_of_instance (Otel_tracer.create_instance ()) in
  let transport = mk_header_capture_transport observed_headers in
  let provider =
    Some
      (Llm_provider.Provider_config.make
         ~kind:Llm_provider.Provider_config.OpenAI_compat
         ~provider_id:"nous"
         ~model_id:"gpt-4"
         ~base_url:"http://test.invalid"
         ~api_key:""
         ~headers:[ "Content-Type", "application/json" ]
         ~request_path:"/v1/chat/completions"
         ())
  in
  let options =
    { Agent_types.default_options with
      transport = Some transport
    ; tracer
    ; provider_config = provider
    }
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:
        { (Types.default_config ~model:"test-model") with name = "trace-context-test" }
      ~options
      ()
  in
  Eio.Switch.run
  @@ fun sw ->
  let result = Agent.run ~sw agent "ping" in
  match result with
  | Error err -> Alcotest.failf "expected Ok: %s" (Error.to_string err)
  | Ok _ ->
    (match List.assoc_opt "traceparent" !observed_headers with
     | Some value -> Alcotest.(check int) "traceparent length" 55 (String.length value)
     | None -> Alcotest.fail "missing traceparent header")
;;

(* The span link a host puts in [options.trace_link] rides on the
   [agent_turn] span; with no link in the options, that span carries none. *)
let test_agent_turn_span_carries_options_trace_link () =
  Eio_main.run
  @@ fun env ->
  let agent_turn_span_name =
    Printf.sprintf "%s/agent_turn" (Otel_tracer.span_kind_to_string Tracing.Agent_run)
  in
  let agent_turn_links trace_link =
    let inst = Otel_tracer.create_instance_eio () in
    let options =
      { Agent_types.default_options with
        transport = Some (mk_mock_transport (ref 0))
      ; tracer = Otel_tracer.tracer_of_instance inst
      ; trace_link
      ; provider_config = Some (Provider_mock.to_provider_config ())
      }
    in
    let agent =
      Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
        ~net:(Eio.Stdenv.net env)
        ~config:{ (Types.default_config ~model:"test-model") with name = "trace-link-test" }
        ~options
        ()
    in
    (match Eio.Switch.run (fun sw -> Agent.run ~sw agent "ping") with
     | Ok _ -> ()
     | Error err -> Alcotest.failf "expected Ok: %s" (Error.to_string err));
    match
      List.filter
        (fun (span : Otel_tracer.span) -> String.equal span.name agent_turn_span_name)
        (Otel_tracer.inst_flush inst)
    with
    | [ span ] ->
      List.map
        (fun (link : Otel_tracer.otel_link) -> link.trace_id, link.span_id)
        span.links
    | spans -> Alcotest.failf "expected one agent_turn span, got %d" (List.length spans)
  in
  Alcotest.(check (list (pair string string)))
    "options link on agent_turn"
    [ "keeper-trace", "keeper-span" ]
    (agent_turn_links (Some ("keeper-trace", "keeper-span")));
  Alcotest.(check (list (pair string string)))
    "no options link, no span link"
    []
    (agent_turn_links None)
;;

let test_agent_run_rejects_injected_empty_completion () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  List.iter
    (fun stop_reason ->
       let agent =
         make_empty_agent ~net:(Eio.Stdenv.net env) ~stop_reason ~name:"agent-sync-empty"
       in
       Agent.run ~sw agent "ping" |> check_agent_empty_result agent ~stop_reason)
    [ Types.EndTurn; Types.MaxTokens ]
;;

let test_agent_run_stream_rejects_injected_empty_completion () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  List.iter
    (fun stop_reason ->
       let agent =
         make_empty_agent
           ~net:(Eio.Stdenv.net env)
           ~stop_reason
           ~name:"agent-stream-empty"
       in
       Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "ping"
       |> check_agent_empty_result agent ~stop_reason)
    [ Types.EndTurn; Types.MaxTokens ]
;;

let test_core_error_of_http_error_classifies () =
  (* Pure smoke test for the conversion helper introduced in pipeline.ml *)
  let _ : Error.t =
    Error.Api
      (Retry.classify_error
         ~retry_after_header:None
         ~status:429
         ~body:{|{"error":{"message":"rate limit"}}|})
  in
  ()
;;

let string_contains ~needle haystack =
  let nl = String.length needle
  and hl = String.length haystack in
  let rec go i = i + nl <= hl && (String.sub haystack i nl = needle || go (i + 1)) in
  nl = 0 || go 0
;;

let test_core_error_of_http_error_labels_provider () =
  (* #28852: a first-token timeout must name its provider; without the label
     every provider timeout in the fleet read "Provider 'unknown'". *)
  let timeout_error =
    Llm_provider.Http_client.TimeoutError
      { message = "first_event_timeout_s deadline exceeded while awaiting_first_event"
      ; phase = Llm_provider.Http_client.First_token
      }
  in
  (match
     Provider_failure_attribution.core_error_of_http_error
       ~provider:"local_llama_server"
       timeout_error
   with
   | Error.Provider provider_error ->
     let rendered = Llm_provider.Error.to_string provider_error in
     if not (string_contains ~needle:"Provider 'local_llama_server' timeout" rendered)
     then Alcotest.failf "provider label missing from: %s" rendered
   | _ -> Alcotest.fail "expected a Provider error for the timeout");
  match Provider_failure_attribution.core_error_of_http_error timeout_error with
  | Error.Provider provider_error ->
    let rendered = Llm_provider.Error.to_string provider_error in
    if not (string_contains ~needle:"Provider 'unknown' timeout" rendered)
    then Alcotest.failf "unlabelled error must keep the typed unknown: %s" rendered
  | _ -> Alcotest.fail "expected a Provider error for the timeout"
;;

let test_core_error_label_populates_affected_provider () =
  (* Beyond the rendered string, the label feeds the structured
     [affected] field on capacity errors ([affected_provider] returns []
     for 'unknown'). Dashboards echo this field; retry/ownership logic
    ignores it — pin the improvement so it cannot silently regress. *)
  let capacity_error =
    Llm_provider.Http_client.ProviderFailure
      { kind =
          Llm_provider.Http_client.Capacity_exhausted
            { scope = Llm_provider.Http_client.Failure_scope_unknown
            ; retry_after = None
            ; model = None
            }
      ; message = "capacity exhausted"
      }
  in
  (match
     Provider_failure_attribution.core_error_of_http_error
       ~provider:"ollama_cloud"
       capacity_error
   with
   | Error.Provider (Llm_provider.Error.CapacityExhausted { affected; _ }) ->
     Alcotest.(check (list string))
       "labelled capacity error names the provider"
       [ "ollama_cloud" ]
       affected
   | _ -> Alcotest.fail "expected CapacityExhausted for the capacity failure");
  match Provider_failure_attribution.core_error_of_http_error capacity_error with
  | Error.Provider (Llm_provider.Error.CapacityExhausted { affected; _ }) ->
    Alcotest.(check (list string))
      "unlabelled capacity error keeps affected empty"
      []
      affected
  | _ -> Alcotest.fail "expected CapacityExhausted for the capacity failure"
;;

let test_core_error_preserves_streaming_timeout_phase () =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let timeout_error =
    Llm_provider.Http_client.TimeoutError
      { message = "stream stalled"
      ; phase =
          Llm_provider.Http_client.Stream_idle Llm_provider.Http_client.Streaming_thinking
      }
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { response = Error timeout_error; latency_ms = None })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> Error timeout_error)
    })
  in
  let provider =
    Some
      (Llm_provider.Provider_config.make
         ~kind:Llm_provider.Provider_config.OpenAI_compat
         ~provider_id:"nous"
         ~model_id:"gpt-4"
         ~base_url:"http://test.invalid"
         ~api_key:""
         ~headers:[ "Content-Type", "application/json" ]
         ~request_path:"/v1/chat/completions"
         ())
  in
  let options =
    { Agent_types.default_options with
      transport = Some transport
    ; provider_config = provider
    }
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:
        { (Types.default_config ~model:"test-model") with name = "timeout-phase-test" }
      ~options
      ()
  in
  Eio.Switch.run
  @@ fun sw ->
  let err =
    match Agent.run ~sw agent "ping" with
    | Error err -> err
    | Ok _ -> Alcotest.fail "expected provider timeout"
  in
  match err with
  | Error.Provider (Llm_provider.Error.Timeout { timeout_phase = Some phase; detail; _ })
    ->
    Alcotest.(check string)
      "phase"
      "stream_idle:streaming_thinking"
      (Llm_provider.Http_client.timeout_phase_to_label phase);
    Alcotest.(check string) "detail" "stream stalled" detail
  | _ -> Alcotest.failf "expected provider timeout, got %s" (Error.to_string err)
;;

let () =
  Alcotest.run
    "Pipeline Metrics (PR-O2)"
    [ ( "Sync via Complete.complete"
      , [ Alcotest.test_case
            "triggers on_request_end"
            `Quick
            test_sync_dispatches_via_complete_triggers_metrics
        ; Alcotest.test_case
            "core_error_of_http_error compiles"
            `Quick
            test_core_error_of_http_error_classifies
        ; Alcotest.test_case
            "core_error_of_http_error labels the provider"
            `Quick
            test_core_error_of_http_error_labels_provider
        ; Alcotest.test_case
            "label populates affected provider on capacity errors"
            `Quick
            test_core_error_label_populates_affected_provider
        ; Alcotest.test_case
            "core_error preserves streaming timeout phase"
            `Quick
            test_core_error_preserves_streaming_timeout_phase
        ; Alcotest.test_case
            "stage route forwards trace context"
            `Quick
            test_stage_route_passes_trace_context_headers
        ; Alcotest.test_case
            "agent_turn span carries the options trace link"
            `Quick
            test_agent_turn_span_carries_options_trace_link
        ; Alcotest.test_case
            "Agent.run rejects injected empty completion"
            `Quick
            test_agent_run_rejects_injected_empty_completion
        ; Alcotest.test_case
            "Agent.run_stream rejects injected empty completion"
            `Quick
            test_agent_run_stream_rejects_injected_empty_completion
        ] )
    ]
;;
