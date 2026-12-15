(** Keeper turn states, labels and stop-signal transitions. *)

module F = Turn_fsm

let test_turn_state_labels_cover_every_variant () =
  let pairs : (F.any_state * string) list =
    [ F.Any F.Idle, "idle"
    ; F.Any F.Phase_gating, "phase_gating"
    ; F.Any F.Runtime_routing, "runtime_routing"
    ; F.Any F.Awaiting_provider, "awaiting_provider"
    ; F.Any F.Streaming, "streaming"
    ; F.Any F.Awaiting_tool_result, "awaiting_tool"
    ; F.Any F.Completing, "completing"
    ; F.Any F.Done, "done"
    ; F.Any (F.Failed (F.Failure_runtime_error "x")), "failed:runtime_error"
    ; ( F.Any (F.Failed (F.Failure_provider_error { kind = "k"; detail = "d" }))
      , "failed:provider_error" )
    ; F.Any (F.Cancelled F.Cancelled_supervisor_stop), "cancelled:supervisor_stop"
    ]
  in
  List.iter
    (fun (F.Any s, expected) ->
       Alcotest.(check string)
         ("turn_state_label " ^ expected)
         expected
         (F.turn_state_label s))
    pairs
;;

let check_action ?ctx expected ~from_state ~to_state =
  match F.classify_transition ?ctx ~from_state ~to_state () with
  | Some actual ->
    Alcotest.(check string)
      ("transition action " ^ F.transition_action_label expected)
      (F.transition_action_label expected)
      (F.transition_action_label actual)
  | None ->
    Alcotest.failf
      "expected transition action %s for %s -> %s"
      (F.transition_action_label expected)
      (F.turn_state_label from_state)
      (F.turn_state_label to_state)
;;

