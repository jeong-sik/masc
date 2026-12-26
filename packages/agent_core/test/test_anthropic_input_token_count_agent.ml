open Alcotest
open Llm_provider
open Types
open Test_anthropic_input_token_count_fixture

let thinking_catalog anthropic_thinking_control =
  let contents =
    Printf.sprintf
      {|
[[models]]
model_id = "frozen-catalog-model"
base = "anthropic"
anthropic_thinking_control = "%s"
max_context_tokens = 512
max_output_tokens = 64
|}
      anthropic_thinking_control
  in
  match Model_catalog.of_toml_string ~source:"frozen admitted body test" contents with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let with_preserved_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Llm_provider.Catalog_snapshot.publish previous) f
;;

let request_policy_catalog ~model_id ~base ~max_output_tokens ~replay ~thinking =
  let contents = Printf.sprintf
      {|[[models]]
model_id = "%s"
base = "%s"
max_context_tokens = 512
max_output_tokens = %d
reasoning_replay = "%s"
%s
|} model_id base max_output_tokens replay thinking in
  match Model_catalog.of_toml_string ~source:"request policy freeze test" contents with
  | Ok catalog -> catalog
  | Error detail -> fail detail
;;

let test_policy_is_frozen_before_measurement ~stream () =
  with_preserved_catalog @@ fun () ->
  let catalog_a = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:64 ~replay:"preserve_always"
      ~thinking:{|anthropic_thinking_control = "adaptive_default"|} in
  let catalog_b = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:16 ~replay:"no_replay"
      ~thinking:{|anthropic_thinking_control = "always_adaptive"|} in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog_a))));
  let counted = ref None in
  let (result, expected_source), dispatched =
    with_admitted_http_mock ~stream ~on_count:(fun body -> counted := Some body)
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config ~max_context:512 base_url) with model_id = "frozen-catalog-model"
      ; enable_thinking = Some true; response_format = Off } in
    let expected_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
    let prepared = Complete.prepare_request ~config:cfg ~messages () in
    let serialized = Complete.admit_request_body ~stream prepared |> Result.get_ok in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog_b))));
    let fresh_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
    check bool "catalog change really changes the unfrozen replay contract" false
      (Types.Reasoning_source.equal expected_source fresh_source);
    let next_stage = if stream then Complete.Stream
        { admission_window = unbounded_window; first_event_timeout_s = None }
      else unbounded_completion in
    let measured = Complete.measure_request ~sw ~net ~next_stage serialized |> Result.get_ok in
    let admitted = Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured |> Result.get_ok in
    check int "count reserves the generation's original output ceiling" 64
      (Complete.admitted_fit admitted).reserved_output_tokens;
    let result = if stream then
        (Complete.complete_stream_admitted ~sw ~net admitted ~admission_window:unbounded_window
          ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
      else (Complete.complete_admitted ~sw ~net admitted ~call_window:unbounded_window ()).Llm_provider.Completion_outcome.result in
    result, expected_source
  in
  let response = match result with Ok response -> response | Error _ -> fail "frozen request failed" in
  let actual_source = Option.bind response.telemetry (fun telemetry -> telemetry.reasoning_source) in
  check bool "response carries the request's original reasoning source" true
    (match actual_source with Some source -> Types.Reasoning_source.equal source expected_source | None -> false);
  let open Yojson.Safe.Util in
  let counted = Option.get !counted |> Yojson.Safe.from_string in
  let dispatched = Option.get dispatched |> Yojson.Safe.from_string in
  check bool "count and generation keep the same original thinking policy" true
    (member "thinking" counted = `Assoc [ "type", `String "adaptive" ]
     && member "thinking" counted = member "thinking" dispatched);
  check int "frozen generation keeps its original max_tokens" 64
    (member "max_tokens" dispatched |> to_int)
;;

let test_catalog_reload_cannot_underreserve_output () =
  with_preserved_catalog @@ fun () ->
  let catalog ceiling = request_policy_catalog ~model_id:"frozen-catalog-model" ~base:"anthropic"
      ~max_output_tokens:ceiling ~replay:"preserve_always" ~thinking:"" in
  (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 64)))));
  let (), dispatched = with_admitted_http_mock ~stream:false ~input_tokens:480
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config ~max_context:512 base_url) with model_id = "frozen-catalog-model"; response_format = Off } in
    let serialized = Complete.prepare_request ~config:cfg ~messages () |> serialize_sync in
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 16)))));
    let measured = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion serialized |> Result.get_ok in
    match Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured with
    | Error (Complete.Context_window_exceeded fit) ->
      check int "input count" 480 fit.input_tokens;
      check int "the output reservation remains 64, not the new 16" 64 fit.reserved_output_tokens
    | Error _ -> fail "unexpected admission rejection"
    | Ok _ -> fail "480 input plus frozen 64 output exceeds 512" in
  check bool "the oversized request is never dispatched" true (dispatched = None)
