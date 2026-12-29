open Alcotest
open Masc
open Test_keeper_claude_code_runtime_fixture

let generic_provider_rejection =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-rejected-1","result":"API Error: Sonnet safeguards flagged this message","api_error_status":null}|}
;;

let access_rejection status =
  Printf.sprintf
    {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-access-rejected","result":"Your organization has disabled Claude subscription access for Claude Code","api_error_status":%d,"terminal_reason":"api_error"}|}
    status
;;

(* Measured on Claude Code 2.1.322 (2026-11-11) with a login past its time
   limit: the diagnostic envelope names the cause, and the result frame has
   no HTTP status. *)
let login_expired_diagnostic =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-login-expired","error":"authentication_failed","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Failed to authenticate: this login reached its time limit and cannot be renewed."}]}}|}
;;

let login_expired_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-login-expired","result":"Failed to authenticate: this login reached its time limit and cannot be renewed.","api_error_status":null,"terminal_reason":"api_error"}|}
;;

let prompt_too_long_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-overflow-1","result":"Prompt is too long · the request is ~250000 tokens (limit 200000)","api_error_status":400,"terminal_reason":"prompt_too_long"}|}
;;

(* The same CLI context_limit stop cause, with a different diagnostic. The
   typed terminal reason, not either sentence, selects the shrink path. *)
let rapid_refill_breaker_diagnostic =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-rapid-refill-1","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Autocompact is thrashing"}]}}|}
;;

let rapid_refill_breaker_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-rapid-refill-1","result":"Autocompact is thrashing","terminal_reason":"rapid_refill_breaker"}|}
;;

let prompt_history path =
  let raw =
    In_channel.with_open_bin path (fun input -> In_channel.input_line input)
  in
  match raw with
  | None -> fail "Claude fixture did not capture a prompt"
  | Some raw ->
    raw
    |> content_of_wire_message
    |> Yojson.Safe.from_string
    |> Yojson.Safe.Util.member "history"
    |> Yojson.Safe.Util.to_list
;;

let history_uses_current_schema history =
  List.for_all
    (fun value ->
       Yojson.Safe.Util.(value |> member "schema" |> to_string)
       = Keeper_official_client_context_codec.schema)
    history
;;

let test_keeper_shrinks_history_after_statusless_context_error
    ?(native_gate=false)
    ~overflow_frames
    () =
  let base_path = temp_workspace () in
  let first_system_marker = Filename.concat base_path "full-system.txt" in
  let second_system_marker = Filename.concat base_path "shrunk-system.txt" in
  let first_prompt_marker = Filename.concat base_path "overflow-full-prompt.json" in
  let second_prompt_marker = Filename.concat base_path "overflow-shrunk-prompt.json" in
  let initial_messages =
    List.init 240 (fun index ->
      message
        (if index mod 2 = 0 then User else Assistant)
        (Printf.sprintf "%03d:%s" index (String.make 1_024 'x')))
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let official_client_continuation =
         if not native_gate then None else (
         with_fixture
           [ Emit (assistant ~turn_id:"turn-gated" "GATE_WAIT")
           ; Emit (result ~turn_id:"turn-gated" "GATE_WAIT") ]
           (fun cli_path -> match run_keeper_turn ~base_path ~cli_path ~goal:"GATE" () with
             | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
         let stored = load_state base_path in
         (match stored.context_frontier with
          | Some _ -> ()
          | None -> fail "native Gate seed did not record its exact context frontier");
         match stored.phase with
         | Settled {session_id; turn_id} ->
           Some ({ client_kind=stored.client_kind; runtime_id=stored.runtime_id;
             session_id; turn_id; tool_surface_sha256=stored.tool_surface_sha256;
             frame=Keeper_repetition_snapshot.empty } : Keeper_semantic_execution.official_client_checkpoint)
         | _ -> fail "native Gate seed did not settle") in
       with_fixture_sequence
         ~first_system_marker ~second_system_marker
         ~first_prompt_marker
         ~second_prompt_marker
         (List.map (fun frame -> Emit frame) overflow_frames)
         [ Emit (assistant ~turn_id:"turn-shrunk" "MASC_CLAUDE_SHRUNK")
         ; Emit (result ~turn_id:"turn-shrunk" "MASC_CLAUDE_SHRUNK")
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ?official_client_continuation
                ~initial_messages
                ~session_id:fixture_trace_with_no_completed_turn
                ~base_path
                ~cli_path
                ~goal:"SHRINK_HISTORY"
                ()
            with
            | Error error ->
              if not native_gate then fail (Agent_core.Error.to_string error)
            | Ok turn ->
              if native_gate then fail "a Gate resume refused for size completed the turn";
              check string
                "Keeper response"
                "MASC_CLAUDE_SHRUNK"
                (keeper_response_text turn));
       if native_gate then (
         (* A resumed session is refused on the vendor's own conversation, and
            the resume prompt is the same at every capacity, so shrinking
            cannot help. A Gate must stay in its original session, so the turn
            ends on the overflow instead of respawning the same input. *)
         check bool "the Gate resume is not respawned" false
           (Sys.file_exists second_prompt_marker);
         let raw = In_channel.with_open_bin first_prompt_marker In_channel.input_line in
         (match raw with
          | None -> fail "native Gate fixture did not capture its resume input"
          | Some raw ->
            check string "a Gate resume sends new input only"
              "SHRINK_HISTORY"
              (content_of_wire_message raw));
         check bool "resume system file carries no canonical snapshot" false
           (String_util.contains_substring
              (In_channel.with_open_bin first_system_marker In_channel.input_all)
              "masc.official-client-canonical-context.v1");
         let checkpoint = match official_client_continuation with
           | Some checkpoint -> checkpoint
           | None -> fail "native Gate seed produced no continuation" in
         let full = load_state base_path in
         let recovery_id = match full.phase with
           | Recovery_required
               { failure =
                   Keeper_official_client_session_store.Vendor_session_full
                     Keeper_official_client_session_store.No_activity_observed
               ; recovery_id
               ; _
               } -> recovery_id
           | _ -> fail "a Gate resume refused for size did not record Vendor_session_full" in
         (* The operation fails with this cause: the Gate cannot continue in
            any session other than the full one. *)
         (match Keeper_direct_gate_continuation.session_full_cause ~checkpoint
             ~approval_id:"approval-full" (Some full) with
          | Some (Keeper_request_failure.Gate_session_full
              { approval_id; runtime_id; session_id; recovery_id = recorded
              ; activity = Keeper_internal_error.No_activity_observed }) ->
            check string "the failure names the Gate" "approval-full" approval_id;
            check string "the failure names the runtime" checkpoint.runtime_id runtime_id;
            check string "the failure names the full session" checkpoint.session_id session_id;
            check string "the failure names the session record" recovery_id recorded
          | Some _ | None -> fail "a full Gate session did not end the operation with its cause");
         check bool "the full session no longer admits the continuation" true
           (Result.is_error
              (Keeper_official_client_session_store.validate_continuation ~checkpoint
                 ~expected:(Some full) ~client_kind:checkpoint.client_kind
                 ~runtime_id:checkpoint.runtime_id
                 ~tool_surface_sha256:checkpoint.tool_surface_sha256));
         (* The next ordinary turn is not held for an operator: it supersedes
            the record and starts a new session. *)
         with_fixture
           [ Emit (assistant ~turn_id:"turn-fresh" "MASC_CLAUDE_FRESH")
           ; Emit (result ~turn_id:"turn-fresh" "MASC_CLAUDE_FRESH") ]
           (fun cli_path ->
              match run_keeper_turn ~base_path ~cli_path ~goal:"AFTER_FULL" () with
              | Ok turn ->
                check string "the next turn answers" "MASC_CLAUDE_FRESH"
                  (keeper_response_text turn)
              | Error error -> fail (Agent_core.Error.to_string error));
         let fresh = load_state base_path in
         check int "the new session restarts the ordinal" 1 fresh.turn_count;
         match fresh.phase with
         | Settled { turn_id = "turn-fresh"; session_id } ->
           check bool "the new session is not the full one" false
             (String.equal session_id checkpoint.session_id)
         | _ -> fail "the turn after a full Gate session did not settle a new session")
       else (
       List.iter (fun marker ->
         let scoped_path = In_channel.with_open_bin (marker ^ ".path") In_channel.input_all in
         check bool "System file cleaned after rejected and successful turns" false (Sys.file_exists scoped_path))
         [first_system_marker; second_system_marker];
       let full_history = prompt_history first_prompt_marker in
       let shrunk_history = prompt_history second_prompt_marker in
       let full_count = List.length full_history in
       let shrunk_count = List.length shrunk_history in
       check int "first attempt keeps full history" 240 full_count;
       check bool "full history uses current codec" true
         (history_uses_current_schema full_history);
       check bool "retry keeps non-empty history" true (shrunk_count > 0);
       check bool "retry history uses current codec" true
         (history_uses_current_schema shrunk_history);
       check bool
         "retry shrinks provider-bound history"
         true
         (shrunk_count < full_count);
       let state = load_state base_path in
       check int "retry keeps the turn ordinal" 1 state.turn_count;
       match state.phase with
       | Settled { turn_id = "turn-shrunk"; _ } -> ()
       | _ -> fail "shrunk Claude Code retry did not settle"))
;;

let test_keeper_does_not_retry_context_error_after_tool_effect () =
  let base_path = temp_workspace () in
  let call_count = ref 0 in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Record one deterministic fixture effect"
      ~parameters:[ marker_param ]
      (fun _input ->
        incr call_count;
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit_and_read mcp_call
         ; Emit prompt_too_long_result
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[ tool ]
                ~base_path
                ~cli_path
                ~goal:"USE_TOOL_THEN_OVERFLOW"
                ()
            with
            | Error error ->
              (match Keeper_internal_error.classify_masc_internal_error error with
               | Some
                   (Keeper_internal_error.Provider_attempt_effect_fenced
                      { effect_disposition; _ }) ->
                 check
                   bool
                   "post-effect overflow is fenced"
                   false
                   (Keeper_provider_attempt_effect.allows_same_turn_retry
                      effect_disposition)
               | _ -> fail (Agent_core.Error.to_string error))
            | Ok _ -> fail "post-effect context overflow completed the Keeper turn");
       check int "tool effect is not replayed" 1 !call_count;
       let state = load_state base_path in
       match state.phase with
       | Recovery_required
           { failure =
               Input_rejected
                 Keeper_official_client_session_store.Effect_fenced
           ; _
           } -> ()
       | phase ->
         fail
           ("post-effect context overflow did not durably fence the input: "
            ^ (match phase with
               | Recovery_required { failure; _ } ->
                 Keeper_official_client_session_store
                 .recovery_failure_to_string failure
               | _ -> "not-in-recovery")))