let test_transition_actions () =
  check_action F.StartTurn ~from_state:F.Idle ~to_state:F.Phase_gating;
  check_action F.PhaseGateSkip ~from_state:F.Phase_gating ~to_state:F.Done;
  check_action F.PhaseGateOk ~from_state:F.Phase_gating ~to_state:F.Runtime_routing;
  check_action F.RuntimeRouted ~from_state:F.Runtime_routing ~to_state:F.Awaiting_provider;
  check_action
    F.RuntimeUnavailable
    ~from_state:F.Runtime_routing
    ~to_state:
      (F.Failed (F.Failure_runtime_unavailable { base = "ollama"; resolved = None }));
  check_action
    F.ProviderError
    ~from_state:F.Runtime_routing
    ~to_state:
      (F.Failed (F.Failure_provider_error { kind = "openai"; detail = "rate_limit" }));
  check_action F.ProviderResponded ~from_state:F.Awaiting_provider ~to_state:F.Streaming;
  check_action
    F.ProviderTimeout
    ~from_state:F.Awaiting_provider
    ~to_state:(F.Cancelled F.Cancelled_provider_timeout);
  check_action F.StreamYieldsTool ~from_state:F.Streaming ~to_state:F.Awaiting_tool_result;
  check_action F.ToolReturned ~from_state:F.Awaiting_tool_result ~to_state:F.Streaming;
  (* A provider timeout out of awaiting_tool is a named
     action — ProviderTimeout's symmetric counterpart — so the audit trail
     can say which edge ended a timed-out turn instead of falling into the
     stop-signal arm's classified-gap WARN. *)
  check_action
    F.ToolTimeout
    ~from_state:F.Awaiting_tool_result
    ~to_state:(F.Cancelled F.Cancelled_provider_timeout);
  check_action F.StreamComplete ~from_state:F.Streaming ~to_state:F.Completing;
  check_action
    F.ReceiptLost
    ~from_state:F.Streaming
    ~to_state:
      (F.Failed (F.Failure_receipt_lost { primary_error = "io"; fallback_path = None }));
  check_action
    F.ProviderError
    ~from_state:F.Streaming
    ~to_state:
      (F.Failed (F.Failure_provider_error { kind = "openai"; detail = "rate_limit" }));
  check_action
    F.ProviderTimeout
    ~from_state:F.Streaming
    ~to_state:(F.Cancelled F.Cancelled_provider_timeout);
  check_action F.FinishTurn ~from_state:F.Completing ~to_state:F.Done;
  check_action
    F.ReceiptLost
    ~from_state:F.Completing
    ~to_state:
      (F.Failed (F.Failure_receipt_lost { primary_error = "io"; fallback_path = None }));
  check_action
    F.GenericFail
    ~from_state:F.Streaming
    ~to_state:(F.Failed (F.Failure_runtime_error "boom"));
  let stop_raised_ctx =
    { F.stop_signaled_before = false; stop_signaled_after = true }
  in
  check_action ~ctx:stop_raised_ctx
    F.SupervisorRequestsStop ~from_state:F.Streaming ~to_state:F.Streaming;
  check_action
    F.HonorStopSignal
    ~from_state:F.Streaming
    ~to_state:(F.Cancelled F.Cancelled_supervisor_stop);
  check_action F.TerminalStutter ~from_state:F.Done ~to_state:F.Done
;;

let test_invalid_transition_rejected () =
  match F.assert_transition_allowed ~from_state:F.Idle ~to_state:F.Done () with
  | Error violation ->
    Alcotest.(check string)
      "invalid edge from state"
      "idle"
      (F.any_state_symbol violation.from_state);
    Alcotest.(check string)
      "invalid edge to state"
      "done"
      (F.any_state_symbol violation.to_state)
  | Ok action ->
    Alcotest.failf
      "Idle -> Done unexpectedly classified as %s"
      (F.transition_action_label action)
;;

let test_stop_signaled_blocks_forward_transitions () =
  let stop_active_ctx =
    { F.stop_signaled_before = true; stop_signaled_after = true }
  in
  (* StartTurn must be rejected when stop_signaled is already active *)
  (match F.classify_transition ~ctx:stop_active_ctx
            ~from_state:F.Idle ~to_state:F.Phase_gating () with
   | None -> ()
   | Some action ->
     Alcotest.failf
       "StartTurn should be blocked by stop_signaled, got %s"
       (F.transition_action_label action));
  (* PhaseGateOk must be rejected when stop_signaled is active *)
  (match F.classify_transition ~ctx:stop_active_ctx
            ~from_state:F.Phase_gating ~to_state:F.Runtime_routing () with
   | None -> ()
   | Some action ->
     Alcotest.failf
       "PhaseGateOk should be blocked by stop_signaled, got %s"
       (F.transition_action_label action))
;;

let test_omitted_stop_context_classifies_same_state_as_stop () =
  (* Without the orthogonal stop context, an active-state self transition
     classifies as [SupervisorRequestsStop]. *)
  match F.classify_transition ~from_state:F.Streaming ~to_state:F.Streaming () with
  | Some F.SupervisorRequestsStop -> ()
  | None -> Alcotest.fail "omitted ctx should classify as SupervisorRequestsStop"
  | Some action ->
    Alcotest.failf
      "omitted ctx should be SupervisorRequestsStop, got %s"
      (F.transition_action_label action)
;;

let test_supervisor_requests_stop_requires_signal_transition () =
  (* stop_signaled staying false -> false should NOT be SupervisorRequestsStop *)
  let no_signal_ctx =
    { F.stop_signaled_before = false; F.stop_signaled_after = false }
  in
  (match F.classify_transition ~ctx:no_signal_ctx
            ~from_state:F.Streaming ~to_state:F.Streaming () with
   | None -> ()
   | Some action ->
     Alcotest.failf
       "same-state with no signal change should be None, got %s"
       (F.transition_action_label action));
  (* stop_signaled already true and staying true should NOT be SupervisorRequestsStop *)
  let signal_already_true_ctx =
    { F.stop_signaled_before = true; F.stop_signaled_after = true }
  in
  (match F.classify_transition ~ctx:signal_already_true_ctx
            ~from_state:F.Streaming ~to_state:F.Streaming () with
   | None -> ()
   | Some action ->
     Alcotest.failf
      "same-state with signal already true should be None, got %s"
      (F.transition_action_label action))
;;

let test_honor_stop_signal_requires_active_signal_context () =
  let no_signal_ctx =
    { F.stop_signaled_before = false; F.stop_signaled_after = false }
  in
  (match F.classify_transition ~ctx:no_signal_ctx
            ~from_state:F.Streaming
            ~to_state:(F.Cancelled F.Cancelled_supervisor_stop) () with
   | None -> ()
   | Some action ->
     Alcotest.failf
       "HonorStopSignal should require active stop context, got %s"
       (F.transition_action_label action));
  let stop_active_ctx =
    { F.stop_signaled_before = true; F.stop_signaled_after = true }
  in
  match F.classify_transition ~ctx:stop_active_ctx
          ~from_state:F.Streaming
          ~to_state:(F.Cancelled F.Cancelled_supervisor_stop) () with
  | Some F.HonorStopSignal -> ()
  | None -> Alcotest.fail "active stop context should allow HonorStopSignal"
  | Some action ->
    Alcotest.failf
      "active stop context should be HonorStopSignal, got %s"
      (F.transition_action_label action)
;;

let test_terminal_stutter_requires_unchanged_stop_context () =
  let stop_changed_ctx =
    { F.stop_signaled_before = false; F.stop_signaled_after = true }
  in
  (match F.classify_transition ~ctx:stop_changed_ctx
            ~from_state:F.Done ~to_state:F.Done () with
   | None -> ()
   | Some action ->
     Alcotest.failf
       "TerminalStutter should reject changed stop context, got %s"
       (F.transition_action_label action));
  let stop_unchanged_ctx =
    { F.stop_signaled_before = true; F.stop_signaled_after = true }
  in
  match F.classify_transition ~ctx:stop_unchanged_ctx
          ~from_state:F.Done ~to_state:F.Done () with
  | Some F.TerminalStutter -> ()
  | None -> Alcotest.fail "unchanged terminal stop context should stutter"
  | Some action ->
    Alcotest.failf
      "unchanged terminal stop context should be TerminalStutter, got %s"
      (F.transition_action_label action)
;;

let test_cancel_reason_labels_documented () =
  let pairs : (F.cancel_reason * string) list =
    [ F.Cancelled_supervisor_stop, "supervisor_stop"
    ; F.Cancelled_external, "external_cancel"
    ; F.Cancelled_provider_timeout, "provider_timeout"
    ; F.Cancelled_input_required, "input_required"
    ]
  in
  List.iter
    (fun (r, expected) ->
       Alcotest.(check string)
         ("cancel_reason " ^ expected)
         expected
         (F.cancel_reason_label r))
    pairs
;;

let test_failure_reason_labels_documented () =
  let pairs : (F.failure_reason * string) list =
    [ ( F.Failure_runtime_unavailable { base = "ollama:7b"; resolved = None }
      , "runtime_unavailable" )
    ; F.Failure_provider_error { kind = "k"; detail = "d" }, "provider_error"
    ; F.Failure_receipt_lost { primary_error = "e"; fallback_path = None }, "receipt_lost"
    ; F.Failure_runtime_error "msg", "runtime_error"
    ; ( F.Failure_unexpected_exception { exn = "Boom"; backtrace = None }
      , "unexpected_exception" )
    ]
  in
  List.iter
    (fun (r, expected) ->
       Alcotest.(check string)
         ("failure_reason " ^ expected)
         expected
         (F.failure_reason_label r))
    pairs
;;

let all_observable_states : F.any_state list =
  [ F.Any F.Idle
  ; F.Any F.Phase_gating
  ; F.Any F.Runtime_routing
  ; F.Any F.Awaiting_provider
  ; F.Any F.Streaming
  ; F.Any F.Awaiting_tool_result
  ; F.Any F.Completing
  ; F.Any F.Done
  ; F.Any (F.Failed (F.Failure_runtime_unavailable { base = "ollama"; resolved = None }))
  ; F.Any (F.Failed (F.Failure_provider_error { kind = "k"; detail = "d" }))
  ; F.Any (F.Failed (F.Failure_receipt_lost { primary_error = "io"; fallback_path = None }))
  ; F.Any (F.Failed (F.Failure_runtime_error "err"))
  ; F.Any (F.Failed (F.Failure_unexpected_exception { exn = "Boom"; backtrace = None }))
  ; F.Any (F.Cancelled F.Cancelled_supervisor_stop)
  ; F.Any (F.Cancelled F.Cancelled_external)
  ; F.Any (F.Cancelled F.Cancelled_provider_timeout)
  ; F.Any (F.Cancelled F.Cancelled_input_required)
  ]
;;

let all_ctx_options : F.transition_context option list =
  [ None
  ; Some { F.stop_signaled_before = false; stop_signaled_after = false }
  ; Some { F.stop_signaled_before = false; stop_signaled_after = true }
  ; Some { F.stop_signaled_before = true; stop_signaled_after = false }
  ; Some { F.stop_signaled_before = true; stop_signaled_after = true }
  ]
;;

let ctx_label = function
  | None -> "None"
  | Some { F.stop_signaled_before; stop_signaled_after } ->
    Printf.sprintf "Some(%b->%b)" stop_signaled_before stop_signaled_after
;;

let oracle_is_active = function
  | F.Any
      ( F.Phase_gating
      | F.Runtime_routing
      | F.Awaiting_provider
      | F.Streaming
      | F.Awaiting_tool_result
      | F.Completing ) -> true
  | F.Any (F.Idle | F.Done | F.Failed _ | F.Cancelled _) -> false
;;

let oracle_is_terminal = function
  | F.Any (F.Done | F.Failed _ | F.Cancelled _) -> true
  | F.Any
      ( F.Idle
      | F.Phase_gating
      | F.Runtime_routing
      | F.Awaiting_provider
      | F.Streaming
      | F.Awaiting_tool_result
      | F.Completing ) -> false
;;

let oracle_same_active_state a b =
  match a, b with
  | F.Any F.Phase_gating, F.Any F.Phase_gating
  | F.Any F.Runtime_routing, F.Any F.Runtime_routing
  | F.Any F.Awaiting_provider, F.Any F.Awaiting_provider
  | F.Any F.Streaming, F.Any F.Streaming
  | F.Any F.Awaiting_tool_result, F.Any F.Awaiting_tool_result
  | F.Any F.Completing, F.Any F.Completing -> true
  | _ -> false
;;

let oracle_same_terminal_observable a b =
  match a, b with
  | F.Any F.Done, F.Any F.Done -> true
  | ( F.Any (F.Failed (F.Failure_runtime_unavailable _))
    , F.Any (F.Failed (F.Failure_runtime_unavailable _)) )
  | ( F.Any (F.Failed (F.Failure_provider_error _))
    , F.Any (F.Failed (F.Failure_provider_error _)) )
  | ( F.Any (F.Failed (F.Failure_receipt_lost _))
    , F.Any (F.Failed (F.Failure_receipt_lost _)) )
  | ( F.Any (F.Failed (F.Failure_runtime_error _))
    , F.Any (F.Failed (F.Failure_runtime_error _)) )
  | ( F.Any (F.Failed (F.Failure_unexpected_exception _))
    , F.Any (F.Failed (F.Failure_unexpected_exception _)) ) -> true
  | ( F.Any (F.Cancelled F.Cancelled_supervisor_stop)
    , F.Any (F.Cancelled F.Cancelled_supervisor_stop) )
  | F.Any (F.Cancelled F.Cancelled_external), F.Any (F.Cancelled F.Cancelled_external)
  | ( F.Any (F.Cancelled F.Cancelled_provider_timeout)
    , F.Any (F.Cancelled F.Cancelled_provider_timeout) )
  | ( F.Any (F.Cancelled F.Cancelled_input_required)
    , F.Any (F.Cancelled F.Cancelled_input_required) ) -> true
  | _ -> false
;;

let oracle_classify ctx from_any to_any : F.transition_action option =
  let stop_before =
    match ctx with
    | None -> false
    | Some c -> c.F.stop_signaled_before
  in
  let stop_unchanged =
    match ctx with
    | None -> true
    | Some c -> Bool.equal c.F.stop_signaled_before c.F.stop_signaled_after
  in
  let honor_allowed =
    match ctx with
    | None -> true
    | Some c -> c.F.stop_signaled_before
  in
  let sup_allowed =
    match ctx with
    | None -> true
    | Some c -> (not c.F.stop_signaled_before) && c.F.stop_signaled_after
  in
  match from_any, to_any with
  | F.Any F.Idle, F.Any F.Phase_gating when not stop_before -> Some F.StartTurn
  | F.Any F.Phase_gating, F.Any F.Done when not stop_before -> Some F.PhaseGateSkip
  | F.Any F.Phase_gating, F.Any F.Runtime_routing when not stop_before -> Some F.PhaseGateOk
  | F.Any F.Runtime_routing, F.Any F.Awaiting_provider when not stop_before ->
    Some F.RuntimeRouted
  | F.Any F.Runtime_routing, F.Any (F.Failed (F.Failure_runtime_unavailable _))
    when not stop_before ->
    Some F.RuntimeUnavailable
  | F.Any F.Runtime_routing, F.Any (F.Failed (F.Failure_provider_error _))
    when not stop_before ->
    Some F.ProviderError
  | F.Any F.Awaiting_provider, F.Any F.Streaming when not stop_before ->
    Some F.ProviderResponded
  | F.Any F.Awaiting_provider, F.Any (F.Cancelled F.Cancelled_provider_timeout)
    when not stop_before ->
    Some F.ProviderTimeout
  | F.Any F.Streaming, F.Any F.Awaiting_tool_result when not stop_before ->
    Some F.StreamYieldsTool
  | F.Any F.Awaiting_tool_result, F.Any F.Streaming when not stop_before ->
    Some F.ToolReturned
  | F.Any F.Awaiting_tool_result, F.Any (F.Cancelled F.Cancelled_provider_timeout)
    when not stop_before ->
    Some F.ToolTimeout
  | F.Any F.Streaming, F.Any F.Completing when not stop_before -> Some F.StreamComplete
  | F.Any F.Streaming, F.Any (F.Failed (F.Failure_receipt_lost _)) when not stop_before ->
    Some F.ReceiptLost
  | F.Any F.Streaming, F.Any (F.Failed (F.Failure_provider_error _)) when not stop_before ->
    Some F.ProviderError
  | F.Any F.Streaming, F.Any (F.Cancelled F.Cancelled_provider_timeout) when not stop_before ->
    Some F.ProviderTimeout
  | F.Any F.Streaming, F.Any (F.Cancelled F.Cancelled_external)
  | F.Any F.Awaiting_tool_result, F.Any (F.Cancelled F.Cancelled_external) when not stop_before ->
    Some F.ExternalCancel
  | F.Any F.Streaming, F.Any (F.Cancelled F.Cancelled_input_required)
  | F.Any F.Awaiting_tool_result, F.Any (F.Cancelled F.Cancelled_input_required) when not stop_before ->
    Some F.InputRequired
  | F.Any F.Completing, F.Any F.Done when not stop_before -> Some F.FinishTurn
  | F.Any F.Completing, F.Any (F.Failed (F.Failure_receipt_lost _)) when not stop_before ->
    Some F.ReceiptLost
  | _, F.Any (F.Failed _) when oracle_is_active from_any -> Some F.GenericFail
  | _, F.Any (F.Cancelled _) when oracle_is_active from_any && honor_allowed ->
    Some F.HonorStopSignal
  | _, _ when sup_allowed && oracle_same_active_state from_any to_any ->
    Some F.SupervisorRequestsStop
  | _, _
    when oracle_is_terminal from_any
         && oracle_is_terminal to_any
         && stop_unchanged
         && oracle_same_terminal_observable from_any to_any ->
    Some F.TerminalStutter
  | _ -> None
;;

let action_opt_label = function
  | None -> "None"
  | Some act -> "Some " ^ F.transition_action_label act
;;

let test_exhaustive_1445_matrix_and_laws_parity () =
  let checked = ref 0 in
  let realized_explicit = Hashtbl.create 32 in
  List.iter
    (fun ctx ->
       List.iter
         (fun (F.Any from_state as from_any) ->
            List.iter
              (fun (F.Any to_state as to_any) ->
                 incr checked;
                 let actual = F.classify_transition ?ctx ~from_state ~to_state () in
                 let expected = oracle_classify ctx from_any to_any in
                 Alcotest.(check string)
                   (Printf.sprintf
                      "matrix cell [%s] %s -> %s"
                      (ctx_label ctx)
                      (F.turn_state_label from_state)
                      (F.turn_state_label to_state))
                   (action_opt_label expected)
                   (action_opt_label actual);
                 (match ctx, actual with
                  | Some _, Some act ->
                    Hashtbl.replace realized_explicit (F.transition_action_label act) ()
                  | None, _ | Some _, None -> ());
                 match F.assert_transition_allowed ?ctx ~from_state ~to_state (), actual with
                 | Ok act_res, Some act_cls ->
                   Alcotest.(check string)
                     "assert_transition_allowed Ok matches classify_transition"
                     (F.transition_action_label act_cls)
                     (F.transition_action_label act_res)
                 | Error v, None ->
                   Alcotest.(check string)
                     "violation from_state"
                     (F.state_symbol from_state)
                     (F.any_state_symbol v.from_state);
                   Alcotest.(check string)
                     "violation to_state"
                     (F.state_symbol to_state)
                     (F.any_state_symbol v.to_state)
                 | Ok _, None | Error _, Some _ ->
                   Alcotest.fail "assert_transition_allowed disagreed with classify_transition")
              all_observable_states)
         all_observable_states)
    all_ctx_options;
  Alcotest.(check int) "5 x 17 x 17 matrix cells checked" 1445 !checked;
  let expected_action_order =
    [ "StartTurn"
    ; "PhaseGateSkip"
    ; "PhaseGateOk"
    ; "RuntimeRouted"
    ; "RuntimeUnavailable"
    ; "ProviderResponded"
    ; "ProviderTimeout"
    ; "StreamYieldsTool"
    ; "ToolReturned"
    ; "ToolTimeout"
    ; "StreamComplete"
    ; "FinishTurn"
    ; "ReceiptLost"
    ; "ProviderError"
    ; "GenericFail"
    ; "SupervisorRequestsStop"
    ; "HonorStopSignal"
    ; "TerminalStutter"
    ; "ExternalCancel"
    ; "InputRequired"
    ]
  in
  Alcotest.(check (list string))
    "all_transition_actions exact order"
    expected_action_order
    (List.map F.transition_action_label F.all_transition_actions);
  List.iter
    (fun act ->
       let label = F.transition_action_label act in
       Alcotest.(check bool)
         ("explicit ctx realizes " ^ label)
         true
         (Hashtbl.mem realized_explicit label))
    F.all_transition_actions
;;

let test_failure_payload_invariance_on_terminal_stutter_and_failures () =
  let same_kind_pairs : (F.failure_reason * F.failure_reason) list =
    [ ( F.Failure_runtime_unavailable { base = "a"; resolved = None }
      , F.Failure_runtime_unavailable { base = "b"; resolved = Some "c" } )
    ; ( F.Failure_provider_error { kind = "k1"; detail = "d1" }
      , F.Failure_provider_error { kind = "k2"; detail = "d2" } )
    ; ( F.Failure_receipt_lost { primary_error = "e1"; fallback_path = None }
      , F.Failure_receipt_lost { primary_error = "e2"; fallback_path = Some "/tmp/f" } )
    ; F.Failure_runtime_error "err1", F.Failure_runtime_error "err2"
    ; ( F.Failure_unexpected_exception { exn = "E1"; backtrace = None }
      , F.Failure_unexpected_exception { exn = "E2"; backtrace = Some "bt" } )
    ]
  in
  let unchanged = { F.stop_signaled_before = false; stop_signaled_after = false } in
  List.iter
    (fun (r1, r2) ->
       check_action
         ~ctx:unchanged
         F.TerminalStutter
         ~from_state:(F.Failed r1)
         ~to_state:(F.Failed r2))
    same_kind_pairs;
  (* Payload invariance on active -> Failed structured edges *)
  check_action
    ~ctx:unchanged
    F.RuntimeUnavailable
    ~from_state:F.Runtime_routing
    ~to_state:(F.Failed (F.Failure_runtime_unavailable { base = "x"; resolved = Some "y" }));
  check_action
    ~ctx:unchanged
    F.ProviderError
    ~from_state:F.Streaming
    ~to_state:(F.Failed (F.Failure_provider_error { kind = "anthropic"; detail = "500" }));
  check_action
    ~ctx:unchanged
    F.ReceiptLost
    ~from_state:F.Completing
    ~to_state:(F.Failed (F.Failure_receipt_lost { primary_error = "disk"; fallback_path = Some "/fb" }));
  check_action
    ~ctx:unchanged
    F.GenericFail
    ~from_state:F.Phase_gating
    ~to_state:(F.Failed (F.Failure_unexpected_exception { exn = "Sys_error"; backtrace = Some "bt" }));
  (* Distinct failure constructors and distinct cancel reasons must never stutter *)
  (match
     F.classify_transition
       ~ctx:unchanged
       ~from_state:(F.Failed (F.Failure_runtime_error "a"))
       ~to_state:(F.Failed (F.Failure_provider_error { kind = "k"; detail = "d" }))
       ()
   with
   | None -> ()
   | Some act ->
     Alcotest.failf
       "cross-kind Failed stutter must be rejected, got %s"
       (F.transition_action_label act));
  (match
     F.classify_transition
       ~ctx:unchanged
       ~from_state:(F.Cancelled F.Cancelled_supervisor_stop)
       ~to_state:(F.Cancelled F.Cancelled_external)
       ()
   with
   | None -> ()
   | Some act ->
     Alcotest.failf
       "cross-kind Cancelled stutter must be rejected, got %s"
       (F.transition_action_label act));
  (* Explicit stop_signaled_before = true fallthrough behaviors *)
  let stop_active = { F.stop_signaled_before = true; stop_signaled_after = true } in
  check_action
    ~ctx:stop_active
    F.GenericFail
    ~from_state:F.Runtime_routing
    ~to_state:(F.Failed (F.Failure_runtime_unavailable { base = "ollama"; resolved = None }));
  check_action
    ~ctx:stop_active
    F.GenericFail
    ~from_state:F.Streaming
    ~to_state:(F.Failed (F.Failure_receipt_lost { primary_error = "io"; fallback_path = None }));
  check_action
    ~ctx:stop_active
    F.HonorStopSignal
    ~from_state:F.Awaiting_provider
    ~to_state:(F.Cancelled F.Cancelled_provider_timeout);
  check_action
    ~ctx:stop_active
    F.HonorStopSignal
    ~from_state:F.Awaiting_tool_result
    ~to_state:(F.Cancelled F.Cancelled_provider_timeout);
  match
    F.classify_transition
      ~ctx:stop_active
      ~from_state:F.Completing
      ~to_state:F.Done
      ()
  with
  | None -> ()
  | Some act ->
    Alcotest.failf
      "Completing -> Done must be rejected when stop_signaled is active, got %s"
      (F.transition_action_label act)
;;

let test_state_predicates_partition_and_symbol_sets () =
  let states : F.any_state list =
    [ F.Any F.Idle; F.Any F.Phase_gating; F.Any F.Runtime_routing
    ; F.Any F.Awaiting_provider; F.Any F.Streaming; F.Any F.Awaiting_tool_result
    ; F.Any F.Completing; F.Any F.Done; F.Any (F.Failed (F.Failure_runtime_error "detail"))
    ; F.Any (F.Cancelled F.Cancelled_supervisor_stop) ]
  in
  Alcotest.(check (list string)) "audit names omit failure details"
    [ "idle"; "phase_gating"; "runtime_routing"; "awaiting_provider"; "streaming"
    ; "awaiting_tool"; "completing"; "done"; "failed"; "cancelled" ]
    (List.map F.any_state_symbol states);
  let expected_classes : (F.any_state * (bool * bool * bool)) list =
    [ F.Any F.Idle, (true, false, false)
    ; F.Any F.Phase_gating, (false, true, false)
    ; F.Any F.Runtime_routing, (false, true, false)
    ; F.Any F.Awaiting_provider, (false, true, false)
    ; F.Any F.Streaming, (false, true, false)
    ; F.Any F.Awaiting_tool_result, (false, true, false)
    ; F.Any F.Completing, (false, true, false)
    ; F.Any F.Done, (false, false, true)
    ; ( F.Any (F.Failed (F.Failure_runtime_unavailable { base = "a"; resolved = None }))
      , (false, false, true) )
    ; F.Any (F.Failed (F.Failure_provider_error { kind = "k"; detail = "d" })), (false, false, true)
    ; ( F.Any (F.Failed (F.Failure_receipt_lost { primary_error = "e"; fallback_path = None }))
      , (false, false, true) )
    ; F.Any (F.Failed (F.Failure_runtime_error "r")), (false, false, true)
    ; ( F.Any (F.Failed (F.Failure_unexpected_exception { exn = "X"; backtrace = None }))
      , (false, false, true) )
    ; F.Any (F.Cancelled F.Cancelled_supervisor_stop), (false, false, true)
    ; F.Any (F.Cancelled F.Cancelled_external), (false, false, true)
    ; F.Any (F.Cancelled F.Cancelled_provider_timeout), (false, false, true)
    ; F.Any (F.Cancelled F.Cancelled_input_required), (false, false, true)
    ]
  in
  List.iter
    (fun (F.Any s, (exp_idle, exp_active, exp_terminal)) ->
       let lbl = F.turn_state_label s in
       Alcotest.(check bool) ("is_idle " ^ lbl) exp_idle (F.is_idle s);
       Alcotest.(check bool) ("is_active " ^ lbl) exp_active (F.is_active s);
       Alcotest.(check bool) ("is_terminal " ^ lbl) exp_terminal (F.is_terminal s))
    expected_classes
;;

let test_lane_observations () =
  let module Lane = Turn_fsm_laws.Lane in
  List.iter (fun (indices, success, expected) ->
    let last = List.fold_left Lane.observe None indices in
    Alcotest.(check (pair int bool)) "routed candidates and successful failover"
      expected (Lane.facts success last))
    [ [], false, (0, false)
    ; [0], false, (1, false)
    ; [0; 0], true, (1, false)
    ; [0; 1; 1; 0], false, (2, false)
    ; [0; 1; 1], true, (2, true)
    ; [0; 1; 2], false, (3, false) ]
;;

let () =
  Alcotest.run "turn_fsm"
    [ "turn transitions",
      [ Alcotest.test_case "candidate and failure observations" `Quick test_lane_observations
      ; Alcotest.test_case "turn_state covers every variant" `Quick test_turn_state_labels_cover_every_variant
      ; Alcotest.test_case "actions emitted by turn transitions" `Quick test_transition_actions
      ; Alcotest.test_case "invalid transition rejected" `Quick test_invalid_transition_rejected
      ; Alcotest.test_case "stop_signaled blocks forward transitions" `Quick test_stop_signaled_blocks_forward_transitions
      ; Alcotest.test_case "omitted stop context classifies same state as stop" `Quick test_omitted_stop_context_classifies_same_state_as_stop
      ; Alcotest.test_case "SupervisorRequestsStop requires signal transition" `Quick test_supervisor_requests_stop_requires_signal_transition
      ; Alcotest.test_case "HonorStopSignal requires active signal context" `Quick test_honor_stop_signal_requires_active_signal_context
      ; Alcotest.test_case "TerminalStutter requires unchanged stop context" `Quick test_terminal_stutter_requires_unchanged_stop_context
      ; Alcotest.test_case "cancel_reason labels match docs" `Quick test_cancel_reason_labels_documented
      ; Alcotest.test_case "failure_reason labels match docs" `Quick test_failure_reason_labels_documented
      ; Alcotest.test_case "exhaustive 1445 matrix and laws parity" `Quick test_exhaustive_1445_matrix_and_laws_parity
      ; Alcotest.test_case "failure payload invariance on terminal stutter" `Quick test_failure_payload_invariance_on_terminal_stutter_and_failures
      ; Alcotest.test_case "state predicates partition and symbol sets" `Quick test_state_predicates_partition_and_symbol_sets
      ]
    ]
;;