;;

let test_response_policy_survives_catalog_reload ~stream () =
  with_preserved_catalog @@ fun () ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  List.iter (fun kind ->
    List.iter (fun known ->
      List.iter (fun override ->
        let base = match kind with
          | Provider_config.Anthropic -> "anthropic" | Kimi -> "kimi"
          | OpenAI_compat -> "openai_chat" | Ollama -> "ollama"
          | Gemini -> "gemini" | Glm -> "glm" in
        let catalog ~known ~replay ~context =
          let model = if known then "policy-response-model" else "unrelated-model" in
          let thinking = match kind with
            | Provider_config.Anthropic -> {|anthropic_thinking_control = "adaptive_default"|}
            | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> "" in
          let contents = Printf.sprintf {|[[models]]
model_id = "%s"
provider_name = "policy-response-provider"
base = "%s"
max_context_tokens = %d
max_output_tokens = 64
reasoning_replay = "%s"
%s
|} model base context replay thinking in
          match Model_catalog.of_toml_string ~source:"response policy freeze test" contents with
          | Ok catalog -> catalog | Error detail -> fail detail in
        let original = catalog ~known ~replay:"preserve_always" ~context:512 in
        let replacement = catalog ~known:(not known) ~replay:"no_replay" ~context:1024 in
        (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (original))));
        let declared = { (Capabilities.capabilities_of_kind kind) with
          max_context_tokens = Some 256; max_output_tokens = Some 48 } in
        let cfg = Provider_config.make ~kind ~provider_id:"policy-response-provider"
            ~model_id:"policy-response-model" ~base_url:"https://provider.invalid"
            ~max_tokens:48 ~reasoning_uncontrolled:true
            ?model_capabilities_override:(if override then Some declared else None) () in
        let expected_capabilities = Provider_config.capabilities_for_config_model cfg in
        let expected_thinking = Provider_config.anthropic_thinking_control cfg in
        let expected_context = Option.bind expected_capabilities (fun caps -> caps.Capabilities.max_context_tokens) in
        let expected_source = Reasoning_dialect.reasoning_source_for_provider_config cfg |> Result.get_ok in
        let invoke (request : Llm_transport.completion_request) =
          (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (replacement))));
          check bool "prepared lookup preserves presence and absence" true
            (Provider_config.capabilities_for_config_model request.config = expected_capabilities);
          check bool "prepared thinking policy preserves presence and absence" true
            (Provider_config.anthropic_thinking_control request.config = expected_thinking);
          check bool "caller override stays explicit" true
            (request.config.model_capabilities_override = cfg.model_capabilities_override);
          check bool "freezing a matching request is idempotent" true
            (Provider_config.freeze_for_request request.config == request.config);
          let other_kind = match kind with
            | Provider_config.Anthropic -> Provider_config.Kimi
            | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> Provider_config.Anthropic in
          List.iter (fun (rebound, fresh) ->
            check bool "a different kind, provider or model does not inherit the old lookup" true
              (Provider_config.capabilities_for_config_model rebound
               = Provider_config.capabilities_for_config_model fresh))
            [ ({ request.config with model_id = "other-model" }, { cfg with model_id = "other-model" })
            ; ({ request.config with provider_id = Some "other-provider" }, { cfg with provider_id = Some "other-provider" })
            ; ({ request.config with kind = other_kind }, { cfg with kind = other_kind }) ];
          Ok response
        in
        let transport : Llm_transport.t =
          Llm_provider.Llm_transport.custom ({ complete_sync = (fun request -> { response = invoke request; latency_ms = None })
          ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ request -> invoke request) }) in
        let result = if stream then
            (Complete.complete_stream ~sw ~net ~transport ~config:cfg
              ~messages:[msg User [Text "hello"]] ~on_event:(fun _ -> ()) ()).Llm_provider.Completion_outcome.result
          else (Complete.complete ~sw ~net ~transport ~config:cfg ~messages:[msg User [Text "hello"]] ()).Llm_provider.Completion_outcome.result in
        let result = match result with Ok result -> result | Error _ -> fail "injected completion failed" in
        let telemetry = match result.telemetry with Some telemetry -> telemetry | None -> fail "response has no telemetry" in
        check (option int) "response retains the prepared context declaration"
          expected_context telemetry.effective_context_window;
        check bool "response reasoning source belongs to the prepared policy" true
          (match telemetry.reasoning_source with
           | Some source -> Types.Reasoning_source.equal expected_source source
           | None -> false)) [false;true]) [false;true])
    Provider_config.all_provider_kinds