;;

let test_pre_effect_provider_rejection_keeps_failover_open () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture [ Emit generic_provider_rejection ] (fun cli_path ->
         match run_keeper_turn ~base_path ~cli_path ~goal:"READ_ONLY_SLACK" () with
         | Error
             (Agent_core.Error.Provider
                (Llm_provider.Error.ProviderReportedError { detail; _ })) ->
           check
             bool
             "provider safeguard diagnostic survives without an effect fence"
             true
             (Astring.String.is_infix ~affix:"safeguards flagged" detail);
           let state = load_state base_path in
           (match state.phase with
            | Recovery_required required ->
              check bool
                "pre-effect provider rejection remains recoverable"
                true
                (required.failure = Provider_rejected)
            | _ -> fail "pre-effect provider rejection did not enter recovery")
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "provider rejection completed the Keeper turn"))
;;

let test_quota_enters_typed_recovery () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture [ Emit rate_limit_rejected; Emit quota_result ] (fun cli_path ->
         let observations = ref [] in
         let on_runtime_observation observation = observations := observation :: !observations in
         (match run_keeper_turn ~base_path ~cli_path ~goal:"QUOTA_GOAL" ~on_runtime_observation () with
          | Error
              (Agent_core.Error.Provider
                 (Llm_provider.Error.HardQuota { detail; _ })) ->
            check bool "quota diagnostic survives" true
              (Astring.String.is_infix ~affix:"quota" detail)
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok _ -> fail "quota rejection completed the Keeper turn");
         (match !observations with
          | [ (observed : Runtime_observation.runtime_observation) ] ->
              check bool "terminal HTTP 429 produces one captured execution" true
                (observed.execution_evidence = Runtime_observation.Captured_execution);
              check string "execution source" "claude_code_http_error" observed.attempt_details_source;
              check bool "a refusal cannot attest to delivery" true (observed.client_session = None);
              check (option string) "no reported model invented" None observed.selected_model;
              (match observed.attempts with
               | [ attempt ] ->
                   check (option string) "terminal HTTP status retained"
                     (Some "Claude Code reported HTTP 429") attempt.error;
                   check bool "latency from the prompt handoff retained" true
                     (Option.is_some attempt.latency_ms)
               | _ -> fail "expected one observed Claude Code terminal");
              check bool "host still rejects the failed turn" true
                (match observed.host_acceptance with
                 | Some (Runtime_observation.Rejected _) -> true
                 | Some Runtime_observation.Accepted | None -> false)
          | _ -> fail "expected one observation for the failed turn");
         let state = load_state base_path in
         match state.phase with
         | Recovery_required required ->
           check bool
             "provider rejection"
             true
             (required.failure = Provider_rejected);
           check bool
             "measured session"
             true
             (Option.is_some required.observed_session_id);
           check (option string) "no fabricated turn" None required.observed_turn_id
         | _ -> fail "quota rejection did not require explicit recovery"))
;;

let earlier_failure = Keeper_registry.Exception "an earlier failed turn"

(* A failed turn before this cycle: a streak of one and its cause. *)
let seed_an_earlier_failure ~base_path ~keeper_name =
  check int "the earlier failure starts a streak of one" 1
    (Keeper_turn_failure_streak.increment ~base_path ~keeper_name);
  Keeper_registry.set_failure_reason ~base_path keeper_name (Some earlier_failure)
;;

(* A quota refusal whose reset the CLI states, before any tool ran, rests the
   Keeper; it is not a turn failure. The
   cycle ends as [Turn_rested] at that reset, and the turn-failure streak and
   the registry failure cause an earlier turn left stay as they were. *)
let test_dated_quota_refusal_rests_the_keeper seconds () =
  let resets_at = int_of_float (Unix.gettimeofday ()) + seconds in
  run_refused_autonomous_cycle
    ~seed:seed_an_earlier_failure
    [ Emit (rate_limit_event ~status:"rejected" resets_at); Emit quota_result ]
    (fun ~base_path ~keeper_name cycle ->
       (match cycle with
        | Ok (Keeper_unified_turn.Turn_rested { rest; meta; deferred_runtime_lane = _ }) ->
          check (float 0.) "the rest ends at the reset the CLI stated"
            (float_of_int resets_at) rest.Keeper_walk_rest.release_at;
          let scope =
            match Runtime.quota_scope_of_runtime_id "claude.claude-fixture" with
            | Some scope -> scope
            | None -> fail "the fixture did not register its quota scope"
          in
          (match Runtime_quota_window.spent ~scope ~now:(Unix.gettimeofday ()) with
           | Some { rest = Reset_stated at; _ } ->
             check (float 0.) "the next turn sees that same absolute reset"
               (float_of_int resets_at) at
           | _ -> fail "the refusal lost its stated reset");
          check bool "the cycle's proactive outcome is a rest, not an error" true
            (meta.Keeper_meta_contract.runtime.proactive_rt.last_outcome
             = Keeper_meta_contract.Proactive_rested)
        | Ok
            ( Keeper_unified_turn.Turn_completed _
            | Keeper_unified_turn.Turn_checkpointed _
            | Keeper_unified_turn.Turn_rolled_over _
            | Keeper_unified_turn.Turn_input_required _
            | Keeper_unified_turn.Turn_cancelled _
            | Keeper_unified_turn.Turn_skipped _ ) ->
          fail "a refused turn did not end as a rest"
        | Error failure ->
          fail
            ("a dated quota refusal ended as a turn failure: "
             ^ Agent_core.Error.to_string failure.Keeper_unified_turn.error));
       check int "the turn-failure streak stays as it was" 1
         (Keeper_registry.get_turn_failures ~base_path keeper_name);
       match Keeper_registry.get ~base_path keeper_name with
       | Some { Keeper_registry.last_failure_reason = Some reason; _ } ->
         check string "the registry failure cause stays as it was"
           (Keeper_registry.failure_reason_to_string earlier_failure)
           (Keeper_registry.failure_reason_to_string reason)
       | Some { Keeper_registry.last_failure_reason = None; _ } ->
         fail "a rest cleared the registry failure cause"
       | None -> fail "the fixture Keeper left the registry")
;;

