open Alcotest
open Llm_provider
open Types
open Test_anthropic_input_token_count_fixture

let test_binding_controls_completion_only () =
  let cfg = Provider_config.make ~kind:Anthropic ~model_id:"claude-sonnet-5-5"
      ~base_url:"https://api.anthropic.com" ~api_key:"fixture" ~max_tokens:64
      ~enable_thinking:true () in
  let build cfg =
    Backend_anthropic.build_request_artifact_with_thinking_control
      ~anthropic_thinking_control:(Some Capabilities.Anthropic_adaptive_between_tools)
      ~config:cfg ~messages:[msg User [Text "hello"]] ()
    |> Result.get_ok |> Backend_anthropic.request_payload
  in
  let body = build cfg in
  let open Yojson.Safe.Util in
  check string "adaptive requests recover only invalid thinking" "drop_block"
    (Yojson.Safe.from_string body |> member "thinking" |> member "block_binding"
     |> member "prefix_mismatch_behavior" |> to_string);
  let headers = Backend_anthropic.request_headers ~body
      ["Anthropic-Beta", "existing-beta"; "x-test", "retained"] in
  check (option string) "existing beta retained with required beta"
    (Some "existing-beta,thinking-binding-controls-2026-08-01")
    (List.assoc_opt "anthropic-beta" headers);
  let without_switch =
    Agent_core_test_deps.with_env Backend_anthropic.drop_block_env_var "false" (fun () ->
      build cfg)
  in
  check bool "measurement switch withholds block_binding" false
    (List.mem_assoc "block_binding"
       (Yojson.Safe.from_string without_switch |> member "thinking" |> to_assoc));
  check (option string) "no binding beta without block_binding"
    (Some "existing-beta")
    (List.assoc_opt "Anthropic-Beta"
       (Backend_anthropic.request_headers ~body:without_switch
          ["Anthropic-Beta", "existing-beta"]));
  let disabled = build {cfg with enable_thinking = Some false; reasoning_effort = None} in
  check bool "between_tools does not send forbidden binding" false
    (List.mem_assoc "block_binding"
       (Yojson.Safe.from_string disabled |> member "thinking" |> to_assoc));
  let count = Backend_anthropic.build_count_tokens_request
      ~config:{cfg with enable_thinking = None} ~messages:[msg User [Text "hello"]] () in
  check (list (pair string string)) "count request adds no beta" []
    (Backend_anthropic.request_headers ~body:count [])
;;

let test_gemini_admission_selects_exact_fit () =
  check
    bool
    "Gemini is measured before dispatch"
    true
    (Count_tokens_sync.supports_completion_request_measurement
       (gemini_config "https://generativelanguage.googleapis.com/v1beta"))
;;

let test_prepared_measure_admit_dispatch () =
  let (result, fit, dispatched), _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = config ~max_context:512 base_url in
    let prepared =
      Complete.prepare_request
        ~config:cfg
        ~messages
        ~tools:[ tool ]
        ~trace_context:[ "x-agent-core-trace", "prepared-ssot" ]
        ()
    in
    let measured =
      match Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) with
      | Ok measured -> measured
      | Error _ -> fail "expected prepared request measurement"
    in
    let max_context_tokens =
      match Complete.resolve_context_limit prepared with
      | Ok limit -> limit
      | Error _ -> fail "expected resolved context limit"
    in
    let admitted =
      match Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured with
      | Ok admitted -> admitted
      | Error _ -> fail "expected prepared request admission"
    in
    let fit = Complete.admitted_fit admitted in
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
    let result =
      (Complete.complete_admitted ~sw ~net ~transport admitted ~call_window:unbounded_window ()).Llm_provider.Completion_outcome.result
    in
    result, fit, !dispatched
  in
  (match result with
   | Ok actual ->
     check string "response" "accepted" (Types.visible_text_of_response actual)
   | Error _ -> fail "expected admitted dispatch success");
  check int "measured input" 321 fit.Complete.input_tokens;
  check int "reserved output" 64 fit.reserved_output_tokens;
  check int "declared context" 512 fit.max_context_tokens;
  match dispatched with
  | None -> fail "admitted request was not dispatched"
  | Some request ->
    check string "same model" "input-count-fixture" request.config.model_id;
    check int "same messages" (List.length messages) (List.length request.messages);
    check int "same tools" 1 (List.length request.tools);
    check
      (option string)
      "same trace projection"
      (Some "prepared-ssot")
      (List.assoc_opt "x-agent-core-trace" request.config.headers)