;;

let test_admitted_body_is_frozen_across_catalog_mutation () =
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect
    ~finally:(fun () ->
      Llm_provider.Catalog_snapshot.publish previous_catalog)
    (fun () ->
       (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((thinking_catalog "adaptive_default")))));
       let observations = ref [] in
       let (result, admitted_evidence, fresh_serialization), completion_body =
         with_admitted_http_mock ~stream:false
         @@ fun ~sw ~net ~base_url ->
         let cfg =
           { (config ~max_context:512 base_url) with
             model_id = "frozen-catalog-model"
           ; enable_thinking = Some true
           ; tool_choice = Some Auto
           ; response_format = Off
           }
         in
         let prepared = Complete.prepare_request ~config:cfg ~messages () in
         let admitted_evidence =
           match
             Completion_attempt.final_request
               ~stream:false ~admitted_body:None ~config:cfg ~messages ~tools:[]
           with
           | Ok evidence -> evidence
           | Error (Http_error.AcceptRejected { reason }) -> fail reason
           | Error _ -> fail "initial frozen-body serialization failed"
         in
         let serialized =
           match Complete.admit_request_body ~stream:false prepared with
           | Ok serialized -> serialized
           | Error (Http_error.AcceptRejected { reason }) -> fail reason
           | Error _ -> fail "initial frozen-body admission failed"
         in
         let measured = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion serialized |> Result.get_ok in
         let admitted =
           Complete.admit_request ~now_unix_s:0 ~max_context_tokens:512 measured
           |> Result.get_ok
         in
         (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((thinking_catalog "always_adaptive")))));
         let fresh_serialization =
           Completion_attempt.final_request
               ~stream:false ~admitted_body:None ~config:cfg ~messages ~tools:[]
         in
         let result =
           (Complete.complete_admitted
             ~sw
             ~net
             ~request_wire_observer:(fun observation ->
               observations := observation :: !observations;
               Ok ())
             admitted
             ~call_window:unbounded_window
             ()).Llm_provider.Completion_outcome.result
         in
         result, admitted_evidence, fresh_serialization
       in
       (* The mutation has to change something, or freezing the body proves
          nothing. It used to change validity: a manual_budget row carrying a
          thinking_budget became an error under always_adaptive. #34801 removed
          budgets, so the mutation now changes the body instead --
          always_adaptive omits the thinking field adaptive_default emits. That
          difference is what makes the digest check below meaningful. *)
       (match fresh_serialization with
        | Error _ ->
          fail "catalog mutation broke fresh serialization instead of changing it"
        | Ok fresh ->
          check
            bool
            "catalog mutation changes what a fresh serialization would send"
            false
            (Agent_core_sha256.equal
               fresh.Complete_common.body_sha256
               admitted_evidence.Complete_common.body_sha256));
       (match result with
        | Ok _ -> ()
        | Error _ -> fail "frozen admitted body was reserialized before dispatch");
       match completion_body with
       | None -> fail "frozen admitted body did not reach completion dispatch"
       | Some body ->
         check
           int
           "frozen admission bytes"
           (String.length admitted_evidence.Complete_common.body)
           (String.length body);
         check
           string
           "frozen admission digest"
           (Agent_core_sha256.to_hex admitted_evidence.body_sha256)
           (Agent_core_sha256.hex body);
         check_pre_dispatch_serialization
           ~label:"frozen admitted body"
           ~body
           !observations)
;;

let test_agent_route_uses_prepared_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun request ->
            dispatched := Some request;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ request ->
            dispatched := Some request;
            Ok response)
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "measure this exact turn" in
    result, !dispatched
  in
  match result with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok actual, None ->
    check string "response" "accepted" (Types.visible_text_of_response actual);
    fail "Agent route did not dispatch the admitted request"
  | Ok actual, Some request ->
    check string "response" "accepted" (Types.visible_text_of_response actual);
    check string "agent dispatch model" "input-count-fixture" request.config.model_id;
    check int "agent dispatch messages" 1 (List.length request.messages)