(* A refusal that does not meet every rest condition stays a turn failure:
   it takes the route [check_route] names, advances the streak, and leaves
   the cycle's proactive outcome an error. *)
let expect_turn_failure label ~check_route ~base_path ~keeper_name = function
  | Error (failure : Keeper_unified_turn.turn_failure) ->
    check_route ~error:failure.error failure.route;
    check int (label ^ ": the turn-failure streak advances") 1
      (Keeper_registry.get_turn_failures ~base_path keeper_name);
    (match Keeper_meta_store.read_meta (Workspace.default_config base_path) keeper_name with
     | Ok (Some meta) ->
       check bool (label ^ ": the cycle's proactive outcome is an error") true
         (meta.Keeper_meta_contract.runtime.proactive_rt.last_outcome
          = Keeper_meta_contract.Proactive_error)
     | Ok None -> fail (label ^ ": the Keeper meta is gone")
     | Error detail -> fail (label ^ ": the Keeper meta did not read: " ^ detail))
  | Ok (Keeper_unified_turn.Turn_rested _) -> fail (label ^ ": the refusal ended as a rest")
  | Ok
      ( Keeper_unified_turn.Turn_completed _
      | Keeper_unified_turn.Turn_checkpointed _
      | Keeper_unified_turn.Turn_rolled_over _
      | Keeper_unified_turn.Turn_input_required _
      | Keeper_unified_turn.Turn_cancelled _
      | Keeper_unified_turn.Turn_skipped _ ) ->
    fail (label ^ ": the refusal completed the turn")
;;

(* The CLI dates allowed events too: there [resetsAt] ends a window that still
   serves, so a 429 after one is a throttle and states no reset. *)
let test_a_429_after_an_allowed_event_is_a_turn_failure () =
  let module Route = Keeper_runtime_failure_route in
  run_refused_autonomous_cycle
    [ Emit (rate_limit_event ~status:"allowed" (an_hour_from_now ())); Emit quota_result ]
    (expect_turn_failure "a 429 after an allowed event" ~check_route:(fun ~error -> function
       | Route.Retry_after_observed { retry_class = Route.Rate_limited; retry_after = None } ->
         ()
       | route ->
         failf "a 429 after an allowed event routed as %s: %s"
           (Route.route_class_label route) (Agent_core.Error.to_string error)))
;;

let test_unrepresentable_reset_is_undated () =
  let milliseconds = an_hour_from_now () * 1000 in
  run_refused_autonomous_cycle
    [ Emit (rate_limit_event ~status:"rejected" milliseconds); Emit quota_result ]
    (fun ~base_path:_ ~keeper_name:_ _ ->
       let scope =
         match Runtime.quota_scope_of_runtime_id "claude.claude-fixture" with
         | Some scope -> scope
         | None -> fail "the fixture did not register its quota scope"
       in
       match Runtime_quota_window.spent ~scope ~now:(Unix.gettimeofday ()) with
       | Some { rest = Observed_until _; _ } -> ()
       | Some { rest = Reset_stated at; _ } ->
         failf "an unrepresentable date pinned the entire account until %.0f" at
       | None -> fail "the rejection lost the spent quota")
;;

(* An ungranted built-in tool call ran before the refusal, so the attempt is
   fenced ([Effect_attempted]) and a dated quota refusal must not rest it.
   (#54349 narrowed the effect fence so partial response text without tool calls
   stays rotatable/restable.) *)
let test_a_fenced_dated_quota_refusal_is_a_turn_failure () =
  let module Route = Keeper_runtime_failure_route in
  run_refused_autonomous_cycle
    [ Emit (native_tool_call_block ~turn_id:"turn-quota-1" ~call_id:"write-call" ~tool_name:"Write")
    ; Emit (rate_limit_event ~status:"rejected" (an_hour_from_now ()))
    ; Emit quota_result
    ]
    (expect_turn_failure "a dated refusal after an ungranted tool call" ~check_route:(fun ~error -> function
       | Route.Exhausted_visible_alive
           { terminal = Route.Provider_attempt_effect_fenced Route.Fenced_effect_attempted }
         -> ()
       | route ->
         failf "a dated refusal after an ungranted tool call routed as %s: %s"
           (Route.route_class_label route) (Agent_core.Error.to_string error)))
;;

(* The runtime tells a spent window from a throttle. A spent window routes as
   a hard quota and waits until the reset it states; a throttle states no
   wait. *)
let test_only_a_spent_window_is_a_hard_quota () =
  let module Route = Keeper_runtime_failure_route in
  let route_of block =
    Route.route_of_error
      ~boundary:Route.Agent_core_execution
      (Keeper_claude_code_runtime.For_testing.claude_error_to_core_error
         (Runtime_claude_error.Quota_blocked
            { api_error_status = Some 429
            ; block
            ; tool_effect_attempted = false
            ; response_emitted = false
            }))
  in
  let spent resets_at =
    Runtime_claude_turn.Quota_spent
      { resets_at; windows = [ Runtime_claude_turn.Named_window "five_hour" ] }
  in
  (match route_of (spent (Some (an_hour_from_now ()))) with
   | Route.Retry_after_observed { retry_class = Route.Hard_quota _; retry_after = Some wait } ->
     check bool "a spent window waits until the reset it states" true
       (Float.abs (wait -. 3600.0) < 5.0)
   | route -> failf "a spent window routed as %s" (Route.route_class_label route));
  (match route_of (spent None) with
   | Route.Retry_after_observed { retry_class = Route.Hard_quota _; retry_after = None } -> ()
   | route -> failf "a spent window with no reset routed as %s" (Route.route_class_label route));
  match route_of Runtime_claude_turn.Rate_throttled with
  | Route.Retry_after_observed { retry_class = Route.Rate_limited; retry_after = None } -> ()
  | route -> failf "a throttle routed as %s" (Route.route_class_label route)
;;

let test_access_refusal_uses_status_and_keeps_pre_effect_rotation () =
  List.iter (fun status ->
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      with_fixture [ Emit (access_rejection status) ] (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"REVIEW_ACCESS" () with
        | Ok _ -> fail "provider access rejection completed the turn"
        | Error error ->
          let route = Keeper_runtime_failure_route.route_of_error
              ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
          let expected = match status with
            | 401 -> Keeper_runtime_failure_route.Auth_failed
            | 403 -> Keeper_runtime_failure_route.Authorization_refused
            | _ -> Keeper_runtime_failure_route.Provider_reported_failure in
          check bool "numeric status selects the existing typed route" true
            (route = Keeper_runtime_failure_route.Rotate_now { rotate = expected });
          check bool "access rejection does not resume the same failed path" false
            (Keeper_runtime_failure_route.route_resumes_on_same_path route);
          if status = 403 then
            check bool "receipt retains authorization refusal" true
              (match Keeper_terminal_reason.failure_class error with
               | Keeper_terminal_reason.Authorization_refused -> true
               | _ -> false);
          (match (load_state base_path).phase with
           | Recovery_required { failure = Provider_rejected; _ } -> ()
           | _ -> fail "account refusal lost the durable provider rejection"))))
    [401; 403; 400]
;;

let test_login_past_its_time_limit_routes_as_auth_failed () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture [ Emit login_expired_diagnostic; Emit login_expired_result ] (fun cli_path ->
      match run_keeper_turn ~base_path ~cli_path ~goal:"LOGIN_EXPIRED" () with
      | Ok _ -> fail "a refused login completed the turn"
      | Error error ->
        let route = Keeper_runtime_failure_route.route_of_error
            ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
        check bool "the diagnostic's cause selects the sign-in route" true
          (route = Keeper_runtime_failure_route.Rotate_now
             { rotate = Keeper_runtime_failure_route.Auth_failed })))
;;

(* The cause reads as a sign-in failure only when the turn ended with no HTTP
   status. A result that carries a status other than 401 or 403 keeps its own
   reading, whatever diagnostic came before it. *)
let test_auth_cause_with_another_http_status_is_not_auth_failed () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture [ Emit login_expired_diagnostic; Emit (access_rejection 400) ] (fun cli_path ->
      match run_keeper_turn ~base_path ~cli_path ~goal:"AUTH_CAUSE_WITH_400" () with
      | Ok _ -> fail "a rejected turn completed"
      | Error error ->
        let route = Keeper_runtime_failure_route.route_of_error
            ~boundary:Keeper_runtime_failure_route.Agent_core_execution error in
        check bool "a 400 after an authentication diagnostic is a provider failure" true
          (route = Keeper_runtime_failure_route.Rotate_now
             { rotate = Keeper_runtime_failure_route.Provider_reported_failure })))
;;