;;

let test_prepared_context_overflow_is_typed () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":500}|}
    @@ fun ~sw ~net ~base_url ->
    let prepared =
      Complete.prepare_request
        ~config:(config ~max_context:512 base_url)
        ~messages
        ~tools:[ tool ]
        ()
    in
    match Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) with
    | Error _ -> fail "expected prepared request measurement"
    | Ok measured ->
      (match Complete.resolve_context_limit prepared with
       | Error _ -> fail "expected resolved context limit"
       | Ok max_context_tokens ->
         Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured)
  in
  match result with
  | Error
      (Complete.Context_window_exceeded
         { input_tokens = 500; reserved_output_tokens = 64; max_context_tokens = 512 }) ->
    ()
  | Ok _ | Error _ -> fail "expected typed prepared context overflow"
;;

let test_prepared_admission_resolves_catalog_context_limit () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = { (config base_url) with model_id = "claude-sonnet-5" } in
    let expected =
      Option.bind (Provider_config.capabilities_for_config_model cfg) (fun capabilities ->
        capabilities.Capabilities.max_context_tokens)
      |> Option.get
    in
    let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
    let measured =
      Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) |> Result.get_ok
    in
    let max_context_tokens = Complete.resolve_context_limit prepared |> Result.get_ok in
    Complete.admit_request ~now_unix_s:0 ~max_context_tokens measured, expected
  in
  match result with
  | Error _, _ -> fail "catalog-backed context admission unexpectedly failed"
  | Ok admitted, expected ->
    check
      int
      "catalog context is the admission limit"
      expected
      (Complete.admitted_fit admitted).max_context_tokens
;;

(* Loopback server that counts every request it receives into [posts] and,
   unlike [with_mock], never awaits a captured promise. That makes it safe to
   drive code that is expected to issue no request at all: a zero-request run
   cannot block on an unresolved promise. In these fixtures the only server-bound
   request the code under test can make is the [/count_tokens] measurement (the
   completion itself uses the injected [transport], not the network), so [posts]
   observes the number of [/count_tokens] round-trips. *)
let with_post_counter f =
  let posts = Atomic.make 0 in
  let result =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let port = fresh_port () in
    let handler _conn _request body =
      ignore (Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) : string);
      Atomic.incr posts;
      Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"input_tokens":321}|} ()
    in
    let socket =
      Eio.Net.listen
        net
        ~sw
        ~backlog:4
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
    f ~sw ~net ~base_url
  in
  result, Atomic.get posts
;;

(* Transport that flips [dispatched] if the completion is ever dispatched. An
   unknown context limit must fail admission before either path runs. *)
let dispatch_tripwire dispatched =
  Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
      (fun _ ->
        dispatched := true;
        { Llm_transport.response = Ok response; latency_ms = None })
  ; complete_stream =
      (fun ?on_telemetry:_ ~on_event:_ _ ->
        dispatched := true;
        Ok response)
  })
;;

let serving_constraint ?expires_at_unix_s () =
  let source_kind =
    match expires_at_unix_s with
    | Some _ -> Serving_constraint.Probe
    | None -> Serving_constraint.Declaration
  in
  Serving_constraint.make
    ~source_kind
    ~source_ref:"probe://incident/2793"
    ~checked_at_unix_s:0
    ~confidence:Serving_constraint.High
    ?expires_at_unix_s
    ~accepted_through:524298
    ~rejected_from:524299
    ()
  |> Result.get_ok