;;

let test_agent_stream_route_uses_prepared_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ request ->
            dispatched := Some request;
            Ok response)
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "stream" in
    result, !dispatched
  in
  match result with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, None -> fail "Agent stream route did not dispatch the admitted request"
  | Ok actual, Some request ->
    check string "stream response" "accepted" (Types.visible_text_of_response actual);
    check string "stream dispatch model" "input-count-fixture" request.config.model_id;
    check int "stream dispatch messages" 1 (List.length request.messages)
;;

let run_admitted_agent_observer ~stream =
  let observations = ref [] in
  let (result, observations), completion_body =
    with_admitted_http_mock ~stream
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let agent =
      build_admission_agent
        ~net
        ~provider_config
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        ()
    in
    let result =
      if stream
      then
        Agent_core.Agent.run_stream
          ~sw
          ~on_event:(fun _ -> ())
          agent
          "observe admitted stream serialization"
      else Agent_core.Agent.run ~sw agent "observe admitted sync serialization"
    in
    result, !observations
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  match completion_body with
  | None -> fail "admitted Agent path did not reach completion dispatch"
  | Some body -> body, observations
;;

let test_agent_admitted_sync_observer_sees_dispatched_body () =
  let body, observations = run_admitted_agent_observer ~stream:false in
  check_pre_dispatch_serialization ~label:"Agent.run admitted" ~body observations
;;

let test_agent_admitted_stream_observer_sees_dispatched_body () =
  let body, observations = run_admitted_agent_observer ~stream:true in
  check_pre_dispatch_serialization ~label:"Agent.run_stream admitted" ~body observations
;;

let test_agent_projection_is_shared_by_measurement_and_dispatch () =
  let projection_calls = ref 0 in
  let (result, dispatched), (_, _, measured_body) =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref None in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun request ->
            dispatched := Some request;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      })
    in
    let hydrated = msg User [ Text "hydrated artifact payload" ] in
    let media_store = Agent_core.History.Memory_store.create () in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~transport
        ~model_input_projection:(fun history ->
          incr projection_calls;
          match Agent_core.History.to_wire_messages media_store history with
          | Ok provider_messages ->
            Ok (Agent_core.Agent.one_request (provider_messages @ [ hydrated ]))
          | Error error -> Error (Agent_core.Error.Media error))
        ()
    in
    let result = Agent_core.Agent.run ~sw agent "canonical input" in
    result, !dispatched
  in
  match result, dispatched with
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, None -> fail "projected request was not dispatched"
  | Ok _, Some request ->
    check int "projection is applied exactly once" 1 !projection_calls;
    check int "dispatch receives projected messages" 2 (List.length request.messages);
    check
      string
      "measurement and dispatch share exact request"
      (Backend_anthropic.build_count_tokens_request
         ~config:request.config
         ~messages:request.messages
         ~tools:request.tools
         ())
      measured_body
;;

let run_failing_projection projection =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let provider_config = config ~max_context:512 unreachable_base_url in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
    })
  in
  let agent =
    build_admission_agent
      ~net:(Eio.Stdenv.net env)
      ~provider_config
      ~transport
      ~model_input_projection:projection
      ()
  in
  Agent_core.Agent.run ~sw agent "canonical input"
;;

(* The projection's own error reaches the caller unchanged. It used to be
   rewrapped as [HookExecutionFailed { hook_name = "model_input_projection" }],
   which renamed whatever the projection had decided -- a per-candidate
   capacity bound became a hook defect -- and nothing ever read the hook name
   back. *)
let check_projection_failure expected = function
  | Error error ->
    check string "the projection's own error survives" expected
      (Agent_core.Error.to_string error)
  | Ok _ -> fail "failed projection must abort the turn"
;;

let test_agent_projection_failure_passes_its_own_error_through () =
  let refusal =
    Agent_core.Error.Api
      (Llm_provider.Retry.ContextOverflow
         { message = "artifact unavailable"; limit = None })
  in
  run_failing_projection (fun _ -> Error refusal)
  |> check_projection_failure (Agent_core.Error.to_string refusal)
;;