(* Measured on Claude Code 2.1.332 (2026-11-27, #54540): a resumed launch that
   hits org_config_required_unavailable before initialize emits a fresh random
   session_id. It must route as retryable ProviderUnavailable and preserve the
   settled session via Pre_dispatch_failed so the next turn resumes cleanly. *)
let test_resume_org_config_unavailable_preserves_session_and_routes_retryable () =
  let base_path = temp_workspace () in
  let startup_unavail =
    {|{"type":"result","subtype":"error_during_execution","duration_ms":0,"duration_api_ms":0,"is_error":true,"num_turns":0,"stop_reason":null,"session_id":"fresh-startup-uuid","total_cost_usd":0,"usage":{},"modelUsage":{},"permission_denials":[],"uuid":"startup-org-unavail-1","errors":["Claude Code couldn't load your organization's settings, which it requires before a session can start."],"startup_failure_reason":"org_config_required_unavailable","result_index":0}|}
  in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture_sequence
      ~second_before_initialize_response:[ Emit startup_unavail; Close_transport ]
      ~later_lines:[ [ Emit (assistant ~turn_id:"turn-3" "RESUMED_AFTER_OUTAGE"); Emit (result ~turn_id:"turn-3" "RESUMED_AFTER_OUTAGE") ] ]
      [ Emit (assistant ~turn_id:"turn-1" "INITIAL_TURN"); Emit (result ~turn_id:"turn-1" "INITIAL_TURN") ]
      []
      (fun cli_path ->
         let initial_session_id =
           match run_keeper_turn ~base_path ~cli_path ~goal:"RESUME_ORG_CONFIG_GOAL" () with
           | Ok result -> result.Runtime_agent.session_id
           | Error error -> fail (Agent_core.Error.to_string error)
         in
         (match run_keeper_turn ~base_path ~cli_path ~goal:"RESUME_ORG_CONFIG_GOAL" () with
          | Ok _ -> fail "pre-initialize org_config_required_unavailable completed the turn"
          | Error (Agent_core.Error.Provider (Llm_provider.Error.ProviderUnavailable { detail; _ }) as error) ->
            check bool "startup_failure_reason preserved" true
              (Astring.String.is_infix ~affix:"startup_failure=org_config_required_unavailable" detail);
            check bool "errors sentence preserved" true
              (Astring.String.is_infix ~affix:"couldn't load your organization's settings" detail);
            let route =
              Keeper_runtime_failure_route.route_of_error
                ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                error
            in
            check bool "routes as retryable server unavailability" true
              (route
               = Keeper_runtime_failure_route.Retry_after_observed
                   { retry_class = Keeper_runtime_failure_route.Server_error
                   ; retry_after = None
                   });
            let state = load_state base_path in
            (match state.phase with
             | Settled { session_id; turn_id } ->
               check string "settled session_id preserved" initial_session_id session_id;
               check string "settled turn_id preserved" "turn-1" turn_id
             | _ -> fail "pre-initialize org_config_required_unavailable discarded the settled session");
            (match state.last_transient_release with
             | Some { failure = Pre_dispatch_failed; _ } -> ()
             | _ -> fail "expected Pre_dispatch_failed transient release")
          | Error error -> fail ("expected ProviderUnavailable, got: " ^ Agent_core.Error.to_string error));
         match run_keeper_turn ~base_path ~cli_path ~goal:"RESUME_ORG_CONFIG_GOAL" () with
         | Ok resumed ->
           check string "next turn resumed the preserved session" initial_session_id resumed.Runtime_agent.session_id
         | Error error -> fail (Agent_core.Error.to_string error)))
;;

let test_resume_org_config_refused_routes_as_auth_failed () =
  let base_path = temp_workspace () in
  let startup_refused =
    {|{"type":"result","subtype":"error_during_execution","duration_ms":0,"duration_api_ms":0,"is_error":true,"num_turns":0,"stop_reason":null,"session_id":"fresh-startup-uuid","total_cost_usd":0,"usage":{},"modelUsage":{},"permission_denials":[],"uuid":"startup-org-refused-1","errors":["Anthropic refused organization settings for this sign-in."],"startup_failure_reason":"org_config_refused","result_index":0}|}
  in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture_sequence
      ~second_before_initialize_response:[ Emit startup_refused; Close_transport ]
      [ Emit (assistant ~turn_id:"turn-1" "INITIAL_TURN"); Emit (result ~turn_id:"turn-1" "INITIAL_TURN") ]
      []
      (fun cli_path ->
         (match run_keeper_turn ~base_path ~cli_path ~goal:"RESUME_ORG_REFUSED_GOAL" () with
          | Ok _ -> ()
          | Error error -> fail (Agent_core.Error.to_string error));
         match run_keeper_turn ~base_path ~cli_path ~goal:"RESUME_ORG_REFUSED_GOAL" () with
         | Ok _ -> fail "pre-initialize org_config_refused completed the turn"
         | Error (Agent_core.Error.Provider (Llm_provider.Error.AuthError { detail; _ }) as error) ->
           check bool "org_config_refused detail preserved" true
             (Astring.String.is_infix ~affix:"startup_failure=org_config_refused" detail);
           let route =
             Keeper_runtime_failure_route.route_of_error
               ~boundary:Keeper_runtime_failure_route.Agent_core_execution
               error
           in
           check bool "routes as auth failed" true
             (route = Keeper_runtime_failure_route.Rotate_now { rotate = Keeper_runtime_failure_route.Auth_failed });
           (match (load_state base_path).phase with
            | Recovery_required { failure = Provider_rejected; _ } -> ()
            | _ -> fail "org_config_refused should enter Provider_rejected recovery")
         | Error error -> fail ("expected AuthError, got: " ^ Agent_core.Error.to_string error)))
;;

let test_access_refusal_after_native_tool_remains_fenced () =
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture
      [ Emit (native_tool_call_block ~turn_id:"native-access"
          ~call_id:"native-access-call" ~tool_name:"Write")
      ; Emit (native_tool_result ~call_id:"native-access-call" ~content:"written")
      ; Emit (access_rejection 403)
      ] (fun cli_path ->
        match run_keeper_turn ~base_path ~cli_path ~goal:"TOOL_THEN_ACCESS_REFUSAL" () with
        | Error error ->
          (match Keeper_internal_error.classify_masc_internal_error error with
           | Some (Keeper_internal_error.Provider_attempt_effect_fenced { effect_disposition; _ }) ->
             check bool "account refusal cannot bypass an observed effect" false
               (Keeper_provider_attempt_effect.allows_same_turn_retry effect_disposition)
           | _ -> fail (Agent_core.Error.to_string error))
        | Ok _ -> fail "post-effect access rejection completed the turn"))
;;

let test_quota_after_tool_effect_remains_fenced () =
  let base_path = temp_workspace () in
  let call_count = ref 0 in
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"
    ; description = "Fixture marker"
    ; param_type = String
    ; required = true
    }
  in
  let tool =
    Agent_core.Tool.create
      ~name:"masc_probe"
      ~description:"Record one deterministic fixture effect"
      ~parameters:[ marker_param ]
      (fun _input ->
        incr call_count;
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit_and_read mcp_initialize
         ; Emit_and_read mcp_initialized_notification
         ; Emit_and_read mcp_list
         ; Emit_and_read mcp_call
         ; Emit rate_limit_rejected
         ; Emit quota_result
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[ tool ]
                ~base_path
                ~cli_path
                ~goal:"USE_TOOL_THEN_QUOTA"
                ()
            with
            | Error error ->
              (match Keeper_internal_error.classify_masc_internal_error error with
               | Some
                   (Keeper_internal_error.Provider_attempt_effect_fenced
                      { effect_disposition; _ }) ->
                 check bool "post-effect quota remains fenced" false
                   (Keeper_provider_attempt_effect.allows_same_turn_retry
                      effect_disposition);
                 (* The quota frame arrives after MASC ran the tool. The
                    fence names that effect instead of an unknown one: the
                    failure route reads it as a response the model produced. *)
                 check
                   string
                   "a quota after a tool records the effect the tool made"
                   "effect_attempted"
                   (Keeper_provider_attempt_effect.to_string effect_disposition)
               | _ -> fail (Agent_core.Error.to_string error))
            | Ok _ -> fail "post-effect quota completed the Keeper turn");
       check int "tool effect is not replayed" 1 !call_count)
;;

let test_quota_after_native_tool_remains_fenced () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ Emit
             (native_tool_call_block
                ~turn_id:"native-quota"
                ~call_id:"native-quota-call"
                ~tool_name:"Write")
         ; Emit
             (native_tool_result
                ~call_id:"native-quota-call"
                ~content:"native tool output")
         ; Emit rate_limit_rejected
         ; Emit quota_result
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~base_path
                ~cli_path
                ~goal:"NATIVE_TOOL_THEN_QUOTA"
                ()
            with
            | Error error ->
              (match Keeper_internal_error.classify_masc_internal_error error with
               | Some
                   (Keeper_internal_error.Provider_attempt_effect_fenced
                      { effect_disposition; _ }) ->
                 check bool "post-native-tool quota remains fenced" false
                   (Keeper_provider_attempt_effect.allows_same_turn_retry
                      effect_disposition)
               | _ -> fail (Agent_core.Error.to_string error))
            | Ok _ -> fail "post-native-tool quota completed the Keeper turn"))