;;

let constrained_capabilities base constraint_ =
  { base with Capabilities.serving_constraint = Some constraint_ }
;;

let run_constrained_anthropic_count input_tokens =
  let response = Printf.sprintf {|{"input_tokens":%d}|} input_tokens in
  with_mock ~status:`OK ~response
  @@ fun ~sw ~net ~base_url ->
  let provider_config =
    config
      ~max_context:1048576
      ~model_capabilities_override:
        (constrained_capabilities
           Capabilities.anthropic_capabilities
           (serving_constraint ()))
      base_url
  in
  let dispatched = ref false in
  let transport = dispatch_tripwire dispatched in
  let result =
    Agent_core.Agent.run
      ~sw
      (build_admission_agent ~net ~provider_config ~transport ())
      "same exact provider request"
  in
  result, !dispatched
;;

let test_serving_constraint_uses_exact_provider_count () =
  let (accepted, accepted_dispatched), (_, _, accepted_body) =
    run_constrained_anthropic_count 524298
  in
  let (rejected, rejected_dispatched), (_, _, rejected_body) =
    run_constrained_anthropic_count 524299
  in
  check
    string
    "the measured provider request is byte-identical"
    accepted_body
    rejected_body;
  (match accepted with
   | Ok _ -> check bool "accepted observation dispatches" true accepted_dispatched
   | Error error -> fail (Agent_core.Error.to_string error));
  match rejected with
  | Error
      (Agent_core.Error.Api
         (Retry.InputCapacity
            { reason =
                Retry.Serving_constraint_rejected
                  (Serving_constraint.Input_rejected
                     { input_tokens = 524299
                     ; accepted_through = 524298
                     ; rejected_from = 524299
                     })
            ; _
            })) ->
    check bool "rejected observation is zero-dispatch" false rejected_dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "rejected exact token observation was dispatched"
;;

let test_stale_serving_constraint_fails_before_measurement () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let provider_config =
      config
        ~max_context:1048576
        ~model_capabilities_override:
          (constrained_capabilities
             Capabilities.anthropic_capabilities
             (serving_constraint ~expires_at_unix_s:1 ()))
        base_url
    in
    Agent_core.Agent.run
      ~sw
      (build_admission_agent
         ~net
         ~provider_config
         ~transport:(dispatch_tripwire dispatched)
         ())
      "stale evidence"
  in
  (match result with
   | Error
       (Agent_core.Error.Api
          (Retry.InputCapacity
             { reason =
                 Retry.Serving_constraint_rejected (Serving_constraint.Evidence_expired _)
             ; _
             })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "stale serving evidence was admitted");
  check int "stale evidence makes no count request" 0 posts;
  check bool "stale evidence makes no completion request" false !dispatched
;;

let test_serving_evidence_at_admission ~stream () =
  let valid = 0 and expires = 1 in
  let run ~after_body ~after_count ~expected_counts ~expect_completion =
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock (float_of_int valid);
    let counted = ref 0 in
    let on_count _ =
      incr counted;
      Eio_mock.Clock.set_time clock (float_of_int after_count)
    in
    let serialization_executor : Agent_core.Agent.serialization_executor =
      { run = (fun serialize ->
          let value = serialize () in
          Eio_mock.Clock.set_time clock (float_of_int after_body);
          value) }
    in
    let result, sent =
      with_admitted_http_mock ~stream ~on_count
      @@ fun ~sw ~net ~base_url ->
      let pc =
        config ~max_context:1048576
          ~model_capabilities_override:
            (constrained_capabilities Capabilities.anthropic_capabilities
               (serving_constraint ~expires_at_unix_s:expires ()))
          base_url
      in
      let agent =
        Agent_core.Agent.create ~net ~serialization_executor
          ~media_store:(Agent_core.History.Memory_store.create ())
          ~config:(agent_config_of_provider pc)
          ~options:{ Agent_core.Agent.default_options with provider_config = Some pc }
          ~context_fit_admission:Agent_core.Agent.Require_exact_fit ()
      in
      if stream then Agent_core.Agent.run_stream ~sw ~clock ~on_event:ignore agent "measure"
      else Agent_core.Agent.run ~sw ~clock agent "measure"
    in
    check int "count requests" expected_counts !counted;
    check bool "completion requested" expect_completion (Option.is_some sent);
    match result with
    | Ok _ when expect_completion -> ()
    | Error (Agent_core.Error.Api
               (Retry.InputCapacity
                  { reason = Retry.Serving_constraint_rejected
                      (Serving_constraint.Evidence_expired { now_unix_s; expires_at_unix_s }); _ }))
      when not expect_completion ->
      check int "evidence expired exactly at admission" expires now_unix_s;
      check int "original expiry retained" expires expires_at_unix_s
    | Error e -> fail (Agent_core.Error.to_string e)
    | Ok _ -> fail "completed on expired evidence"
  in
  run ~after_body:valid ~after_count:valid ~expected_counts:1 ~expect_completion:true;
  run ~after_body:valid ~after_count:expires ~expected_counts:1 ~expect_completion:false;
  run ~after_body:expires ~after_count:expires ~expected_counts:0 ~expect_completion:false
;;

let test_unmeasurable_constraint_fails_typed_without_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let dispatched = ref false in
  let provider_config =
    { (config
         ~kind:Provider_config.OpenAI_compat
         ~max_context:1048576
         ~model_capabilities_override:
           (constrained_capabilities
              Capabilities.openai_compat_chat_capabilities
              (serving_constraint ()))
         "not-used")
      with
      response_format = Off
    }
  in
  let result =
    Agent_core.Agent.run
      ~sw
      (build_admission_agent
         ~net:(Eio.Stdenv.net env)
         ~provider_config
         ~transport:(dispatch_tripwire dispatched)
         ())
      "provider-native measurement is unavailable"
  in
  (match result with
   | Error
       (Agent_core.Error.Api
          (Retry.InputCapacity { reason = Retry.Token_measurement_unavailable _; _ })) ->
     ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "unmeasurable constrained request was dispatched");
  check bool "unmeasurable constraint is zero-dispatch" false !dispatched
;;

(* Regression for #2678: [Pipeline_stage_route.dispatch_sync] /
   [dispatch_stream] resolve the context limit (pure, no network) before they
   [measure_request] (the [/count_tokens] POST), so a pre-knowable
   [Context_limit_unknown] surfaces without a wasted round-trip.

   These two tests drive the REAL production dispatch path via
   [Agent_core.Agent.run] / [Agent_core.Agent.run_stream] (both route through
   [Pipeline_stage_route]); they do NOT reconstruct the resolve/measure/admit
   sequence inline. That is what makes them guard the production ordering: the
   model has no catalog row and the config carries no [~max_context], so resolve
   fails, and with the shipped order no request reaches the server ([posts] = 0)
   and the tripwire transport never dispatches.

   Counterfactual: revert the order in [Pipeline_stage_route] so [measure_request]
   runs before [resolve_context_limit]. The measurement then POSTs to
   [/count_tokens] before the (still failing) resolve, [posts] reaches 1, and the
   [posts = 0] assertion goes red. The typed error is identical in both orders
   (resolve fails either way), so [posts] is the discriminating observation for
   the reorder. The sync and stream cases guard the two independent call sites
   the production fix touched. *)
let expect_unknown_limit_failure label result =
  match result with
  | Error
      (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = "max_context"; _ }))
    -> ()
  | Error error -> fail (label ^ ": " ^ Agent_core.Error.to_string error)
  | Ok _ -> fail (label ^ ": expected unknown-context-limit failure before measurement")
;;

let test_resolve_before_measure_skips_count_roundtrip () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let agent =
      build_admission_agent
        ~net
        ~provider_config:(config base_url)
        ~transport:(dispatch_tripwire dispatched)
        ()
    in
    Agent_core.Agent.run ~sw agent "resolve before measuring"
  in
  expect_unknown_limit_failure "sync" result;
  check bool "unknown limit must not dispatch (sync)" false !dispatched;
  check int "no /count_tokens round-trip for an unknown limit (sync)" 0 posts
;;

let test_resolve_before_measure_skips_count_roundtrip_stream () =
  let dispatched = ref false in
  let result, posts =
    with_post_counter
    @@ fun ~sw ~net ~base_url ->
    let agent =
      build_admission_agent
        ~net
        ~provider_config:(config base_url)
        ~transport:(dispatch_tripwire dispatched)
        ()
    in
    Agent_core.Agent.run_stream
      ~sw
      ~on_event:(fun _ -> ())
      agent
      "resolve before measuring"
  in
  expect_unknown_limit_failure "stream" result;
  check bool "unknown limit must not dispatch (stream)" false !dispatched;
  check int "no /count_tokens round-trip for an unknown limit (stream)" 0 posts
;;

let test_serialization_admission_validates_before_io () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let cfg =
    config ~request_path:"/v1/responses" ~max_concurrent_requests:0 unreachable_base_url
  in
  let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
  match Complete.admit_request_body ~stream:false prepared with
  | Error (Http_error.AcceptRejected { reason = detail }) ->
    check bool "validation identifies local config" true (String.length detail > 0);
    check
      bool
      "invalid request never creates an admission lane"
      true
      (Option.is_none (Provider_admission.snapshot_for ~config:cfg))
  | Ok _ | Error _ -> fail "invalid prepared request must fail before provider I/O"
;;

let test_measurement_uses_provider_admission () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":321}|}
    @@ fun ~sw ~net ~base_url ->
    let cfg = config ~max_context:512 ~max_concurrent_requests:1 base_url in
    let prepared = Complete.prepare_request ~config:cfg ~messages ~tools:[ tool ] () in
    let result = Complete.measure_request ~sw ~net ~next_stage:unbounded_completion (serialize_sync prepared) in
    result, Provider_admission.snapshot_for ~config:cfg
  in
  match result with
  | Error _, _ -> fail "admitted measurement unexpectedly failed"
  | Ok _, None -> fail "measurement bypassed provider admission"
  | Ok _, Some snapshot ->
    check int "declared measurement bound" 1 snapshot.Slot_scheduler.max_slots;
    check int "measurement permit returned" 0 snapshot.active
;;

let test_invalid_count_response_is_provider_parse_failure () =
  let result, _captured =
    with_mock ~status:`OK ~response:{|{"unexpected":true}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let transport =
      Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync =
          (fun _ -> fail "malformed count response must block completion dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ ->
            fail "malformed count response must block streaming dispatch")
      })
    in
    let agent = build_admission_agent ~net ~provider_config ~transport () in
    Agent_core.Agent.run_detailed ~sw agent "malformed count response"
  in
  match result with
  | Error
      { Agent_core.Agent.error =
          Agent_core.Error.Api
            (Retry.InvalidRequest { reason = Retry.Json_parse_error; _ })
      ; provider_failure =
          Some
            { Agent_core.Provider_failure_attribution.evidence = Response_parse
            ; ownership = Agent_core.Provider_failure_attribution.Unclassified
            ; binding = Some _
            }
      } -> ()
  | Error detailed -> fail (Agent_core.Error.to_string detailed.error)
  | Ok _ -> fail "malformed provider count response must fail"