let test_agent_projection_exception_is_typed () =
  let exception_ = Failure "projection exploded" in
  run_failing_projection (fun _ -> raise exception_)
  |> check_projection_failure
       (Agent_core.Error.to_string
          (Agent_core.Error.Internal (Printexc.to_string exception_)))
;;

let test_agent_count_preflight_uses_completion_timeout () =
  let (result, dispatched), _captured =
    with_mock_env ~response_delay_s:1.0 ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~clock ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      })
    in
    let agent =
      build_admission_agent ~body_timeout_s:0.02 ~net ~provider_config ~transport ()
    in
    let result = Agent_core.Agent.run ~sw ~clock agent "bounded count preflight" in
    result, !dispatched
  in
  match result, dispatched with
  (* The phase this pins is Wall_clock, not Http_operation. What the test is about is
     unchanged — the preflight is bounded by the completion timeout and no completion
     dispatch happens — but the label for a body_timeout_s breach moved, and the
     codebase's own definitions say the new one is the accurate label:
     http_error.mli documents Wall_clock as the "whole operation wall-clock
     deadline", and documents Http_operation as the connect/headers
     phase and contrasts it explicitly with the body phase, and the breach reports
     "body_timeout_s total deadline exceeded". Http_operation for a body deadline was
     the older, contradictory labelling. *)
  | ( Error
        (Agent_core.Error.Provider
           (Llm_provider.Error.Timeout
              { timeout_phase = Some Llm_provider.Http_error.Wall_clock; _ }))
    , false ) -> ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "stalled count preflight must time out before completion dispatch"
;;

let test_agent_overflow_blocks_dispatch () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = None })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "overflow" in
    result, !dispatched
  in
  match result with
  | Error (Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ })), false ->
    ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "overflowed prepared request must not dispatch"
;;

let test_kimi_agent_overflow_blocks_dispatch () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = kimi_config ~max_context:512 base_url in
    let dispatched = ref false in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ ->
            dispatched := true;
            { Llm_transport.response = Ok response; latency_ms = None })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    let result = Agent_core.Agent.run ~sw agent "overflow" in
    result, !dispatched
  in
  match result with
  | Error (Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ })), false ->
    ()
  | Error error, _ -> fail (Agent_core.Error.to_string error)
  | Ok _, _ -> fail "overflowed Kimi request must not dispatch"
;;

let suites =
  [ ( "agent routes"
    , [ test_case
            "Agent route uses prepared admission"
            `Quick
            test_agent_route_uses_prepared_admission
      ; test_case
            "Agent stream route uses prepared admission"
            `Quick
            test_agent_stream_route_uses_prepared_admission
      ; test_case
            "Agent admitted sync observes dispatched serialization"
            `Quick
            test_agent_admitted_sync_observer_sees_dispatched_body
      ; test_case
            "Agent admitted stream observes dispatched serialization"
            `Quick
            test_agent_admitted_stream_observer_sees_dispatched_body
      ; test_case
            "admitted body is frozen across catalog mutation"
            `Quick
            test_admitted_body_is_frozen_across_catalog_mutation
      ; test_case "sync policy is frozen before token measurement" `Quick
            (test_policy_is_frozen_before_measurement ~stream:false)
      ; test_case "stream policy is frozen before token measurement" `Quick
            (test_policy_is_frozen_before_measurement ~stream:true)
      ; test_case "catalog reload cannot underreserve frozen output" `Quick
            test_catalog_reload_cannot_underreserve_output
      ; test_case "sync responses retain provider policy including absent lookups" `Quick
            (test_response_policy_survives_catalog_reload ~stream:false)
      ; test_case "stream responses retain provider policy including absent lookups" `Quick
            (test_response_policy_survives_catalog_reload ~stream:true)
      ; test_case
            "Agent projection is shared by measurement and dispatch"
            `Quick
            test_agent_projection_is_shared_by_measurement_and_dispatch
      ; test_case
            "Agent projection failure is typed"
            `Quick
            test_agent_projection_failure_passes_its_own_error_through
      ; test_case
            "Agent projection exception is typed"
            `Quick
            test_agent_projection_exception_is_typed
      ; test_case
            "Agent count preflight uses completion timeout"
            `Quick
            test_agent_count_preflight_uses_completion_timeout
      ; test_case
            "Agent overflow blocks dispatch"
            `Quick
            test_agent_overflow_blocks_dispatch
      ; test_case
            "Kimi Agent overflow blocks dispatch"
            `Quick
            test_kimi_agent_overflow_blocks_dispatch
      ] )
  ]