;;

let test_spawn_failure_fences_claim () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let reports = ref 0 in
       with_fixture ~remove_after_auth:true [] (fun cli_path ->
         (match run_keeper_turn ~base_path ~cli_path ~goal:"SPAWN_GOAL"
             ~on_request_attribution:(fun ~runtime_id:_ ~tools:_ ~transmitted:_ -> incr reports) () with
          | Error err when Option.is_some (Keeper_provider_refusal.of_core_error err) ->
            (match Keeper_provider_refusal.of_core_error err with
             | Some (Keeper_provider_refusal.Spawn_refused { provider = "claude_code"; _ }) -> ()
             | _ -> fail (Agent_core.Error.to_string err))
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok _ -> fail "removed CLI unexpectedly completed the Keeper turn");
         check int "prepared turn with missing CLI reports no input" 0 !reports;
         let state = load_state base_path in
         (match state.phase with
          | Recovery_required { failure = Spawn_refused_same_input; _ } -> ()
          | _ ->
            fail "a fatal missing-CLI spawn failure did not fence the claim for recovery");
         match state.last_transient_release with
         | None -> ()
         | Some _ ->
           fail "a fatal missing-CLI spawn failure persisted a transient release"))
;;

let test_unshrinkable_context_limit_reports_no_effect ~overflow_frames () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture (List.map (fun frame -> Emit frame) overflow_frames)
         (fun cli_path ->
            let attempt =
              run_direct_attempt ~base_path ~cli_path ~goal:"BLOCKED" ~tools:[] ()
            in
            (match attempt.result with
             | Error (Agent_core.Error.Api (Llm_provider.Retry.ContextOverflow _)) -> ()
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok _ -> fail "a context-limit refusal completed the attempt");
            check
              string
              "a refusal without observed activity has no effect"
              "no_effect_observed"
              (Keeper_provider_attempt_effect.to_string attempt.effect_disposition)))
;;

(* The activity axis decides which admission fence the durable session gets:
   an overflow with any observed activity is effect-fenced, an activity-free
   overflow that exhausted the in-run shrink floor is floor-exceeded. Both
   must stop the next cycle from replaying the same over-capacity input. *)