;;

let test_unsupported_provider_blocks_sync_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider_config =
    { (config ~kind:Provider_config.OpenAI_compat ~max_context:512 "not-used") with
      response_format = Types.Off
    }
  in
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
  match Agent_core.Agent.run ~sw agent "require exact fit" with
  | Error (Agent_core.Error.Api (Retry.InvalidRequest _)) ->
    check bool "unsupported measurement blocks sync dispatch" false !dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "unsupported measurement must fail before sync dispatch"
;;

let test_unsupported_provider_blocks_stream_dispatch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider_config =
    { (config ~kind:Provider_config.OpenAI_compat ~max_context:512 "not-used") with
      response_format = Types.Off
    }
  in
  let dispatched = ref false in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
    ; complete_stream =
        (fun ?on_telemetry:_ ~on_event:_ _ ->
          dispatched := true;
          Ok response)
    })
  in
  let agent = build_admission_agent ~net ~provider_config ~transport () in
  match Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "require exact fit" with
  | Error (Agent_core.Error.Api (Retry.InvalidRequest _)) ->
    check bool "unsupported measurement blocks stream dispatch" false !dispatched
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "unsupported measurement must fail before stream dispatch"
;;

let test_missing_output_ceiling_precedes_io () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let cfg =
    { (config "not a URL") with
      model_id = "request-measurement-missing-output-ceiling"
    ; max_tokens = None
    }
  in
  match
    Count_tokens_sync.measure_completion_request
      ~sw
      ~net:(Eio.Stdenv.net env)
      (completion_request cfg)
  with
  | Error
      (Count_tokens_sync.Output_token_resolution_failed
         Types.Required_output_token_ceiling_missing) -> ()
  | Ok _ | Error _ -> fail "expected typed output-token failure before count I/O"
