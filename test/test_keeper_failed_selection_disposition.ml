(** A failed Keeper turn has no authority to dispose of Event Queue input.

    Provider, configuration, context-window, and tool failures describe the
    runtime attempt, not the independent Board/Schedule/Task facts admitted to
    that attempt. Every such outcome therefore maps to [Batch_no_action]; only
    a completed turn or a typed checkpoint that durably preserves a turn after
    projecting admitted attention can advance that attention. *)

open Alcotest

module KFR = Keeper_runtime_failure_route
module Turn = Masc.Keeper_unified_turn
module Loop = Masc.Keeper_heartbeat_loop
module Cycle = Masc.Keeper_heartbeat_loop_cycle

let test_meta () =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String "failed-batch"
         ; "trace_id", `String "trace-failed-batch"
         ])
  with
  | Ok meta -> meta
  | Error detail -> failf "meta fixture failed: %s" detail
;;

let error = Agent_core.Error.Internal "test runtime failure"

let failed_outcome ?deferred_runtime_lane route =
  let meta = test_meta () in
  Cycle.Failed
    { meta
    ; failure =
        { Turn.error
        ; runtime_id = Some "lane-a"
        ; route
        ; source_disposition = Turn.Follow_failure_route
        ; deferred_runtime_lane
        }
    }
;;

(* A provider's dated quota refusal: the turn neither finished nor failed,
   and the input it carried waits for the turn after the rest. *)
let rested_outcome meta =
  Cycle.Rested
    { meta
    ; rest =
        { Masc.Keeper_walk_rest.release_at = 1060.0
        ; waiting_on = "lane-a"
        ; basis = Masc.Keeper_walk_rest.Failure_response
        }
    ; deferred_runtime_lane = None
    }
;;

let deferred_lane =
  Masc.Keeper_turn_driver.For_testing.make_deferred_runtime_lane
    ~assignment_id:"assignment-1"
    ~failed_runtime_id:"lane-a"
    ~next_runtime_id:"lane-b"
    ~later_runtime_ids:[]
    ~failure:error
;;

(* RFC-provider-path-rest §3.1: a failed cycle decides the next dispatch from
   the path the input goes to next. The ids here are not in the runtime table,
   so a deferred suffix's head and a fresh walk of the assignment both serve;
   resting walks are pinned against a real table in
   test_keeper_turn_driver_failover. *)
let now = 1000.0

let decide ?deferred_runtime_lane route =
  Loop.For_testing.after_failure
    ~now
    ~assignment_id:"lane-a"
    { Turn.error
    ; runtime_id = Some "lane-a"
    ; route
    ; source_disposition = Turn.Follow_failure_route
    ; deferred_runtime_lane
    }
;;

let show_after_failure = function
  | None -> "cadence"
  | Some (Loop.Continue_on_deferred_lane { next_runtime_id }) ->
    Printf.sprintf "continue on %s" next_runtime_id
  | Some (Loop.Wait_for_path_release { release_at; waiting_on; basis = _ }) ->
    Printf.sprintf "wait for %s until %.1f" waiting_on release_at
  | Some (Loop.Turn_stalled { runtime_id }) -> Printf.sprintf "stalled on %s" runtime_id
;;

let check_decision label expected actual =
  check string label (show_after_failure expected) (show_after_failure actual)
;;

let wait ~after =
  Some (Loop.Wait_for_path_release
    { release_at = now +. after; waiting_on = "lane-a"; basis = Masc.Keeper_walk_rest.Failure_response })
;;

(* #34653: with no other path for the input, a rate limit or quota waits for
   the failed path's own rest and a wakeup does not cut that wait short
   (pinned in test_keeper_keepalive_helpers).
   The rest is the provider's answer: a stated 5 s waits 5 s, not a cadence. *)
let test_a_refusal_without_a_suffix_waits_for_the_failed_path () =
  let cap_sec = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let floor_sec = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec in
  check_decision "a rate limit stating 5 s"
    (wait ~after:5.0)
    (decide (KFR.Retry_after_observed { retry_class = KFR.Rate_limited; retry_after = Some 5.0 }));
  check_decision "a rate limit stating nothing"
    (wait ~after:floor_sec)
    (decide (KFR.Retry_after_observed { retry_class = KFR.Rate_limited; retry_after = None }));
  check_decision "a stated reset beyond the fallback cap"
    (wait ~after:4470.0)
    (decide (KFR.Retry_after_observed { retry_class = (KFR.Hard_quota KFR.Provider_quota_refused); retry_after = Some 4470.0 }));
  check_decision "a hard quota stating nothing"
    (wait ~after:cap_sec)
    (decide (KFR.Retry_after_observed { retry_class = (KFR.Hard_quota KFR.Provider_quota_refused); retry_after = None }))
;;

(* #36583: the driver deferred the input to a path that is not resting, so the
   keeper does not wait for the path that refused it. *)
let test_a_suffix_on_a_serving_path_continues_without_waiting () =
  List.iter
    (fun (label, route) ->
       check_decision label
         (Some (Loop.Continue_on_deferred_lane { next_runtime_id = "lane-b" }))
         (decide ~deferred_runtime_lane:deferred_lane route))
    [ ( "rate limit"
      , KFR.Retry_after_observed { retry_class = KFR.Rate_limited; retry_after = None } )
    ; ( "hard quota"
      , KFR.Retry_after_observed { retry_class = (KFR.Hard_quota KFR.Provider_quota_refused); retry_after = Some 600.0 } )
    ; ( "provider capacity (#38061)"
      , KFR.Retry_after_observed { retry_class = KFR.Provider_capacity; retry_after = Some 5.0 } )
    ]
;;

(* [deferred_lane], left by a turn that may have changed something outside. Its
   input could do that a second time, so no cycle starts for it at once. *)
let test_a_suffix_after_a_possible_effect_keeps_the_cadence () =
  let module Keeper_turn_driver = Masc.Keeper_turn_driver in
  List.iter
    (fun (label, effect_disposition, fence) ->
       let fenced_lane =
         Keeper_turn_driver.For_testing.make_deferred_runtime_lane
           ~assignment_id:"assignment-1"
           ~failed_runtime_id:"lane-a"
           ~next_runtime_id:"lane-b"
           ~later_runtime_ids:[]
           ~failure:
             (Keeper_internal_error.core_error_of_masc_internal_error
                (Keeper_internal_error.Provider_attempt_effect_fenced
                   { runtime_id = "lane-a"
                   ; effect_disposition
                   ; cause =
                       Keeper_internal_error.Fenced_masc
                         (Keeper_internal_error.Internal_bridge_exception
                            { caller = "test"; exn_repr = "test runtime failure" })
                   }))
       in
       let decision =
         decide
           ~deferred_runtime_lane:fenced_lane
           (KFR.Exhausted_visible_alive { terminal = KFR.Provider_attempt_effect_fenced fence })
       in
       check_decision label None decision;
       check bool (label ^ ": no cycle starts at once") false
         (Loop.For_testing.next_cycle_starts_now
            ~after_failure:decision
            ~rollover:Loop.No_rollover
            ~stimuli_acked:false
            ~pending_stimulus:(fun () -> true)))
    [ ( "an effect was attempted"
      , Masc.Keeper_provider_attempt_effect.Effect_attempted
      , KFR.Fenced_effect_attempted )
    ; ( "nobody could see what was done"
      , Masc.Keeper_provider_attempt_effect.Observation_unavailable
      , KFR.Fenced_observation_unavailable )
    ]
;;

let test_other_failures_without_a_suffix_keep_the_cadence () =
  List.iter
    (fun (label, route) -> check_decision label None (decide route))
    [ ( "empty completion"
      , KFR.Retry_after_observed
          { retry_class =
              KFR.Empty_completion { stop_reason = Agent_core.Types.EndTurn }
          ; retry_after = None
          } )
    ; ( "server error"
      , KFR.Retry_after_observed { retry_class = KFR.Server_error; retry_after = None } )
    ; ( "provider capacity (#38061)"
      , KFR.Retry_after_observed { retry_class = KFR.Provider_capacity; retry_after = None } )
    ; "model unavailable", KFR.Rotate_now { rotate = KFR.Model_unavailable }
    ]
;;

(* A silent stream or a connection that dropped or did not open heals with the
   clock, not with another path: with nothing resting and no suffix deferred, the failure is a
   stall the loop can run again from its start. A suffix still continues on its
   own head. *)
let test_a_stall_with_nothing_resting_is_a_stalled_turn () =
  List.iter
    (fun (label, retry_class) ->
       let route = KFR.Retry_after_observed { retry_class; retry_after = None } in
       check_decision label (Some (Loop.Turn_stalled { runtime_id = "lane-a" })) (decide route);
       check_decision (label ^ " with a serving suffix")
         (Some (Loop.Continue_on_deferred_lane { next_runtime_id = "lane-b" }))
         (decide ~deferred_runtime_lane:deferred_lane route))
    [ "network transient", KFR.Network_transient
    ; "connection not opened", KFR.Connection_not_opened
    ; "provider timeout", KFR.Provider_timeout
    ]
;;

let stall_limits = fun () -> 10.0, 3

let settle ?(limits = stall_limits) ~stalled_turns ~cycle_status after_failure =
  Loop.For_testing.settle_stall_retry ~now ~limits ~stalled_turns ~cycle_status after_failure
;;

let stalled = Some (Loop.Turn_stalled { runtime_id = "lane-a" })

(* The stall retry runs the input again after the interval, [max] times in a
   row; past that the cadence decides, and the count is kept so the cadence's
   own failures do not start another run of retries. *)
let test_a_stall_retries_at_the_interval_up_to_the_limit () =
  let stalled_turns = ref 0 in
  List.iter
    (fun attempt ->
       let count, after =
         settle ~stalled_turns:!stalled_turns ~cycle_status:Loop.Turn_cycle_turn_failed stalled
       in
       stalled_turns := count;
       check int "the count follows the stalls" attempt count;
       match after with
       | Some
           (Loop.Wait_for_path_release
              { release_at; waiting_on; basis = Masc.Keeper_walk_rest.Failure_response }) ->
         check (float 0.001) "the input runs again after the interval" (now +. 10.0) release_at;
         check string "the wait names the stalled runtime" "lane-a" waiting_on
       | Some
           ( Loop.Wait_for_path_release
               { basis =
                   ( Masc.Keeper_walk_rest.Observed_path_rest
                   | Masc.Keeper_walk_rest.Retry_floor _
                   | Masc.Keeper_walk_rest.Stated_walk_wait _ )
               ; _
               }
           | Loop.Continue_on_deferred_lane _
           | Loop.Turn_stalled _ )
       | None -> fail (Printf.sprintf "stall %d did not wait the interval" attempt))
    [ 1; 2; 3 ];
  let count, after =
    settle ~stalled_turns:!stalled_turns ~cycle_status:Loop.Turn_cycle_turn_failed stalled
  in
  check int "the count keeps rising past the limit" 4 count;
  check_decision "past the limit the cadence decides" stalled after
;;

let test_a_limit_of_zero_keeps_the_cadence () =
  let count, after =
    settle ~limits:(fun () -> 10.0, 0) ~stalled_turns:0
      ~cycle_status:Loop.Turn_cycle_turn_failed stalled
  in
  check int "the stall is counted" 1 count;
  check_decision "no retry is scheduled" stalled after
;;

(* A turn that ran and did not stall ends the run of stalls; a cycle that ran
   no turn leaves it. The limits are read only when a turn stalled. *)
let test_the_run_of_stalls_ends_with_a_turn_that_did_not_stall () =
  let never_read () = fail "limits are read only for a stalled turn" in
  List.iter
    (fun (label, cycle_status, expected) ->
       let count, after = settle ~limits:never_read ~stalled_turns:2 ~cycle_status None in
       check int label expected count;
       check_decision (label ^ ": the after_failure is untouched") None after)
    [ "a succeeded turn resets", Loop.Turn_cycle_turn_succeeded, 0
    ; "a turn that failed otherwise resets", Loop.Turn_cycle_turn_failed, 0
    ; "a cycle without a turn keeps the count", Loop.Turn_cycle_without_turn, 2
    ; "a rested cycle keeps the count", Loop.Turn_cycle_rested, 2
    ]
;;

(* #36583: the deferred suffix is the unfinished turn. It starts the next
   cycle even when no second Event Queue stimulus exists. Resting paths and
   ordinary cadence retain the previous acknowledged-pending rule, so #34653
   still prevents a queued wake from cutting a provider rest short. *)
let test_a_serving_deferred_suffix_starts_the_next_cycle_without_a_stimulus () =
  let continued =
    Some (Loop.Continue_on_deferred_lane { next_runtime_id = "lane-b" })
  in
  let waiting =
    Some
      (Loop.Wait_for_path_release
         { release_at = now +. 60.0
         ; waiting_on = "lane-a"
         ; basis = Masc.Keeper_walk_rest.Failure_response
         })
  in
  let pending_calls = ref 0 in
  check bool
    "deferred unfinished input starts without acknowledging stimuli"
    true
    (Loop.For_testing.next_cycle_starts_now
       ~after_failure:continued
       ~rollover:Loop.No_rollover
       ~stimuli_acked:false
       ~pending_stimulus:(fun () ->
         incr pending_calls;
         false));
  check int "the deferred path does not inspect the Event Queue" 0 !pending_calls;
  List.iter
    (fun (label, after_failure) ->
       check bool
         label
         false
         (Loop.For_testing.next_cycle_starts_now
            ~after_failure
            ~rollover:Loop.No_rollover
            ~stimuli_acked:false
            ~pending_stimulus:(fun () ->
              incr pending_calls;
              true)))
    [ "a resting path with unacked stimuli keeps sleeping", waiting
    ; "ordinary cadence with unacked stimuli keeps sleeping", None
    ];
  check int "unacked outcomes do not inspect the Event Queue" 0 !pending_calls;
  List.iter
    (fun (label, after_failure, stimuli_acked, pending_stimulus, expected) ->
       check bool
         label
         expected
         (Loop.For_testing.next_cycle_starts_now
            ~after_failure
            ~rollover:Loop.No_rollover
            ~stimuli_acked
            ~pending_stimulus:(fun () -> pending_stimulus)))
    [ "deferred unfinished input starts without a stimulus", continued, false, false, true
    ; "a resting path keeps sleeping", waiting, false, true, false
    ; "an acknowledged pending stimulus retains the existing wake", waiting, true, true, true
    ; "ordinary cadence keeps sleeping without a pending stimulus", None, true, false, false
    ; "ordinary cadence retains the existing wake", None, true, true, true
    ]
;;

let assert_no_queue_action label outcome =
  match Loop.batch_disposition_of_cycle_outcome (Some outcome) with
  | Loop.Batch_no_action -> ()
  | Loop.Batch_ack_completed | Loop.Batch_ack_attention_only ->
    failf "%s incorrectly authorized ACK of failed-turn input" label
;;

let test_every_failure_route_preserves_batch () =
  let exhausted terminal = KFR.Exhausted_visible_alive { terminal } in
  [ ( "network transient"
    , KFR.Retry_after_observed
        { retry_class = KFR.Network_transient; retry_after = None } )
  ; "rotate now", KFR.Rotate_now { rotate = KFR.Model_unavailable }
  ; "context overflow", KFR.Rotate_now { rotate = KFR.Context_window_exceeded }
  ; "deterministic request", exhausted KFR.Deterministic_request
  ; "configuration mismatch", exhausted KFR.Config_mismatch
  ; "provider integration", exhausted KFR.Provider_integration
  ; ( "effect fenced"
    , exhausted
        (KFR.Provider_attempt_effect_fenced KFR.Fenced_effect_attempted) )
  ; ( "effect fenced without observation"
    , exhausted
        (KFR.Provider_attempt_effect_fenced KFR.Fenced_observation_unavailable) )
  ; ( "tool correction lost"
    , exhausted
        (KFR.Tool_correction_lost KFR.Fenced_effect_attempted) )
  ; ( "tool correction lost without observation"
    , exhausted
        (KFR.Tool_correction_lost KFR.Fenced_observation_unavailable) )
  ; ( "provider paths waiting"
    , KFR.Wait_for_stated_release { release_at = now +. 60.0; waiting_on = "lane-a" } )
  ]
  |> List.iter (fun (label, route) ->
    assert_no_queue_action label (failed_outcome route);
    assert_no_queue_action
      (label ^ " with deferred runtime")
      (failed_outcome ~deferred_runtime_lane:deferred_lane route))
;;

(* #32956: a failed turn settles the HITL continuation it was handed only
   when the provider answered the request that carried the replay evidence.
   These are the routes the driver produces after an answer: the accept gate
   rejected it, a tool it called failed terminally, or an attempt was fenced
   after a tool effect. *)
let exhausted_route terminal = KFR.Exhausted_visible_alive { terminal }

let observed_failure_routes =
  let empty_completion =
    Agent_core.Error.Provider
      (Llm_provider.Error.EmptyCompletion
         { provider = "openrouter"
         ; stop_reason = Agent_core.Types.EndTurn
         ; detail = "empty assistant turn"
         })
    |> KFR.route_of_error ~boundary:KFR.Agent_core_execution
  in
  [ "typed empty completion", empty_completion
  ; "no progress truncated", KFR.Rotate_now { rotate = KFR.No_progress_truncated }
  ; "no progress empty", KFR.Rotate_now { rotate = KFR.No_progress_empty }
  ; ( "no progress thinking only"
    , KFR.Rotate_now { rotate = KFR.No_progress_thinking_only } )
  ; "contract violation", exhausted_route KFR.Contract_violation
  ; ( "terminal effect runtime failure"
    , exhausted_route KFR.Terminal_effect_runtime_failure )
  ; ( "effect fenced after a tool effect"
    , exhausted_route
        (KFR.Provider_attempt_effect_fenced KFR.Fenced_effect_attempted) )
  ; ( "tool correction lost after a tool effect"
    , exhausted_route
        (KFR.Tool_correction_lost KFR.Fenced_effect_attempted) )
  ]
;;

(* Nothing the model said is on record for these: the request was refused,
   never answered, or the answer is unreadable. *)
let unobserved_failure_routes =
  [ ( "provider timeout"
    , KFR.Retry_after_observed
        { retry_class = KFR.Provider_timeout; retry_after = None } )
  ; ( "server error"
    , KFR.Retry_after_observed { retry_class = KFR.Server_error; retry_after = None } )
  ; "auth failed", KFR.Rotate_now { rotate = KFR.Auth_failed }
  ; "authorization refused", KFR.Rotate_now { rotate = KFR.Authorization_refused }
  ; "model unavailable", KFR.Rotate_now { rotate = KFR.Model_unavailable }
  ; "admission", KFR.Rotate_now { rotate = KFR.Admission }
  ; ( "refusal body not received"
    , KFR.Rotate_now { rotate = KFR.Refusal_body_not_received } )
  ; "context overflow", KFR.Rotate_now { rotate = KFR.Context_window_exceeded }
  ; "configuration mismatch", exhausted_route KFR.Config_mismatch
  ; "provider integration", exhausted_route KFR.Provider_integration
  ; "internal opaque", exhausted_route KFR.Internal_opaque
    (* The history was refused before dispatch (#38456). A rejected Gate
       resolution reaches this refusal; retiring its wake would leave the
       model never told of the rejection. *)
  ; "transcript refused", exhausted_route KFR.Transcript_refused
  ; ( "provider paths waiting"
    , KFR.Wait_for_stated_release { release_at = now +. 60.0; waiting_on = "lane-a" } )
    (* The lanes set this before any answer: claude-code on spawn, codex when
       the turn input could not be written. A continuation that fails this
       way must keep its wake, or the model never sees the replay. *)
  ; ( "effect fenced without observation"
    , exhausted_route
        (KFR.Provider_attempt_effect_fenced KFR.Fenced_observation_unavailable) )
  ; ( "tool correction lost without observation"
    , exhausted_route
        (KFR.Tool_correction_lost KFR.Fenced_observation_unavailable) )
  ]
;;

let test_failure_after_an_answer_settles_continuation_as_failed () =
  List.iter
    (fun (label, route) ->
       match Loop.continuation_settlement_of_cycle_outcome (Some (failed_outcome route)) with
       | Loop.Continuation_settled_failed { route = settled } ->
         check bool (label ^ ": the settlement carries the turn's route") true (settled = route)
       | Loop.Continuation_settled_recorded ->
         failf "%s: a failed turn was settled as a recorded continuation" label
       | Loop.Continuation_unsettled ->
         failf "%s: a failure after the provider answered left the continuation unsettled" label)
    observed_failure_routes
;;

let test_failure_before_an_answer_leaves_continuation_unsettled () =
  List.iter
    (fun (label, route) ->
       match Loop.continuation_settlement_of_cycle_outcome (Some (failed_outcome route)) with
       | Loop.Continuation_unsettled -> ()
       | Loop.Continuation_settled_recorded ->
         failf "%s: a failed turn was settled as a recorded continuation" label
       | Loop.Continuation_settled_failed _ ->
         failf "%s: a failure with no answer on record settled the continuation" label)
    unobserved_failure_routes
;;

let test_unmodeled_empty_completion_keeps_replay_pending () =
  let error =
    Agent_core.Error.Provider
      (Llm_provider.Error.EmptyCompletion
         { provider = "fixture"
         ; stop_reason = Llm_provider.Types.Unknown "provider_specific_overflow"
         ; detail = "provider returned an empty assistant turn"
         })
  in
  let route = KFR.route_of_error ~boundary:KFR.Agent_core_execution error in
  let outcome =
    Cycle.Failed
      { meta = test_meta ()
      ; failure =
          { Turn.error; runtime_id = Some "lane-a"; route
          ; source_disposition = Turn.Follow_failure_route
          ; deferred_runtime_lane = None
          }
      }
  in
  (match Loop.continuation_settlement_of_cycle_outcome (Some outcome) with
   | Loop.Continuation_unsettled -> ()
   | Loop.Continuation_settled_recorded | Loop.Continuation_settled_failed _ ->
       fail "an unknown empty reply cannot settle unseen replay evidence");
  assert_no_queue_action "unmodeled empty completion keeps admitted input pending" outcome
;;

(* The settlement is a chat-store receipt, not a queue action: the batch of a
   failed turn stays pending whether or not the provider answered. *)
let test_failure_after_an_answer_still_leaves_batch_pending () =
  List.iter
    (fun (label, route) ->
       assert_no_queue_action label (failed_outcome route);
       assert_no_queue_action
         (label ^ " with deferred runtime")
         (failed_outcome ~deferred_runtime_lane:deferred_lane route))
    observed_failure_routes
;;

let test_recorded_settlement_follows_the_batch_disposition () =
  let meta = test_meta () in
  (match
     Loop.continuation_settlement_of_cycle_outcome
       (Some
          (Cycle.Completed { meta }))
   with
   | Loop.Continuation_settled_recorded -> ()
   | Loop.Continuation_settled_failed _ | Loop.Continuation_unsettled ->
     fail "a completed turn did not record its continuation");
  (match
     Loop.continuation_settlement_of_cycle_outcome (Some (Cycle.Checkpointed { meta }))
   with
   | Loop.Continuation_settled_recorded -> ()
   | Loop.Continuation_settled_failed _ | Loop.Continuation_unsettled ->
     fail "a checkpoint did not record its continuation");
  List.iter
    (fun outcome ->
       match Loop.continuation_settlement_of_cycle_outcome outcome with
       | Loop.Continuation_unsettled -> ()
       | Loop.Continuation_settled_recorded | Loop.Continuation_settled_failed _ ->
         fail "an unfinished turn settled the continuation")
    [ None
    ; Some (Cycle.Input_required meta)
    ; Some (Cycle.Cancelled meta)
    ; Some (Cycle.Skipped meta)
    ; Some (rested_outcome meta)
    ]
;;

(* A rested cycle sleeps until the release its rest names, with the same
   evidence basis; the heartbeat does not decide the wait again. *)
let test_rested_cycle_waits_for_its_rest () =
  let check_basis expected_basis label =
    let outcome =
      Cycle.Rested
        { meta = test_meta ()
        ; rest =
            { Masc.Keeper_walk_rest.release_at = 1060.0
            ; waiting_on = "lane-a"
            ; basis = expected_basis
            }
        ; deferred_runtime_lane = None
        }
    in
    match Loop.after_failure_of_cycle_outcome ~now (Some outcome) with
    | Some (Loop.Wait_for_path_release { release_at; waiting_on; basis }) ->
      check (float 0.001) (label ^ ": the wait ends at the rest's release") 1060.0 release_at;
      check string (label ^ ": the wait names the resting path") "lane-a" waiting_on;
      check bool (label ^ ": the rest's evidence basis is preserved") true (basis = expected_basis)
    | Some (Loop.Continue_on_deferred_lane _ | Loop.Turn_stalled _) | None ->
      fail (label ^ ": a rested cycle did not wait for its rest")
  in
  check_basis Masc.Keeper_walk_rest.Failure_response "failure response";
  check_basis Masc.Keeper_walk_rest.Observed_path_rest "observed path rest";
  check_basis (Masc.Keeper_walk_rest.Stated_walk_wait []) "stated walk wait"
;;

let test_nonterminal_outcomes_preserve_batch () =
  let meta = test_meta () in
  [ None
  ; Some (Cycle.Input_required meta)
  ; Some (Cycle.Cancelled meta)
  ; Some (Cycle.Skipped meta)
  ; Some (rested_outcome meta)
  ]
  |> List.iter (fun outcome ->
    match Loop.batch_disposition_of_cycle_outcome outcome with
    | Loop.Batch_no_action -> ()
    | Loop.Batch_ack_completed | Loop.Batch_ack_attention_only ->
      fail "an unfinished turn incorrectly authorized Event Queue ACK")
;;

(* A checkpoint is produced after the model ran with the admitted batch
   projected. An admitted HITL resolution still needs its continuation
   receipt before the ACK, so a spent grant does not stay at the queue head
   and cost a turn on every wake (edgar.a.poe, 2026-09-02: eight turns on
   one Execute over ten minutes). *)
let test_checkpoint_records_hitl_continuation () =
  let meta = test_meta () in
  check
    bool
    "HITL continuation projection is required before ACK"
    true
    (Loop.batch_disposition_of_cycle_outcome (Some (Cycle.Checkpointed { meta }))
     |> Loop.For_testing.batch_disposition_records_continuation)
;;

let test_durable_stimulus_checkpoint_acks_admitted_batch () =
  let meta = test_meta () in
  match
    Loop.batch_disposition_of_cycle_outcome
      (Some (Cycle.Checkpointed { meta }))
  with
  | Loop.Batch_ack_attention_only -> ()
  | Loop.Batch_ack_completed ->
    fail "a checkpoint was treated as a fully completed connector disposition"
  | Loop.Batch_no_action ->
    fail "a newer durable stimulus left the already-admitted batch pending"
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, R4 and R6. A
   turn that rolled over acknowledges nothing it was handed, Board attention
   and HITL resolutions included, and leaves the HITL continuation unsettled:
   the turn that takes the work up receives the same batch and settles it when
   it ends. That turn starts at once, without a stimulus and without waiting
   for the cadence. *)
let test_a_rolled_over_turn_leaves_its_batch_to_the_next_turn () =
  let meta = test_meta () in
  let rolled_over = Some (Cycle.Rolled_over { meta }) in
  (match Loop.batch_disposition_of_cycle_outcome rolled_over with
   | Loop.Batch_no_action -> ()
   | Loop.Batch_ack_completed | Loop.Batch_ack_attention_only ->
     fail "a rolled-over turn acknowledged input the next turn has to receive");
  (match Loop.continuation_settlement_of_cycle_outcome rolled_over with
   | Loop.Continuation_unsettled -> ()
   | Loop.Continuation_settled_recorded | Loop.Continuation_settled_failed _ ->
     fail "a rolled-over turn settled the continuation");
  check bool "a rolled-over turn leaves no wait" true
    (Option.is_none (Loop.after_failure_of_cycle_outcome ~now rolled_over));
  let pending_calls = ref 0 in
  check bool "the next turn starts at once, with nothing acknowledged" true
    (Loop.For_testing.next_cycle_starts_now ~after_failure:None
       ~rollover:Loop.Turn_was_rolled_over ~stimuli_acked:false
       ~pending_stimulus:(fun () ->
         incr pending_calls;
         false));
  check int "the rollover does not inspect the Event Queue" 0 !pending_calls
;;

let test_exit_controls_batch_and_announcement () =
  let meta = test_meta () in
  let sample label outcome disposition status announce =
    let actual = Loop.batch_disposition_of_cycle_outcome outcome in
    check bool (label ^ " disposition") true (actual = disposition);
    let reported, broadcast = Loop.For_testing.cycle_report ~queue_failed:false outcome in
    check bool (label ^ " cycle") true (reported = status);
    check (option string) (label ^ " announcement")
      (if announce then Some meta.name else None)
      (Option.map (fun (m : Masc.Keeper_meta_contract.keeper_meta) -> m.name) broadcast);
    let failed, broadcast = Loop.For_testing.cycle_report ~queue_failed:true outcome in
    check bool (label ^ " queue error") true (failed = Loop.Turn_cycle_crashed);
    check bool (label ^ " no success broadcast") true (Option.is_none broadcast)
  in
  let open Loop in
  sample "completed" (Some (Cycle.Completed { meta })) Batch_ack_completed
    Turn_cycle_turn_succeeded true;
  sample "checkpoint" (Some (Cycle.Checkpointed { meta })) Batch_ack_attention_only
    Turn_cycle_turn_succeeded false;
  sample "roll over" (Some (Cycle.Rolled_over { meta })) Batch_no_action
    Turn_cycle_turn_succeeded false;
  sample "input wait" (Some (Cycle.Input_required meta)) Batch_no_action
    Turn_cycle_turn_succeeded false;
  sample "rested" (Some (rested_outcome meta)) Batch_no_action Turn_cycle_rested false;
  sample "skipped" (Some (Cycle.Skipped meta)) Batch_no_action Turn_cycle_without_turn false;
  sample "cancelled" (Some (Cycle.Cancelled meta)) Batch_no_action Turn_cycle_without_turn false;
  sample "absent" None Batch_no_action Turn_cycle_without_turn false;
  List.iter (fun (label, route) ->
    sample label (Some (failed_outcome route)) Batch_no_action Turn_cycle_turn_failed false)
    (observed_failure_routes @ unobserved_failure_routes)
;;

let () =
  run
    "keeper_failed_selection_disposition"
    [ ( "failed turn preserves admitted input"
      , [ test_case "the same exit determines batch and announcement" `Quick
            test_exit_controls_batch_and_announcement
        ; test_case
            "every runtime failure route leaves the batch pending"
            `Quick
            test_every_failure_route_preserves_batch
        ; test_case
            "nonterminal outcomes leave the batch pending"
            `Quick
            test_nonterminal_outcomes_preserve_batch
        ; test_case
            "a rested cycle waits for its rest"
            `Quick
            test_rested_cycle_waits_for_its_rest
        ; test_case
            "durable-stimulus yield advances the admitted batch"
            `Quick
            test_durable_stimulus_checkpoint_acks_admitted_batch
        ; test_case
            "a checkpoint projects HITL continuation"
            `Quick
            test_checkpoint_records_hitl_continuation
        ; test_case
            "a rolled-over turn leaves its batch to the next turn"
            `Quick
            test_a_rolled_over_turn_leaves_its_batch_to_the_next_turn
        ] )
    ; ( "failed turn settles the continuation only after an answer"
      , [ test_case
            "a failure after the provider answered settles as failed"
            `Quick
            test_failure_after_an_answer_settles_continuation_as_failed
        ; test_case
            "a failure with no answer on record stays unsettled"
            `Quick
            test_failure_before_an_answer_leaves_continuation_unsettled
        ; test_case
            "an unknown empty reply leaves replay evidence unsettled"
            `Quick
            test_unmodeled_empty_completion_keeps_replay_pending
        ; test_case
            "a settled failure still leaves the batch pending"
            `Quick
            test_failure_after_an_answer_still_leaves_batch_pending
        ; test_case
            "recorded settlement follows the batch disposition"
            `Quick
            test_recorded_settlement_follows_the_batch_disposition
        ] )
    ; ( "next dispatch after a failed cycle"
      , [ test_case
            "a refusal without a suffix waits for the failed path"
            `Quick
            test_a_refusal_without_a_suffix_waits_for_the_failed_path
        ; test_case
            "a suffix on a serving path continues without waiting"
            `Quick
            test_a_suffix_on_a_serving_path_continues_without_waiting
        ; test_case
            "a suffix after a possible effect keeps the cadence"
            `Quick
            test_a_suffix_after_a_possible_effect_keeps_the_cadence
        ; test_case
            "other failures without a suffix keep the cadence"
            `Quick
            test_other_failures_without_a_suffix_keep_the_cadence
        ; test_case
            "a stall with nothing resting is a stalled turn"
            `Quick
            test_a_stall_with_nothing_resting_is_a_stalled_turn
        ; test_case
            "a stall retries at the interval up to the limit"
            `Quick
            test_a_stall_retries_at_the_interval_up_to_the_limit
        ; test_case
            "a limit of zero keeps the cadence"
            `Quick
            test_a_limit_of_zero_keeps_the_cadence
        ; test_case
            "a turn that did not stall ends the run of stalls"
            `Quick
            test_the_run_of_stalls_ends_with_a_turn_that_did_not_stall
        ; test_case
            "a serving deferred suffix starts without another stimulus"
            `Quick
            test_a_serving_deferred_suffix_starts_the_next_cycle_without_a_stimulus
        ] )
    ]
;;