let test_context_overflow_maps_to_input_rejected_recovery () =
  let map = Keeper_claude_code_runtime.For_testing.session_failure_of_client_error in
  let overflow ~tool_effect_attempted ~response_emitted =
    Runtime_claude_error.Context_window_exceeded
      { message = "Prompt is too long"; tool_effect_attempted; response_emitted }
  in
  check bool "no-activity overflow is floor-exceeded"
    (map (overflow ~tool_effect_attempted:false ~response_emitted:false)
    = Keeper_official_client_session_store.(
         Recovery (Input_rejected Bootstrap_floor_exceeded)))
    true;
  check bool "response observed is effect-fenced"
    (map (overflow ~tool_effect_attempted:false ~response_emitted:true)
    = Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true;
  check bool "tool effect observed is effect-fenced"
    (map (overflow ~tool_effect_attempted:true ~response_emitted:false)
    = Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true;
  check bool "other provider rejections stay generic"
    (map (Runtime_claude_error.Subscription_required "auth required")
    = Keeper_official_client_session_store.(Recovery Provider_rejected))
    true;
  let startup_refused ?api_error_status reason =
    Runtime_claude_error.Startup_refused
      { reason
      ; api_error_status
      ; detail = "startup refused"
      }
  in
  let to_core = Keeper_claude_code_runtime.For_testing.claude_error_to_core_error in
  check bool "clean pre-init org_config_required_unavailable is Pre_dispatch_failed"
    (map (startup_refused Runtime_claude_error.Org_config_required_unavailable)
    = Keeper_official_client_session_store.(Transient Pre_dispatch_failed))
    true;
  check bool "org_config_required_unavailable with HTTP status stays Provider_rejected"
    (map (startup_refused ~api_error_status:401 Runtime_claude_error.Org_config_required_unavailable)
    = Keeper_official_client_session_store.(Recovery Provider_rejected))
    true;
  check bool "org_config_refused stays Provider_rejected"
    (map (startup_refused Runtime_claude_error.Org_config_refused)
    = Keeper_official_client_session_store.(Recovery Provider_rejected))
    true;
  check bool "other startup refusal stays Provider_rejected"
    (map (startup_refused (Runtime_claude_error.Other_startup_failure "config_file_invalid"))
    = Keeper_official_client_session_store.(Recovery Provider_rejected))
    true;
  (match to_core (startup_refused ~api_error_status:401 Runtime_claude_error.Org_config_required_unavailable) with
   | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> ()
   | other -> fail ("expected AuthError for 401 Startup_refused, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused ~api_error_status:403 Runtime_claude_error.Org_config_required_unavailable) with
   | Agent_core.Error.Provider (Llm_provider.Error.AuthorizationError _) -> ()
   | other -> fail ("expected AuthorizationError for 403 Startup_refused, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused ~api_error_status:429 Runtime_claude_error.Org_config_required_unavailable) with
   | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError { error_type = Some "startup_refused"; _ }) -> ()
   | other -> fail ("expected ProviderReportedError for 429 Startup_refused, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused ~api_error_status:500 Runtime_claude_error.Org_config_refused) with
   | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError { error_type = Some "startup_refused"; _ }) -> ()
   | other -> fail ("expected ProviderReportedError for 500 Org_config_refused, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused Runtime_claude_error.Org_config_refused) with
   | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> ()
   | other -> fail ("expected AuthError for Org_config_refused, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused Runtime_claude_error.Org_config_required_unavailable) with
   | Agent_core.Error.Provider (Llm_provider.Error.ProviderUnavailable _) -> ()
   | other -> fail ("expected ProviderUnavailable for Org_config_required_unavailable, got: " ^ Agent_core.Error.to_string other));
  (match to_core (startup_refused (Runtime_claude_error.Other_startup_failure "config_file_invalid")) with
   | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError { error_type = Some "startup_refused"; _ }) -> ()
   | other -> fail ("expected ProviderReportedError for Other_startup_failure, got: " ^ Agent_core.Error.to_string other))
;;

(* A Gate continuation's resume refused as full ends the Gate whatever it did
   first; the record keeps whether a response or tool effect came first. *)
let test_gate_resume_overflow_is_session_full () =
  let map = Keeper_claude_code_runtime.For_testing.session_failure_of_attempt in
  let overflow ~tool_effect_attempted ~response_emitted =
    Runtime_claude_error.Context_window_exceeded
      { message = "Prompt is too long"; tool_effect_attempted; response_emitted }
  in
  let resume = Runtime_claude_turn.Resume { session_id = "session-1" } in
  check bool "no activity"
    (map ~session_mode:resume ~gate_continuation:true
       (overflow ~tool_effect_attempted:false ~response_emitted:false)
     = Keeper_official_client_session_store.(Recovery (Vendor_session_full No_activity_observed)))
    true;
  check bool "after a tool effect"
    (map ~session_mode:resume ~gate_continuation:true
       (overflow ~tool_effect_attempted:true ~response_emitted:false)
     = Keeper_official_client_session_store.(Recovery (Vendor_session_full Activity_observed)))
    true;
  check bool "after a response"
    (map ~session_mode:resume ~gate_continuation:true
       (overflow ~tool_effect_attempted:false ~response_emitted:true)
     = Keeper_official_client_session_store.(Recovery (Vendor_session_full Activity_observed)))
    true;
  check bool "an ordinary resume keeps the input fence"
    (map ~session_mode:resume ~gate_continuation:false
       (overflow ~tool_effect_attempted:true ~response_emitted:false)
     = Keeper_official_client_session_store.(Recovery (Input_rejected Effect_fenced)))
    true
;;

(* A Claude Code client that exited, or whose stdout reached EOF,
   is the twin of the Codex runtime's closed connection. It shared one rendered
   sentence with a failed spawn, which is what the chat pane had to read back;
   now the two are separate values and the spawn keeps its old carriage. *)
let test_a_closed_client_connection_is_typed () =
  let core =
    Keeper_claude_code_runtime.For_testing.claude_error_to_core_error
      (Runtime_claude_error.Process_exited
         { detail = "stdout closed"; turn_admitted = true })
  in
  (match Keeper_internal_error.classify_masc_internal_error core with
   | Some
       (Keeper_internal_error.Runtime_connection_closed
          { runtime_id; detail; turn_accepted }) ->
     check string "runtime" "claude_code" runtime_id;
     check string "detail" "stdout closed" detail;
     check bool "turn was admitted" true turn_accepted
   | Some _ | None -> fail "a closed Claude Code connection did not decode");
  match
    Keeper_claude_code_runtime.For_testing.claude_error_to_core_error
      (Runtime_claude_error.Spawn_refused (Process_eio.Executable_not_found "claude"))
  with
  | err ->
    (match Keeper_provider_refusal.of_core_error err with
     | Some (Keeper_provider_refusal.Spawn_refused _) -> ()
     | _ ->
       failf
         "a failed spawn must carry typed provider refusal, got %s"
         (Agent_core.Error.to_string err))
;;

let test_claude_error_cause_priority_to_core_error () =
  let to_core = Keeper_claude_code_runtime.For_testing.claude_error_to_core_error in
  let obs ~api_error_status ~api_error_cause =
    Runtime_claude_error.Turn_failed_with_observation
      { detail = "refused"
      ; api_error_status
      ; api_error_cause = Some api_error_cause
      ; tool_effect_attempted = false
      ; response_emitted = false
      }
  in
  let check_unpaid label ~api_error_status ~api_error_cause =
    match to_core (obs ~api_error_status ~api_error_cause) with
    | Agent_core.Error.Provider
        (Llm_provider.Error.HardQuota
          { provider = "claude_code"; refusal = Llm_provider.Retry.Unpaid; _ }) -> ()
    | other -> failf "%s: expected an unpaid account, got %s" label (Agent_core.Error.to_string other)
  in
  check_unpaid "Billing_error 400"
    ~api_error_status:(Some 400) ~api_error_cause:Runtime_claude_turn.Billing_error;
  check_unpaid "Billing_error 429"
    ~api_error_status:(Some 429) ~api_error_cause:Runtime_claude_turn.Billing_error;
  check_unpaid "Oauth_org_not_allowed 403"
    ~api_error_status:(Some 403) ~api_error_cause:Runtime_claude_turn.Oauth_org_not_allowed;
  match
    to_core
      (obs ~api_error_status:(Some 401) ~api_error_cause:Runtime_claude_turn.Billing_error)
  with
  | Agent_core.Error.Provider (Llm_provider.Error.AuthError { provider = "claude_code"; _ }) -> ()
  | other ->
    failf "Billing_error 401: expected AuthError, got %s" (Agent_core.Error.to_string other)
;;

let check_disposition label (expected : Keeper_provider_attempt_effect.t)
    (attempt : Keeper_official_client_attempt.outcome) =
  check string label
    (Keeper_provider_attempt_effect.to_string expected)
    (Keeper_provider_attempt_effect.to_string attempt.effect_disposition);
  check bool (label ^ ": rotation follows the disposition")
    (Keeper_provider_attempt_effect.allows_same_turn_retry expected)
    (Keeper_provider_attempt_effect.allows_same_turn_retry attempt.effect_disposition)
;;

let test_incomplete_user_write_timeout_is_fenced_only_when_built_ins_can_act () =
  let run ?required_native_posture base_path =
    with_fixture ~block_user_write:true [] (fun cli_path ->
      let attempt = run_direct_attempt ~admission_timeout_s:2.0 ?required_native_posture
          ~base_path ~cli_path ~goal:blocked_user_write_goal ~tools:[] () in
      (match attempt.result with
       | Error (Agent_core.Error.Api (Llm_provider.Retry.Timeout _)) -> ()
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "incomplete user-message write unexpectedly completed");
      attempt)
  in
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_fixture_yolo ~base_path ~keeper_name:"claude-pre-dispatch" (fun () ->
      run ~required_native_posture:Runtime_native_tools.Native_full base_path
      |> check_disposition "full: unknown delivery is recorded"
           Keeper_provider_attempt_effect.Observation_unavailable));
  let base_path = temp_workspace () in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    run base_path
    |> check_disposition "none: nothing outside MASC could act"
         Keeper_provider_attempt_effect.No_effect_observed)
;;

(* Under [none] the stream decides. A read-only MASC call, the granted schema
   lookup and response text leave the attempt rotatable after the client goes
   away; a built-in the grant does not name keeps it fenced. Who was shown the
   text is the walk's to report. Under [full] the closed transport alone fences
   because unintercepted mutating built-ins can run. *)
let test_a_closed_transport_is_judged_by_what_the_stream_showed () =
  let marker_param : Agent_core.Types.tool_param =
    { name = "marker"; description = "Fixture marker"; param_type = String; required = true }
  in
  let read_only_calls = ref 0 in
  let read_only_tool =
    Agent_core.Tool.create
      ~descriptor:
        (Agent_core.Tool.ordinary_descriptor
           ~call_effect:Agent_core.Tool.(Always Read_only)
           Agent_core.Tool_contract.Serial)
      ~name:"masc_probe"
      ~description:"Read one deterministic fixture value"
      ~parameters:[ marker_param ]
      (fun _input ->
        incr read_only_calls;
        Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
  in
  let attempt ?required_native_posture ~tools steps =
    let base_path = temp_workspace () in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
      with_fixture (steps @ [ Close_transport ]) (fun cli_path ->
        let run () =
          run_direct_attempt ?required_native_posture ~base_path ~cli_path
            ~goal:"CLOSE_AFTER_STREAM" ~tools ()
        in
        let attempt =
          match required_native_posture with
          | Some Runtime_native_tools.Native_full ->
            with_fixture_yolo ~base_path ~keeper_name:"claude-pre-dispatch" run
          | Some (Runtime_native_tools.Native_none | Runtime_native_tools.Native_read)
          | None -> run ()
        in
        (match attempt.result with
         | Error _ -> ()
         | Ok _ -> fail "a closed transport completed the turn");
        attempt))
  in
  attempt ~tools:[ read_only_tool ]
    [ Emit_and_read mcp_initialize
    ; Emit_and_read mcp_initialized_notification
    ; Emit_and_read mcp_list
    ; Emit_and_read mcp_call
    ]
  |> check_disposition "none: a read-only MASC call" Keeper_provider_attempt_effect.No_effect_observed;
  check int "read-only handler ran" 1 !read_only_calls;
  attempt ~tools:[]
    [ Emit (native_tool_call_block ~turn_id:"lookup" ~call_id:"lookup-call" ~tool_name:"ToolSearch") ]
  |> check_disposition "none: the granted schema lookup" Keeper_provider_attempt_effect.No_effect_observed;
  attempt ~tools:[]
    [ Emit (native_tool_call_block ~turn_id:"write" ~call_id:"write-call" ~tool_name:"Write") ]
  |> check_disposition "none: a built-in outside the grant fences" Keeper_provider_attempt_effect.Effect_attempted;
  attempt ~tools:[] [ Emit (assistant ~turn_id:"partial" "PARTIAL_ANSWER") ]
  |> check_disposition "none: partial text without live stream consumer stays rotatable"
       Keeper_provider_attempt_effect.No_effect_observed;
  attempt ~required_native_posture:Runtime_native_tools.Native_full ~tools:[] []
  |> check_disposition "full: closed transport alone fences because built-ins can mutate"
       Keeper_provider_attempt_effect.Observation_unavailable
;;

(* A one-shot walk over a two-candidate Claude Code lane: the first CLI, then
   the second. Returns the candidates attempted, in order, and the outcome. *)
let run_claude_failover_lane_with_stream
      ?live_stream_consumer
      ?on_event
      ~base_path
      ~first_cli
      ~second_cli
      ()
  =
  Masc_test_deps.declare_fixture_keeper
    ~base_path ~sandbox_profile:None "claude-fixture";
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let config_path = Filename.temp_file "masc-keeper-claude-failover-" ".toml" in
  let toml =
    Printf.sprintf
      "[providers.claude_first]\n\
       protocol = \"claude-code\"\n\
       command = %S\n\
       \n\
       [providers.claude_second]\n\
       protocol = \"claude-code\"\n\
       command = %S\n\
       \n\
       [runtime.services.claude-code.models.claude-fixture]\n\
       max-context = 200000\n\
       \n\
       [runtime.orders.claude_failover]\n\
       steps = [{ service = \"claude-code\", model = \"claude-fixture\", \
       accounts = [\"claude_first\", \"claude_second\"] }]\n\
       \n\
       [runtime]\n\
       default = \"claude_failover\"\n"
      first_cli
      second_cli
  in
  let attempted = ref [] in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists config_path then Sys.remove config_path;
      Keeper_tool_call_log.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       Out_channel.with_open_bin config_path (fun oc -> output_string oc toml);
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Eio_context.set_env env;
           Eio_context.with_test_env
             ~net:(Eio.Stdenv.net env)
             ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env)
             ~sw
             (fun () ->
                Runtime.init_default ~config_path |> Result.get_ok;
                let outcome =
                  Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "claude-fixture" })
                    ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
                    ~runtime_id:"claude_failover"
                    ~keeper_name:"claude-fixture"
                    ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                    ~goal:"FAILOVER_GOAL"
                    ~system_prompt:"pre-dispatch fixture system prompt"
                    ~tools:[]
                    ~agent_core_tools:[]
                    ~initial_messages:[]
                    ~raw_trace:None
                    ?live_stream_consumer
                    ?on_event
                    ~on_runtime_attempt:(fun (attempt : Keeper_turn_driver.runtime_attempt) ->
                      attempted := !attempted @ [ attempt.runtime_id ])
                    ~sw
                    ~net:(Eio.Stdenv.net env)
                    ()
                in
                !attempted, outcome))))