;;

let suites =
  [ ( "admission before dispatch"
    , [ test_case
            "prepared measure admit dispatch"
            `Quick
            test_prepared_measure_admit_dispatch
      ; test_case
            "prepared context overflow is typed"
            `Quick
            test_prepared_context_overflow_is_typed
      ; test_case
            "prepared admission resolves catalog context limit"
            `Quick
            test_prepared_admission_resolves_catalog_context_limit
      ; test_case
            "resolve before measure skips count round-trip"
            `Quick
            test_resolve_before_measure_skips_count_roundtrip
      ; test_case
            "resolve before measure skips count round-trip (stream)"
            `Quick
            test_resolve_before_measure_skips_count_roundtrip_stream
      ; test_case
            "serving boundary uses exact provider count"
            `Quick
            test_serving_constraint_uses_exact_provider_count
      ; test_case
            "stale serving evidence is zero-I/O"
            `Quick
            test_stale_serving_constraint_fails_before_measurement
      ; test_case "sync checks probe expiry after serialization and measurement" `Quick
            (test_serving_evidence_at_admission ~stream:false)
      ; test_case "stream checks probe expiry after serialization and measurement" `Quick
            (test_serving_evidence_at_admission ~stream:true)
      ; test_case
            "unmeasurable serving constraint is typed zero-dispatch"
            `Quick
            test_unmeasurable_constraint_fails_typed_without_dispatch
      ; test_case
            "serialization admission validates before I/O"
            `Quick
            test_serialization_admission_validates_before_io
      ; test_case
            "measurement uses provider admission"
            `Quick
            test_measurement_uses_provider_admission
      ; test_case
            "binding controls use the adaptive completion wire only"
            `Quick
            test_binding_controls_completion_only
      ; test_case
            "invalid count response is provider parse failure"
            `Quick
            test_invalid_count_response_is_provider_parse_failure
      ; test_case
            "unsupported provider blocks sync dispatch"
            `Quick
            test_unsupported_provider_blocks_sync_dispatch
      ; test_case
            "unsupported provider blocks stream dispatch"
            `Quick
            test_unsupported_provider_blocks_stream_dispatch
      ; test_case
            "Gemini admission measures before dispatch"
            `Quick
            test_gemini_admission_selects_exact_fit
      ; test_case
            "missing output ceiling precedes I/O"
            `Quick
            test_missing_output_ceiling_precedes_io
      ] )
  ]
