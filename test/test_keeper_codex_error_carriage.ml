(* Pins the typed carriage of every Codex app-server client error variant.
   The census (test_keeper_rotation_eligibility_census)
   pins what each agent-core class does in the rotation loop; this test pins
   which class each client error lands in, so the boundary cannot silently
   fall back to [Internal] for a provider-side failure. *)

module Map = Masc.Keeper_codex_runtime.For_testing

let class_of (err : Agent_core.Error.t) =
  match err with
  | Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; _ }) ->
    "config:" ^ field
  | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow _) ->
    "api:context_overflow"
  | Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
        { reason = Agent_core.Retry.Request_body_refused_by_provider _; _ }) ->
    "api:invalid_request:request_body_refused"
  | Agent_core.Error.Api (Agent_core.Retry.Timeout _) -> "api:timeout"
  | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> "provider:auth"
  | Agent_core.Error.Provider (Llm_provider.Error.HardQuota _) -> "provider:hard_quota"
  | Agent_core.Error.Provider (Llm_provider.Error.RateLimit _) -> "provider:rate_limit"
  | Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError { kind = Llm_provider.Http_error.End_of_file; _ }) ->
    "provider:network:end_of_file"
  | Agent_core.Error.Provider
      (Llm_provider.Error.NetworkError { kind = Llm_provider.Http_error.Unknown; _ }) ->
    "provider:network:unknown"
  | Agent_core.Error.Provider (Llm_provider.Error.ProviderUnavailable _) ->
    "provider:unavailable"
  | Agent_core.Error.Provider
      (Llm_provider.Error.CapacityExhausted { scope = Llm_provider.Http_error.Failure_scope_provider; _ }) ->
    "provider:capacity"
  | Agent_core.Error.Provider (Llm_provider.Error.ParseError _) ->
    "provider:parse_error"
  | Agent_core.Error.Provider
      (Llm_provider.Error.ProviderReportedError { error_type; _ }) ->
    "provider:reported:" ^ Option.value error_type ~default:"?"
  | Agent_core.Error.Provider (Llm_provider.Error.UnknownVariant _) ->
    "provider:unknown_variant"
  | Agent_core.Error.Internal _ -> "internal"
  (* A MASC error rides the carrier, so the class is the constructor it
     carries, not the sentence the carrier's message renders. *)
  | Agent_core.Error.Internal_carried _ as carried ->
    (match Keeper_internal_error.classify_masc_internal_error carried with
     | Some internal ->
       "masc:" ^ Keeper_internal_error.kind_of_masc_internal_error internal
     | None ->
       (match Keeper_provider_refusal.of_core_error carried with
        | Some (Keeper_provider_refusal.Spawn_refused _) -> "provider_refusal:spawn_refused"
        | Some (Keeper_provider_refusal.Key_refused _) -> "provider_refusal:key_refused"
        | Some (Keeper_provider_refusal.Account_busy _) -> "provider_refusal:account_busy"
        | None ->
          (match Masc.Keeper_required_tools.of_core_error carried with
           | Some { reason = Installed_client_keeps_native_tools _; _ } ->
             "required_tools:installed_client"
           | Some
               { reason =
                   ( Native_tools_cannot_be_disabled | Model_tools_disabled
                   | Binding_tools_unsupported | No_tools_supplied )
               ; _
               } -> "required_tools:other"
           | None -> "internal")))
  | other -> "unexpected:" ^ Agent_core.Error.to_string other

let check label error expected =
  Alcotest.(check string) label expected (class_of (Map.codex_error_to_core_error ~runtime_id:"codex.fixture" error))

(* Every constructor appears exactly once; a new variant fails to compile in
   [codex_error_to_core_error] (no catch-all) before it can be missed here. *)
let test_every_variant_lands_in_its_class () =
  check "invalid_config"
    (Runtime_codex_error.Invalid_config "bad path")
    "config:codex_app_server";
  check "subscription_required"
    (Runtime_codex_error.Subscription_required "login")
    "provider:auth";
  check "context overflow pre-tool"
    (Runtime_codex_error.Context_window_exceeded
       { message = "full"; tool_effect_attempted = false; response_emitted = false })
    "api:context_overflow";
  check "context overflow post-tool"
    (Runtime_codex_error.Context_window_exceeded
       { message = "full"; tool_effect_attempted = true; response_emitted = false })
    "provider:reported:context_window_exceeded_after_tool_effect";
  check "spawn_refused" (Runtime_codex_error.Spawn_refused (Process_eio.Executable_not_found "codex")) "provider_refusal:spawn_refused";
  check "reasoning effort admission failed"
    (Runtime_codex_error.Reasoning_effort_admission_failed {model="fixture";detail="no advertised tier"})
    "provider:unavailable";
  (* The lane asks its next candidate, as for any client that cannot hold a
     run to MASC's tools. *)
  check "thread not isolated" Runtime_codex_error.Thread_not_isolated "required_tools:installed_client";
  (* Split from [Spawn_failed]: a client that died after it
     started is a closed connection, and the pane needs to say so without
     reading the rendered sentence. Rotation is unchanged —
     [Keeper_runtime_attempt] rebuilds the same [ProviderUnavailable]. *)
  check "process_exited"
    (Runtime_codex_error.Process_exited { detail = "killed"; turn_accepted = false })
    "masc:runtime_connection_closed";
  check "protocol_error"
    (Runtime_codex_error.Protocol_error { stage = "turn"; detail = "bad frame" })
    "provider:parse_error";
  check "rpc_error"
    (Runtime_codex_error.Rpc_error { method_ = "thread/start"; code = Some 3; message = "no"; data = None })
    "provider:reported:rpc_error";
  (* Typed oversize refusal of turn/start: lowered to the body refusal the
     shrink ladder answers; a generic invalid-params stays a reported error. *)
  check "turn/start input_too_large"
    (Runtime_codex_error.Rpc_error
       { method_ = "turn/start"
       ; code = Some (-32602)
       ; message = "Input exceeds the maximum length"
       ; data =
           Some
             (`Assoc
               [ "input_error_code", `String "input_too_large"
               ; "actual_chars", `Int 2000000
               ; "max_chars", `Int 1048576
               ])
       })
    "api:invalid_request:request_body_refused";
  check "turn/start generic invalid params"
    (Runtime_codex_error.Rpc_error
       { method_ = "turn/start"
       ; code = Some (-32602)
       ; message = "bad"
       ; data = None
       })
    "provider:reported:rpc_error";
  check "unsupported_server_request"
    (Runtime_codex_error.Unsupported_server_request "applyPatch")
    "provider:unknown_variant";
  (* Effectful failed turns are fenced out of same-turn retry by
     [Keeper_provider_attempt_effect] at the driver level; the mapping itself
     stays descriptive. *)
  check "turn input write failure"
    (Runtime_codex_error.Turn_input_write_failed "pipe closed") "provider:unavailable";
  check "turn_failed"
    (Runtime_codex_error.Turn_failed
       { detail = "stream disconnected before completion"; codex_error_info = None
       ; tool_effect_attempted = false; response_emitted = false })
    "provider:reported:turn_failed";
  check "idle timeout before turn/start rotates"
    (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:300.0 ~turn_accepted:false))
    "api:timeout";
  (* Idle after turn/start acceptance is ambiguous: the upstream turn may
     still commit (PR #28192 review P1). *)
  check "idle timeout after turn/start retains timeout evidence"
    (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:300.0 ~turn_accepted:true))
    "api:timeout";
  (* Both are the host stopping a running turn. They stay off the rotation
     chain (the carrier is still an agent-core internal error) and carry the
     reason as a value instead of a sentence. *)
  check "turn_interrupted is a typed host stop"
    Runtime_codex_error.Turn_interrupted
    "masc:host_stopped_turn";
  check "runtime shutdown is a typed host stop"
    Runtime_codex_error.Runtime_shutting_down
    "masc:host_stopped_turn"
;;

(* The provider's [codexErrorInfo] picks the class. Every constructor is
   listed so a new one shows up here as well as in the mapping. *)
let test_codex_error_info_lands_in_its_class () =
  let failed info =
    Runtime_codex_error.Turn_failed { detail = "fixture"; codex_error_info = Some info
                     ; tool_effect_attempted = false; response_emitted = false }
  in
  List.iter
    (fun (label, info, expected) -> check label (failed info) expected)
    Runtime_codex_error.Codex_error_info.
      [ "usage limit", Usage_limit_exceeded, "provider:hard_quota"
      ; "session budget", Session_budget_exceeded, "provider:hard_quota"
      ; "rate limit", Rate_limit_exceeded, "provider:rate_limit"
      ; "server overloaded", Server_overloaded, "provider:capacity"
      ; "internal server error", Internal_server_error, "provider:unavailable"
      ; ( "too many failed attempts"
        , Response_too_many_failed_attempts { http_status_code = None }
        , "provider:unavailable" )
      ; ( "http connection failed"
        , Http_connection_failed { http_status_code = Some 502 }
        , "provider:network:unknown" )
      ; ( "stream connection failed"
        , Response_stream_connection_failed { http_status_code = None }
        , "provider:network:unknown" )
      ; ( "stream disconnected"
        , Response_stream_disconnected { http_status_code = None }
        , "provider:network:end_of_file" )
      ; "unauthorized", Unauthorized, "provider:auth"
      ; "bad request", Bad_request, "provider:reported:turn_failed"
      ; "cyber policy", Cyber_policy, "provider:reported:turn_failed"
      ; ( "misalignment"
        , Misalignment_policy_violation
        , "provider:reported:turn_failed" )
      ; "rollback", Thread_rollback_failed, "provider:reported:turn_failed"
      ; "sandbox", Sandbox_error, "provider:reported:turn_failed"
      ; "other", Other, "provider:reported:turn_failed"
      ; ( "not steerable"
        , Active_turn_not_steerable { turn_kind = Review }
        , "provider:reported:turn_failed" )
      ; ( "unrecognized"
        , Unrecognized (`String "newVendorCode")
        , "provider:reported:turn_failed" )
      ]
;;

(* A Codex head out of weekly usage must reach the quota route the turn
   driver records as candidate evidence, the same route a Claude Code
   [Quota_blocked] with a rejected rate-limit event takes, not the rotation
   that records nothing. *)
let test_usage_limit_routes_to_hard_quota () =
  let error =
    Map.codex_error_to_core_error ~runtime_id:"codex.fixture"
      (Runtime_codex_error.Turn_failed
         { detail = "You've hit your usage limit."
         ; codex_error_info = Some Runtime_codex_error.Codex_error_info.Usage_limit_exceeded
         ; tool_effect_attempted = false; response_emitted = false
         })
  in
  match
    Keeper_runtime_failure_route.route_of_error
      ~boundary:Keeper_runtime_failure_route.Agent_core_execution
      error
  with
  | Keeper_runtime_failure_route.Retry_after_observed
      { retry_class = Keeper_runtime_failure_route.Hard_quota _; retry_after = None } -> ()
  | Keeper_runtime_failure_route.Retry_after_observed _
  | Keeper_runtime_failure_route.Rotate_now _
  | Keeper_runtime_failure_route.Exhausted_visible_alive _
  | Keeper_runtime_failure_route.Wait_for_stated_release _ ->
    Alcotest.fail "usage limit did not route to hard quota"
;;

(* The class above says which constructor; this says the fields survive, which
   is what the chat pane and the operator read. *)
let test_host_stop_and_closed_connection_carry_their_fields () =
  let classify error =
    Keeper_internal_error.classify_masc_internal_error
      (Map.codex_error_to_core_error ~runtime_id:"codex.fixture" error)
  in
  (match classify Runtime_codex_error.Runtime_shutting_down with
   | Some (Keeper_internal_error.Host_stopped_turn { runtime_id; stop }) ->
     Alcotest.(check string) "runtime" "codex_app_server" runtime_id;
     Alcotest.(check bool)
       "graceful shutdown"
       true
       (stop = Keeper_internal_error.Host_graceful_shutdown)
   | Some _ | None -> Alcotest.fail "host shutdown did not decode");
  (match classify Runtime_codex_error.Turn_interrupted with
   | Some (Keeper_internal_error.Host_stopped_turn { stop; _ }) ->
     Alcotest.(check bool)
       "runtime-reported interrupt"
       true
       (stop = Keeper_internal_error.Runtime_reported_interrupt)
   | Some _ | None -> Alcotest.fail "turn interrupt did not decode");
  match
    classify (Runtime_codex_error.Process_exited { detail = "stdout closed"; turn_accepted = true })
  with
  | Some
      (Keeper_internal_error.Runtime_connection_closed
         { runtime_id; detail; turn_accepted }) ->
    Alcotest.(check string) "runtime" "codex_app_server" runtime_id;
    Alcotest.(check string) "detail" "stdout closed" detail;
    Alcotest.(check bool) "turn was submitted" true turn_accepted
  | Some _ | None -> Alcotest.fail "closed connection did not decode"

(* The durable recovery failure follows the same activity axis as the
   agent-core carriage above: an overflow the provider proved over capacity
   becomes [Input_rejected] so the session admission fence holds, everything
   else keeps its previous class. *)
let test_context_overflow_maps_to_input_rejected_recovery () =
  let recovery = Map.session_failure_of_client_error in
  Alcotest.(check bool)
    "pre-tool overflow is floor-exceeded"
    (recovery
       (Runtime_codex_error.Context_window_exceeded
          { message = "full"; tool_effect_attempted = false; response_emitted = false })
     = Masc.Keeper_official_client_session_store.(
         Recovery (Input_rejected Bootstrap_floor_exceeded)))
    true;
  Alcotest.(check bool)
    "post-tool overflow is effect-fenced"
    (recovery
       (Runtime_codex_error.Context_window_exceeded
          { message = "full"; tool_effect_attempted = true; response_emitted = false })
     = Masc.Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true;
  Alcotest.(check bool)
    "turn failures stay generic provider rejections"
    (recovery
       (Runtime_codex_error.Turn_failed { detail = "stream disconnected"; codex_error_info = None
                          ; tool_effect_attempted = false; response_emitted = false })
     = Masc.Keeper_official_client_session_store.(Recovery Provider_rejected))
    true
  ; Alcotest.(check bool)
      "runtime shutdown records transport interruption"
      (recovery Runtime_codex_error.Runtime_shutting_down
       = Masc.Keeper_official_client_session_store.(Recovery Transport_interrupted))
      true
;;

(* A Gate continuation's thread that overflowed is full: a Resume's input is
   the same at every capacity and no fresh start may carry the continuation,
   so the Gate ends whether or not a tool effect came first. *)
let test_gate_resume_overflow_is_session_full () =
  let recovery ?(reading = Masc.Keeper_provider_attempt_effect.No_effect_observed)
        ~thread_mode ~gate_continuation error =
    Map.session_failure_of_attempt ~thread_mode ~gate_continuation ~reading error in
  let overflow tool_effect_attempted =
    Runtime_codex_error.Context_window_exceeded { message = "full"; tool_effect_attempted; response_emitted = false } in
  let resume = Runtime_codex_config.Resume { thread_id = "thread-1" } in
  Alcotest.(check bool)
    "Gate resume after a tool effect is session-full"
    (recovery ~thread_mode:resume ~gate_continuation:true (overflow true)
     = Masc.Keeper_official_client_session_store.(Recovery (Vendor_session_full Activity_observed)))
    true;
  Alcotest.(check bool)
    "Gate resume without activity is session-full too"
    (recovery ~thread_mode:resume ~gate_continuation:true (overflow false)
     = Masc.Keeper_official_client_session_store.(Recovery (Vendor_session_full No_activity_observed)))
    true;
  Alcotest.(check bool)
    "an ordinary resume without activity keeps the fresh-start shrink retry"
    (recovery ~thread_mode:resume ~gate_continuation:false (overflow false)
     = Masc.Keeper_official_client_session_store.(Recovery (Input_rejected Bootstrap_floor_exceeded)))
    true;
  Alcotest.(check bool)
    "an ordinary resume after a tool effect stays effect-fenced"
    (recovery ~thread_mode:resume ~gate_continuation:false (overflow true)
     = Masc.Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true;
  Alcotest.(check bool)
    "an ordinary resume after shown text never asked for the least input"
    (recovery ~reading:Masc.Keeper_provider_attempt_effect.Observation_unavailable
       ~thread_mode:resume ~gate_continuation:false (overflow false)
     = Masc.Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true
;;

let test_accepted_transport_failure_fences_replay_but_routes_timeout () =
  let module Effect = Masc.Keeper_provider_attempt_effect in
  let module Cell = Masc.Keeper_official_client_attempt.Effect_cell in
  List.iter (fun error ->
    List.iter (fun effect_attempted ->
      let cell = Cell.create () in
      if effect_attempted then Cell.attempted cell;
      Map.observe_failed_dispatch
        ~observe_transport_uncertain:(fun () -> Cell.unobserved cell)
        error;
      Alcotest.(check bool) "an accepted turn is not replayed without a terminal receipt"
        false (Effect.allows_same_turn_retry (Cell.read cell));
      if effect_attempted then
        Alcotest.(check bool) "known effect is not weakened" true
          (Cell.read cell = Effect.Effect_attempted))
      [false; true])
    [ Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:300. ~turn_accepted:true)
    ; Runtime_codex_error.Process_exited { detail = "stdout closed"; turn_accepted = true }
    ; Runtime_codex_error.Turn_input_write_failed "partial write"
    ];
  List.iter (fun before_dispatch ->
    let cell = Cell.create () in
    Map.observe_failed_dispatch
      ~observe_transport_uncertain:(fun () -> Cell.unobserved cell)
      before_dispatch;
    Alcotest.(check bool) "pre-dispatch failure still permits fallback" true
      (Effect.allows_same_turn_retry (Cell.read cell)))
    [ Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:300. ~turn_accepted:false)
    ; Runtime_codex_error.Reasoning_effort_admission_failed
        {model = "fixture"; detail = "model/list timed out"}
    ];
  let after_dispatch = Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:300. ~turn_accepted:true) in
  match Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          (Map.codex_error_to_core_error ~runtime_id:"codex.fixture" after_dispatch) with
  | Keeper_runtime_failure_route.Retry_after_observed
      {retry_class = Provider_timeout; _} -> ()
  | _ -> Alcotest.fail "accepted timeout lost its next-turn provider evidence"
;;

let () =
  Alcotest.run
    "keeper_codex_error_carriage"
    [ ( "carriage"
      , [ Alcotest.test_case "accepted transport failure fences replay and preserves timeout routing" `Quick
            test_accepted_transport_failure_fences_replay_but_routes_timeout
        ; Alcotest.test_case
            "every variant lands in its class"
            `Quick
            test_every_variant_lands_in_its_class
        ; Alcotest.test_case
            "codex error info lands in its class"
            `Quick
            test_codex_error_info_lands_in_its_class
        ; Alcotest.test_case
            "usage limit routes to hard quota"
            `Quick
            test_usage_limit_routes_to_hard_quota
        ; Alcotest.test_case
            "a host stop and a closed connection carry their fields"
            `Quick
            test_host_stop_and_closed_connection_carry_their_fields
        ; Alcotest.test_case
            "context overflow maps to input-rejected recovery"
            `Quick
            test_context_overflow_maps_to_input_rejected_recovery
        ; Alcotest.test_case
            "Gate resume overflow is session-full"
            `Quick
            test_gate_resume_overflow_is_session_full
        ] )
    ]