;;

let run_claude_failover_lane ~base_path ~first_cli ~second_cli =
  run_claude_failover_lane_with_stream ~base_path ~first_cli ~second_cli ()
;;

let test_streamed_text_to_live_consumer_fences_failover () =
  let base_path_live = temp_workspace () in
  let base_path_bg = temp_workspace () in
  Fun.protect
    ~finally:(fun () ->
      cleanup_tree base_path_live;
      cleanup_tree base_path_bg)
    (fun () ->
       with_fixture
         [ Emit (assistant ~turn_id:"partial-live" "ALREADY_STREAMED_TO_USER")
         ; Close_transport
         ]
         (fun partial_cli ->
            with_fixture
              [ Emit (assistant ~turn_id:"backup-answer" "DUPLICATE_BACKUP_REPLY")
              ; Emit (result ~turn_id:"backup-answer" "DUPLICATE_BACKUP_REPLY")
              ]
              (fun backup_cli ->
                 let streamed = ref [] in
                 let attempted_live, outcome_live =
                   run_claude_failover_lane_with_stream
                     ~on_event:(function
                       | Agent_core.Types.ContentBlockDelta { delta = TextDelta t; _ } ->
                         streamed := t :: !streamed
                       | _ -> ())
                     ~base_path:base_path_live
                     ~first_cli:partial_cli
                     ~second_cli:backup_cli
                     ()
                 in
                 check (list string) "live consumer received candidate 1 text"
                   [ "ALREADY_STREAMED_TO_USER" ] (List.rev !streamed);
                 check (list string)
                   "live stream consumer fences same-turn failover after Text_delta"
                   [ "claude_first.claude-fixture" ]
                   attempted_live;
                 (match outcome_live with
                  | Ok _ -> fail "fenced streamed turn unexpectedly rotated and succeeded"
                  | Error err ->
                    (match Keeper_internal_error.classify_masc_internal_error err with
                     | Some (Keeper_internal_error.Provider_attempt_effect_fenced _) -> ()
                     | _ ->
                       fail ("expected Provider_attempt_effect_fenced, got: "
                             ^ Agent_core.Error.to_string err)));
                 (* Autonomous keepalive turns always pass a non-None [on_event]
                    observer ([Keeper_autonomous_stream]) that isolates runtime
                    attempts via [response_scope]. Verify [live_stream_consumer_for_turn]
                    is [false] for autonomous turns even with [Some on_event], [true]
                    only for direct streaming turns, and that an autonomous observer
                    receiving partial [TextDelta] still rotates cleanly on zero-tool
                    [Native_none] transport drops. *)
                 check bool "Direct + Some on_event is live stream consumer" true
                   (Keeper_agent_run.For_testing.live_stream_consumer_for_turn
                      ~turn_kind:Turn_record.Direct
                      ~on_event:(Some (fun _ -> ())));
                 check bool "Direct + None on_event is not live stream consumer" false
                   (Keeper_agent_run.For_testing.live_stream_consumer_for_turn
                      ~turn_kind:Turn_record.Direct
                      ~on_event:None);
                 check bool "Autonomous + Some on_event is not live stream consumer" false
                   (Keeper_agent_run.For_testing.live_stream_consumer_for_turn
                      ~turn_kind:Turn_record.Autonomous
                      ~on_event:(Some (fun _ -> ())));
                 check bool "Autonomous + None on_event is not live stream consumer" false
                   (Keeper_agent_run.For_testing.live_stream_consumer_for_turn
                      ~turn_kind:Turn_record.Autonomous
                      ~on_event:None);
                 let bg_observed = ref [] in
                 let bg_on_event = function
                   | Agent_core.Types.ContentBlockDelta { delta = TextDelta t; _ } ->
                     bg_observed := t :: !bg_observed
                   | _ -> ()
                 in
                 let bg_live_stream_consumer =
                   Keeper_agent_run.For_testing.live_stream_consumer_for_turn
                     ~turn_kind:Turn_record.Autonomous
                     ~on_event:(Some bg_on_event)
                 in
                 let attempted_bg, outcome_bg =
                   run_claude_failover_lane_with_stream
                     ~live_stream_consumer:bg_live_stream_consumer
                     ~on_event:bg_on_event
                     ~base_path:base_path_bg
                     ~first_cli:partial_cli
                     ~second_cli:backup_cli
                     ()
                 in
                 check bool "autonomous observer still saw candidate 1 partial text" true
                   (List.mem "ALREADY_STREAMED_TO_USER" !bg_observed);
                 check (list string)
                   "autonomous observer still rotates on zero-tool Native_none transport drop"
                   [ "claude_first.claude-fixture"; "claude_second.claude-fixture" ]
                   attempted_bg;
                 match outcome_bg with
                 | Error err -> fail (Agent_core.Error.to_string err)
                 | Ok selected ->
                   check string "backup candidate answered"
                     "DUPLICATE_BACKUP_REPLY"
                     (keeper_response_text selected.run_result))))
;;

(* #47787: the first candidate's auth document is cut on every probe. The
   walk hands the turn to the second candidate, which answers it. *)
let test_cut_auth_probe_hands_the_turn_to_the_next_candidate () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~auth_body:"{\"loggedIn\":true," ~auth_exit:1 [] (fun cut_auth_cli ->
         with_fixture
           [ Emit (assistant ~turn_id:"turn-after-cut-auth" "MASC_CLAUDE_AUTH_FAILOVER_OK")
           ; Emit (result ~turn_id:"turn-after-cut-auth" "MASC_CLAUDE_AUTH_FAILOVER_OK")
           ]
           (fun fallback_cli ->
              let attempted, outcome =
                run_claude_failover_lane
                  ~base_path ~first_cli:cut_auth_cli ~second_cli:fallback_cli
              in
              check (list string)
                "cut auth probe rotates to the second candidate"
                [ "claude_first.claude-fixture"; "claude_second.claude-fixture" ]
                attempted;
              match outcome with
              | Error error -> fail (Agent_core.Error.to_string error)
              | Ok selected ->
                check string "selected fallback candidate"
                  "claude_second.claude-fixture" selected.selected_runtime_id;
                check string "fallback answer"
                  "MASC_CLAUDE_AUTH_FAILOVER_OK"
                  (keeper_response_text selected.run_result))))
;;

(* #42212: when a Claude Code child exits before the turn prompt is sent
   ([turn_admitted = false]), no turn was submitted, so [effect_disposition]
   stays [No_effect_observed] and the lane walk rotates to the next candidate.
   Under the default [none] posture an exit after the prompt is sent rotates
   too: nothing outside MASC's handlers could act and none ran. Under [full]
   the same exit is fenced
   ([test_a_closed_transport_is_judged_by_what_the_stream_showed]). *)
let test_exit_before_turn_admission_rotates_to_next_candidate () =
  let base_path = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture ~exit_before_turn_admitted:true [] (fun pre_admission_cli ->
         with_fixture
           [ Emit (assistant ~turn_id:"turn-fallback" "MASC_CLAUDE_FAILOVER_OK")
           ; Emit (result ~turn_id:"turn-fallback" "MASC_CLAUDE_FAILOVER_OK")
           ]
           (fun fallback_cli ->
              let direct =
                run_direct_attempt
                  ~base_path
                  ~cli_path:pre_admission_cli
                  ~goal:"PRE_ADMISSION_DIRECT"
                  ~tools:[]
                  ()
              in
              check string
                "pre-admission exit leaves effect disposition unobserved"
                "no_effect_observed"
                (Keeper_provider_attempt_effect.to_string direct.effect_disposition);
              (match direct.result with
               | Error error ->
                 (match Keeper_internal_error.classify_masc_internal_error error with
                  | Some
                      (Keeper_internal_error.Runtime_connection_closed
                         { runtime_id = "claude_code"; detail; turn_accepted = false }) ->
                    check string "stderr detail preserved"
                      "client died before turn admission" detail
                  | _ -> fail (Agent_core.Error.to_string error))
               | Ok _ -> fail "pre-admission exit completed the direct attempt");
              let attempted, outcome =
                run_claude_failover_lane
                  ~base_path
                  ~first_cli:pre_admission_cli
                  ~second_cli:fallback_cli
              in
              check (list string)
                "pre-admission exit rotates to second candidate"
                [ "claude_first.claude-fixture"; "claude_second.claude-fixture" ]
                attempted;
              match outcome with
              | Error error -> fail (Agent_core.Error.to_string error)
              | Ok selected ->
                check string "selected fallback candidate"
                  "claude_second.claude-fixture" selected.selected_runtime_id;
                check string "fallback answer"
                  "MASC_CLAUDE_FAILOVER_OK"
                  (keeper_response_text selected.run_result))));
  let post_admission_base = temp_workspace () in
  Fun.protect
    ~finally:(fun () -> cleanup_tree post_admission_base)
    (fun () ->
       with_fixture [ Close_transport ] (fun post_admission_cli ->
         with_fixture
           [ Emit (assistant ~turn_id:"turn-after-exit" "MASC_CLAUDE_POST_ADMISSION_OK")
           ; Emit (result ~turn_id:"turn-after-exit" "MASC_CLAUDE_POST_ADMISSION_OK")
           ]
           (fun fallback_cli ->
              let attempted, outcome =
                run_claude_failover_lane
                  ~base_path:post_admission_base
                  ~first_cli:post_admission_cli
                  ~second_cli:fallback_cli
              in
              check (list string)
                "post-admission exit under none rotates to second candidate"
                [ "claude_first.claude-fixture"; "claude_second.claude-fixture" ]
                attempted;
              match outcome with
              | Error error -> fail (Agent_core.Error.to_string error)
              | Ok selected ->
                check string "selected fallback candidate"
                  "claude_second.claude-fixture" selected.selected_runtime_id;
                check string "fallback answer"
                  "MASC_CLAUDE_POST_ADMISSION_OK"
                  (keeper_response_text selected.run_result))))
;;

(* #39768: an exception nothing in the runtime expected -- here the refused
   process-group signal that ended a finished turn -- is a masc internal
   failure. As a protocol error it read "Parse error" although nothing was
   misread. The lane walk stops on either; test_keeper_rotation_eligibility_census
   pins that. *)
let test_an_unhandled_runtime_exception_is_internal () =
  let exn_repr = "Unix.Unix_error(Unix.EPERM, \"kill\", \"\")" in
  let core =
    Keeper_claude_code_runtime.For_testing.claude_error_to_core_error
      (Runtime_claude_error.Unhandled_exception exn_repr)
  in
  match Keeper_internal_error.classify_masc_internal_error core with
  | Some
      (Keeper_internal_error.Internal_unhandled_exception
         { site; exn_repr = recorded; transport_error_kind }) ->
    check string "site" "claude_code.runtime_boundary" site;
    check string "exception" exn_repr recorded;
    check bool "not a transport failure" true (Option.is_none transport_error_kind)
  | Some _ | None ->
    failf
      "an unhandled runtime exception must be a masc internal error, got %s"
      (Agent_core.Error.to_string core)
;;

(* No failure names a host exception. What the client did is unknown, so the
   next claim starts a fresh session rather than resuming one of unknown
   state. *)
let test_an_unhandled_runtime_exception_recovers_as_protocol_failed () =
  let map = Keeper_claude_code_runtime.For_testing.session_failure_of_client_error in
  check bool "the recorded failure"
    (map (Runtime_claude_error.Unhandled_exception "Failure(\"boom\")")
    = Keeper_official_client_session_store.(Recovery Protocol_failed))
    true
;;

let suites =
  [ ( "refusals and quotas"
    , [ test_case "native Gate resume refused as full ends the Gate and frees the session" `Quick
            (test_keeper_shrinks_history_after_statusless_context_error
               ~native_gate:true
               ~overflow_frames:[ blocking_limit_diagnostic; blocking_limit_result ])
      ; test_case
            "shrinks history after the CLI's blocking_limit refusal"
            `Quick
            (test_keeper_shrinks_history_after_statusless_context_error
               ~overflow_frames:[ blocking_limit_diagnostic; blocking_limit_result ])
      ; test_case
            "shrinks history after the CLI's rapid_refill_breaker refusal"
            `Quick
            (test_keeper_shrinks_history_after_statusless_context_error
               ~overflow_frames:[ rapid_refill_breaker_diagnostic; rapid_refill_breaker_result ])
      ; test_case
            "does not retry context error after tool effect"
            `Quick
            test_keeper_does_not_retry_context_error_after_tool_effect
      ; test_case
            "context overflow maps to input-rejected recovery"
            `Quick
            test_context_overflow_maps_to_input_rejected_recovery
      ; test_case "Gate resume overflow is session-full" `Quick
            test_gate_resume_overflow_is_session_full
      ; test_case
            "pre-effect provider rejection keeps failover open"
            `Quick
            test_pre_effect_provider_rejection_keeps_failover_open
      ; test_case "quota enters recovery" `Quick test_quota_enters_typed_recovery
      ; test_case "a dated quota refusal rests the Keeper" `Quick
            (test_dated_quota_refusal_rests_the_keeper 3600)
      ; test_case "a weekly CLI reset survives the retry hint cap" `Quick
            (test_dated_quota_refusal_rests_the_keeper 604800)
      ; test_case "an unrepresentable reset leaves the quota undated" `Quick
            test_unrepresentable_reset_is_undated
      ; test_case "a 429 after an allowed event is a turn failure" `Quick
            test_a_429_after_an_allowed_event_is_a_turn_failure
      ; test_case "only a spent window is a hard quota" `Quick
            test_only_a_spent_window_is_a_hard_quota
      ; test_case "a fenced dated quota refusal is a turn failure" `Quick
            test_a_fenced_dated_quota_refusal_is_a_turn_failure
      ; test_case "access refusal preserves structured status and rotation" `Quick
            test_access_refusal_uses_status_and_keeps_pre_effect_rotation
      ; test_case "a login past its time limit routes as auth failed" `Quick
            test_login_past_its_time_limit_routes_as_auth_failed
      ; test_case "an auth cause with another HTTP status is not auth failed" `Quick
            test_auth_cause_with_another_http_status_is_not_auth_failed
      ; test_case "resumed org_config_required_unavailable preserves settled session" `Quick
            test_resume_org_config_unavailable_preserves_session_and_routes_retryable
      ; test_case "resumed org_config_refused routes as auth failed" `Quick
            test_resume_org_config_refused_routes_as_auth_failed
      ; test_case "access refusal after native tool remains fenced" `Quick
            test_access_refusal_after_native_tool_remains_fenced
      ; test_case "quota after tool effect remains fenced" `Quick
            test_quota_after_tool_effect_remains_fenced
      ; test_case "quota after native tool remains fenced" `Quick
            test_quota_after_native_tool_remains_fenced
      ; test_case
            "spawn failure fences the claim for recovery"
            `Quick
            test_spawn_failure_fences_claim
      ; test_case
            "unshrinkable blocking_limit reports no effect"
            `Quick
            (test_unshrinkable_context_limit_reports_no_effect
               ~overflow_frames:[ blocking_limit_diagnostic; blocking_limit_result ])
      ; test_case
            "unshrinkable rapid_refill_breaker without activity reports no effect"
            `Quick
            (test_unshrinkable_context_limit_reports_no_effect
               ~overflow_frames:[ rapid_refill_breaker_diagnostic; rapid_refill_breaker_result ])
      ; test_case
            "a closed client connection is typed"
            `Quick
            test_a_closed_client_connection_is_typed
      ; test_case
            "claude error cause priority maps billing/oauth_org to an unpaid account and 401 to AuthError"
            `Quick
            test_claude_error_cause_priority_to_core_error
      ; test_case "incomplete user write timeout is fenced only when built-ins can act" `Quick
            test_incomplete_user_write_timeout_is_fenced_only_when_built_ins_can_act
      ; test_case "a closed transport is judged by what the stream showed" `Quick
            test_a_closed_transport_is_judged_by_what_the_stream_showed
      ; test_case "non-empty streamed Text_delta to live consumer fences same-turn failover" `Quick
            test_streamed_text_to_live_consumer_fences_failover
      ; test_case
            "a process exit before turn admission rotates to the next lane candidate"
            `Quick
            test_exit_before_turn_admission_rotates_to_next_candidate
      ; test_case
            "a cut auth probe hands the turn to the next lane candidate"
            `Quick
            test_cut_auth_probe_hands_the_turn_to_the_next_candidate
      ; test_case
            "an unhandled runtime exception is a masc internal error"
            `Quick
            test_an_unhandled_runtime_exception_is_internal
      ; test_case
            "an unhandled runtime exception recovers as protocol failed"
            `Quick
            test_an_unhandled_runtime_exception_recovers_as_protocol_failed
      ] )
  ]
