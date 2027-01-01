open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_walk_deferral = Masc.Keeper_walk_deferral
module Keeper_turn_driver = Masc.Keeper_turn_driver

(* The error of a turn that [runtime_id] ended after it may have changed
   something outside. *)
let effect_fence runtime_id =
  Keeper_internal_error.core_error_of_masc_internal_error
    (Keeper_internal_error.Provider_attempt_effect_fenced
       { runtime_id
       ; effect_disposition = Masc.Keeper_provider_attempt_effect.Effect_attempted
       ; cause =
           Keeper_internal_error.Fenced_core
             (Keeper_request_failure_core.of_core_error
                (retryable_network_error "the connection was reset"))
       })

(* RFC-provider-path-rest §3.3 and #34653: the head of a deferred suffix in
   walk order decides whether a failed cycle waits. A serving head takes the
   input at once. A resting head waits until the next turn's head can serve,
   and that wait does not serve a wakeup before it ends, so a stimulus arriving
   meanwhile cannot re-dispatch a resting path. The lane is the two shared
   paths, so the two-path walk is the whole lane. *)
let test_a_deferred_suffix_waits_only_while_its_walk_head_rests () =
  with_runtime_config
    (runtime_toml_quota_lane_of [ "shared_a.test_model"; "shared_b.test_model" ])
    (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:(Some 120.);
      let describe = function
        | Keeper_walk_rest.Walk_head_serving { runtime_id } -> "serving " ^ runtime_id
        | Keeper_walk_rest.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
          Printf.sprintf "resting %s for %.0fs (%s)" resting_runtime_id (release_at -. now)
            (Keeper_walk_rest.release_basis_to_wire release_basis)
      in
      let all_three = [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ] in
      let both_shared = [ "shared_a.test_model"; "shared_b.test_model" ] in
      Alcotest.(check string) "a serving head in walk order takes the input"
        "serving other.test_model"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix all_three)));
      Alcotest.(check string) "a resting head waits for the earliest promoted release"
        "resting shared_b.test_model for 120s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 30.);
      Alcotest.(check string) "a stated quota reset is a release too"
        "resting other.test_model for 30s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix all_three)));
      (* An unstated rest ends at the throttle floor, and the walk promotes the
         path then (RFC-provider-path-rest §3.3, 2026-11-06): its release
         shortens the wait as a stated one does. *)
      Runtime_candidate_backpressure.For_testing.reset
        ~candidate:(quota_lane_candidate "shared_b.test_model");
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:None;
      Alcotest.(check string) "an unstated rest behind the head shortens the wait to its floor"
        (Printf.sprintf "resting shared_b.test_model for %.0fs (bounded_by_masc)"
           Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)));
      Alcotest.(check (list string)) "and at the floor the walk leads with that path"
        [ "shared_b.test_model"; "shared_a.test_model" ]
        (match
           Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:Keeper_walk_owner.Every_mark_demotes
             ~now:(now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec +. 1.0)
             "quota_lane"
         with
         | Ok walk -> walk.Keeper_walk_order.order
         | Error _ -> Alcotest.fail "the lane resolves");
      let decision =
        Masc.Keeper_heartbeat_loop.For_testing.after_failure
          ~now
          ~assignment_id:"quota_lane"
          { Masc.Keeper_unified_turn.error = retryable_network_error "rate limited"
          ; runtime_id = Some "previous.test_model"
          ; route = rate_limited_route
          ; source_disposition = Masc.Keeper_unified_turn.Follow_failure_route
          ; deferred_runtime_lane = Some (quota_lane_suffix both_shared)
          }
      in
      let waits_for_the_path =
        match decision with
        | Some
            (Masc.Keeper_heartbeat_loop.Wait_for_path_release
               { release_at = _; waiting_on = _; basis = _ }) ->
          true
        | Some
            ( Masc.Keeper_heartbeat_loop.Continue_on_deferred_lane _
            | Masc.Keeper_heartbeat_loop.Turn_stalled _ )
        | None ->
          false
      in
      Alcotest.(check bool) "a failed cycle whose walk head rests waits for the path"
        true waits_for_the_path;
      (* A later path that releases at the same moment as the head does not
         serve sooner, so the head still names the wait. Each path's quota
         scope gets the same stated reset, so both rest until one instant. *)
      reset_quota_lane_rests ();
      List.iter
        (fun id ->
           Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
             ~resets_at:(now +. 60.))
        both_shared;
      Alcotest.(check string) "a later path releasing with the head leaves the head named"
        "resting shared_a.test_model for 60s (stated_by_provider)"
        (describe (Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now (quota_lane_suffix both_shared)))))
;;

(* A failed turn that may have changed something outside, and its suffix. No
   cycle follows at once: not on an untried runtime, and not on the one that
   failed while the untried ones rest. That one starts the next turn only while
   they rest. *)
let test_a_suffix_after_a_possible_effect_waits_for_the_cadence () =
  let module Loop = Masc.Keeper_heartbeat_loop in
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let failed = "shared_a.test_model" in
      let error = effect_fence failed in
      let suffix =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"quota_lane" ~failed_runtime_id:failed
          ~next_runtime_id:"shared_b.test_model" ~later_runtime_ids:[ "other.test_model" ]
          ~failure:error
      in
      let next_cycle () =
        match
          Loop.For_testing.after_failure ~now ~assignment_id:"quota_lane"
            { Masc.Keeper_unified_turn.error
            ; runtime_id = Some failed
            ; route =
                Keeper_runtime_failure_route.Exhausted_visible_alive
                  { terminal =
                      Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                        Keeper_runtime_failure_route.Fenced_effect_attempted
                  }
            ; source_disposition = Masc.Keeper_unified_turn.Follow_failure_route
            ; deferred_runtime_lane = Some suffix
            }
        with
        | None -> "at the ordinary cadence"
        | Some (Loop.Continue_on_deferred_lane { next_runtime_id }) ->
          "at once on " ^ next_runtime_id
        | Some (Loop.Wait_for_path_release { release_at; waiting_on; basis = _ }) ->
          Printf.sprintf "in %.0fs, when %s is released" (release_at -. now) waiting_on
        | Some (Loop.Turn_stalled { runtime_id }) -> "after a stall of " ^ runtime_id
      in
      let starts_with ~at =
        Keeper_walk_order.resumed_head
          (Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:at suffix)
      in
      let rest ~seconds id =
        Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:now
          ~candidate:(quota_lane_candidate id) ~retry_after:(Some seconds)
      in
      Alcotest.(check string) "nobody rests" "at the ordinary cadence" (next_cycle ());
      Alcotest.(check string) "an untried runtime starts that turn" "shared_b.test_model"
        (starts_with ~at:now);
      rest ~seconds:120. "shared_b.test_model";
      rest ~seconds:200. "other.test_model";
      Alcotest.(check string) "the untried runtimes rest" "at the ordinary cadence"
        (next_cycle ());
      Alcotest.(check string) "the runtime that failed starts a turn that comes meanwhile"
        failed (starts_with ~at:now);
      rest ~seconds:300. failed;
      Alcotest.(check string) "every runtime rests"
        "in 120s, when shared_b.test_model is released" (next_cycle ());
      Alcotest.(check string) "an untried runtime starts a turn that comes after the rests"
        "shared_b.test_model" (starts_with ~at:(now +. 3600.))))
;;

(* A provider's dated quota refusal rests the Keeper; it is not a turn failure
   (MASC task-3264). On 2026-11-06, 26 of the 37 refused cycles after 03:00Z
   had this shape, and each one added to the turn-failure streak that reads
   the Keeper as failing. [provider_rest_of_failure] answers [Some] only
   for [Hard_quota] with a usable reset whose next dispatch waits, and the
   rest it names is that wait. *)
let test_delayed_failure_release () =
  let module Route = Keeper_runtime_failure_route in
  let module Failure = Masc.Keeper_unified_turn_failure in
  let module Loop = Masc.Keeper_heartbeat_loop in
  let module Turn = Masc.Keeper_unified_turn in
  let id = "other.test_model" and assignment_id = "quota_lane" in
  with_runtime_config (runtime_toml_quota_lane_of [id]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let terminal = ref None in
      let err = Agent_core.Error.Provider
          (Llm_provider.Error.HardQuota
             { provider = id; refusal = Llm_provider.Retry.Limit_spent
             ; retry_after = Some 5.; detail = "quota" }) in
      let result = Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:assignment_id ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun t -> terminal := Some t)
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
          [id] in
      Alcotest.(check bool) "the refusal is terminal" true (Result.is_error result);
      let failure_release_at = match !terminal with
        | Some { Keeper_lane_walk.failure_release_at = Some at; _ } -> at
        | None | Some { failure_release_at = None; _ } -> Alcotest.fail "missing release time" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Alcotest.(check (option (float 0.))) "one deadline for the scope and the result"
        (Some failure_release_at)
        (Runtime_quota_window.active_until ~scope ~now:(failure_release_at -. 1.));
      let route = Route.route_of_error ~boundary:Route.Agent_core_execution err in
      let rest now expected =
        match
          Failure.rest_of_turn_failure ~failure_release_at ~keeper_name:"failover-rest-keeper" ~now
            ~assignment_id ~route ~err None
        with
        | Failure.Quota_rest { release_at; _ } ->
          Alcotest.(check (float 0.)) "original release or zero remaining wait" expected release_at
        | Failure.Not_a_rest | Failure.Seat_contention_rest _ ->
          Alcotest.fail "an elapsed dated quota still counts as a rest" in
      rest (failure_release_at -. 2.) failure_release_at;
      let later = failure_release_at +. 3. in
      rest later later;
      let after expected =
        let response =
          { Turn.error = rate_limit_error_from_a_429 ~body:"{}" ~retry_after_header:(Some 5.) ()
          ; runtime_id = Some id
          ; route = Route.Retry_after_observed { retry_class = Rate_limited; retry_after = Some 5. }
          ; source_disposition = Turn.Response_releases_at failure_release_at
          ; deferred_runtime_lane = None } in
        match Loop.For_testing.after_failure ~now:later ~assignment_id response with
        | Some (Loop.Wait_for_path_release { release_at; _ }) ->
          Alcotest.(check (float 0.)) "heartbeat never restarts the response timer"
            expected release_at
        | Some (Loop.Continue_on_deferred_lane _ | Loop.Turn_stalled _) | None ->
          Alcotest.fail "expected the response wait" in
      after later;
      Runtime_quota_window.note_exhausted ~scope ~source:Provider_quota_refused
        ~resets_at:(later +. 20.);
      rest later (later +. 20.);
      after (later +. 20.)))
;;

let test_a_dated_quota_refusal_is_a_rest () =
  let hard_quota retry_after =
    Keeper_runtime_failure_route.Retry_after_observed
      { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after }
  in
  let describe_rest ~now = function
    | None -> "no rest"
    | Some { Keeper_walk_rest.release_at; waiting_on; basis } ->
      Printf.sprintf
        "rest %.0fs on %s (%s)"
        (release_at -. now)
        waiting_on
        (match basis with
         | Keeper_walk_rest.Failure_response -> "failure response"
         | Keeper_walk_rest.Observed_path_rest -> "observed rest"
         | Keeper_walk_rest.Retry_floor _ -> "minimum retry interval"
         | Keeper_walk_rest.Stated_walk_wait _ -> "stated walk wait")
  in
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let rest route =
        describe_rest ~now
          (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a dated quota refusal rests until the stated reset"
        "rest 3600s on quota_lane (failure response)"
        (rest (hard_quota (Some 3600.)));
      Alcotest.(check string) "a quota refusal with no stated reset is a failure"
        "no rest" (rest (hard_quota None));
      Alcotest.(check string) "a zero reset hint states no time"
        "no rest" (rest (hard_quota (Some 0.)));
      Alcotest.(check string) "a rate limit is a failure even with a stated wait"
        "no rest"
        (rest
           (Keeper_runtime_failure_route.Retry_after_observed
              { retry_class = Keeper_runtime_failure_route.Rate_limited
              ; retry_after = Some 3600.
              }));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 7200.);
      Alcotest.(check string) "the rest is the walk's later release when its path records one"
        "rest 7200s on other.test_model (observed rest)"
        (rest (hard_quota (Some 3600.)));
      Alcotest.(check string) "a fenced quota refusal is a failure though its path rests"
        "no rest"
        (rest
           (Keeper_runtime_failure_route.Exhausted_visible_alive
              { terminal =
                  Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                    Keeper_runtime_failure_route.Fenced_observation_unavailable
              }))));
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Alcotest.(check string) "a lane whose next walk serves does not rest"
        "no rest"
        (describe_rest ~now
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route:(hard_quota (Some 3600.))
              ~assignment_id:"quota_lane" None))))
;;

(* RFC-provider-path-rest §3.4: the chat lane's deferred retry reads the same
   next dispatch as the heartbeat. A suffix whose walk head serves is claimable
   at once; a resting head holds the retry until its release; a provider's
   capacity refusal is walked like a server error (#38061). The lane is the
   one resting path, so a suffix of it alone has nothing else to walk. *)
let test_a_chat_retry_follows_the_shared_next_dispatch () =
  with_runtime_config (runtime_toml_quota_lane_of [ "shared_a.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
      let not_before lane =
        let open Masc.Keeper_direct_runtime_continuation.For_testing in
        match retry_start ~now lane with
        | Claimable_now -> "claimable now"
        | After_path_rest at -> Printf.sprintf "claimable in %.0fs" (at -. now)
        | After_stall_interval at ->
          Printf.sprintf "after the stall interval in %.0fs" (at -. now)
      in
      let not_opened =
        Agent_core.Error.Api
          (Agent_core.Retry.Connect_failed
             { message = "failed to resolve hostname"
             ; kind = Llm_provider.Http_error.Dns_failure
             })
      in
      let rate_limited =
        Agent_core.Error.Provider
          (Llm_provider.Error.RateLimit
             { provider = "shared_a"; retry_after = None; detail = "rate limited" })
      in
      let capacity =
        Agent_core.Error.Provider
          (Llm_provider.Error.CapacityExhausted
             { scope = Llm_provider.Http_error.Failure_scope_unknown
             ; affected = []
             ; retry_after = Some 5.0
             ; detail = "pool saturated"
             })
      in
      Alcotest.(check string) "a serving walk head is claimable at once"
        "claimable now"
        (not_before
           (quota_lane_suffix ~failure:rate_limited
              [ "shared_a.test_model"; "other.test_model" ]));
      Alcotest.(check string) "a resting walk head holds the retry until its release"
        "claimable in 300s"
        (not_before (quota_lane_suffix ~failure:rate_limited [ "shared_a.test_model" ]));
      Alcotest.(check string) "a provider's capacity refusal walks to a serving suffix head"
        "claimable now"
        (not_before (quota_lane_suffix ~failure:capacity [ "other.test_model" ]));
      (* A connection that did not open marks no path, so the head still
         serves. A retry that would call the runtime that could not connect
         waits the heartbeat's stall interval instead of being claimed again
         at once; a suffix headed by another candidate is claimable at once,
         as the heartbeat continues on it. *)
      let stalled retry_pacing (lane : Keeper_walk_order.deferred_runtime_lane) =
        { lane with retry_pacing }
      in
      Alcotest.(check string) "a connection that did not open waits the stall interval"
        (Printf.sprintf "after the stall interval in %.0fs"
           (Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ()))
        (not_before
           (Keeper_turn_driver.For_testing.make_deferred_runtime_lane
              ~assignment_id:"quota_lane" ~failed_runtime_id:"other.test_model"
              ~next_runtime_id:"other.test_model" ~later_runtime_ids:[] ~failure:not_opened |> stalled Keeper_walk_order.Stall_before_retry));
      Alcotest.(check string) "a suffix headed by another candidate is claimable at once"
        "claimable now"
        (not_before (stalled Keeper_walk_order.Stalled_handoff
                       (quota_lane_suffix ~failure:not_opened [ "other.test_model" ])))))
;;

let test_rate_limit_candidate_survives_unchanged_reload_only () =
  with_env "SHARED_QUOTA_TEST_KEY" "fixture-shared-key" @@ fun () ->
  with_env "FRESH_QUOTA_TEST_KEY" "fixture-fresh-key" @@ fun () ->
  with_env "REBOUND_QUOTA_TEST_KEY" "fixture-rebound-key" @@ fun () ->
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let old = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
    let run_single runtime ~run_attempt =
      Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:(fun (rt : Runtime_instance.t) -> rt.id)
        ~quota_scope_of:(fun rt -> Some (Runtime_instance.quota_scope_of_runtime rt))
        ~candidate_backpressure_of:(fun (rt : Runtime_instance.t) -> Some rt.candidate_backpressure)
        ~candidate_dispatchable:(fun _ -> true)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt
        [runtime]
    in
    let attempt runtime reload =
      let result =
        run_single runtime ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
          reload ();
          attempt_without_effect (Error (rate_limit_error_from_a_429
            ~body:{|{"error":{"message":"rate limited","retry_after":300.0}}|} ())) None)
      in
      match result with
      | Error (Agent_core.Error.Api (Llm_provider.Retry.RateLimited { retry_after = Some seconds; _ })) ->
          Alcotest.(check (float 0.)) "body hint preserved" 300. seconds
      | Error _ | Ok _ -> Alcotest.fail "real transport 429 variant/hint changed"
    in
    attempt old (fun () -> ());
    let assert_order () = Alcotest.(check (list string)) "same binding remains demoted"
      ["other.test_model"; "shared_a.test_model"]
      (backpressure_order ["shared_a.test_model"; "other.test_model"]) in
    assert_order ();
    reload_runtime_config runtime_toml_quota_lane;
    assert_order ();
    (* After an unchanged reload, the preserved provider-stated wait holds a
       single-candidate walk without calling the provider again (K3). *)
    let k3_calls = ref 0 in
    let k3_result =
      run_single old ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
        incr k3_calls;
        Alcotest.fail "K3 stated wait must not call resting candidate")
    in
    Alcotest.(check int) "unchanged reload preserves K3 zero-call wait" 0 !k3_calls;
    (match k3_result with
     | Error err ->
       (match Keeper_internal_error.classify_masc_internal_error err with
        | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at = _ }) ->
          Alcotest.(check string) "preserved wait names resting binding"
            "shared_a.test_model" runtime_id
        | Some other ->
          Alcotest.failf "expected Provider_paths_waiting after unchanged reload, got %s"
            (Keeper_internal_error.kind_of_masc_internal_error other)
        | None ->
          Alcotest.failf "expected typed Provider_paths_waiting after unchanged reload, got %s"
            (Agent_core.Error.to_string err))
     | Ok _ -> Alcotest.fail "expected K3 Provider_paths_waiting error after unchanged reload");
    (* A frozen dispatch started on a serving binding finishes after the same id
       is bound to another credential reference. It must update only the old
       observation cell, leaving the replacement clean. *)
    reload_runtime_config
      (runtime_toml_quota_lane_with_shared_credential "FRESH_QUOTA_TEST_KEY");
    let frozen = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
    Alcotest.(check bool) "freshly rebound binding starts without backpressure" true
      (Option.is_none (Runtime_candidate_backpressure.candidate_backpressure
        ~now:(Unix.gettimeofday ()) ~candidate:frozen.candidate_backpressure));
    attempt frozen (fun () -> reload_runtime_config
      (runtime_toml_quota_lane_with_shared_credential "REBOUND_QUOTA_TEST_KEY"));
    Alcotest.(check bool) "old response lands on old frozen binding" true
      (Option.is_some (Runtime_candidate_backpressure.candidate_backpressure
        ~now:(Unix.gettimeofday ()) ~candidate:frozen.candidate_backpressure));
    Alcotest.(check bool) "replacement does not inherit old response" true
      (Option.is_none (observed_candidate "shared_a.test_model"));
    Alcotest.(check (list string)) "replacement starts in declared order"
      ["shared_a.test_model"; "other.test_model"]
      (backpressure_order ["shared_a.test_model"; "other.test_model"]))
;;

let test_rate_limit_survives_reload_without_keys () =
  with_env "SHARED_QUOTA_TEST_KEY" "" @@ fun () ->
  with_env "FRESH_QUOTA_TEST_KEY" "" @@ fun () ->
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let runtime = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:runtime.candidate_backpressure ~retry_after:(Some 300.);
    reload_runtime_config
      (runtime_toml_quota_lane_with_shared_credential "FRESH_QUOTA_TEST_KEY");
    Alcotest.(check bool) "the same endpoint retains its wait without either key"
      true (Option.is_some (observed_candidate "shared_a.test_model")))
;;

let test_direct_retry_owner_revalidates_recovery_and_reassignment () =
  let module Keeper_owner_error = Masc.Keeper_owner_error in
  let module Keeper_operation_runner = Masc.Keeper_operation_runner in
  let module Keeper_owner = Masc.Keeper_owner in
  let module Operation = Keeper_chat_operation in
  let module Semantic = Keeper_semantic_execution in
  let module Continuation = Masc.Keeper_direct_runtime_continuation in
  let ok = function Ok value -> value | Error error -> Alcotest.fail (Keeper_owner_error.error_to_string error) in
  let string_ok = function Ok value -> value | Error error -> Alcotest.fail error in
  List.iter (fun reassign ->
    let keeper_name = "direct-wait-recovery" in
    let config route = runtime_toml_quota_lane
      ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route in
    with_runtime_config (config "shared_a") (fun () ->
      reset_quota_lane_rests ();
      Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
      Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
        ~mono_clock:env#mono_clock @@ fun () ->
      let now () = Unix.gettimeofday () in
      let ready = ref false in
      let resumed, resolve_resumed = Eio.Promise.create () in
      let owner_p, resolve_owner = Eio.Promise.create () in
      let operation_id = Operation.Operation_id.of_string "direct-wait-owned-operation" |> string_ok in
      let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "direct-wait-trace" |> string_ok)
        ~turn_count:3 ~sha256:(Agent_core_sha256.digest_string "original input and completed effects")
        |> Result.get_ok in
      let runner : Keeper_operation_runner.operation_runner =
        { ready=(fun ~keeper_name:_ -> !ready)
        ; execute=(fun ~sw:_ ~keeper_name:_ ~claim ->
            let owner = Eio.Promise.await owner_p in
            let operation = claim () |> ok |> Option.get in
            let observed = Keeper_owner.direct_runtime_retry owner ~operation_id |> ok |> Option.get in
            Alcotest.(check bool) "checkpoint and completed effects retained" true
              (Keeper_checkpoint_ref.equal checkpoint observed.checkpoint);
            Alcotest.(check string) "current candidate dispatch"
              (if reassign then "other.test_model" else "shared_a.test_model") observed.next_runtime_id;
            Keeper_owner.resume_direct_runtime_retry owner ~operation_id ~observed |> ok;
            Eio.Promise.resolve resolve_resumed operation.operation_id;
            Keeper_operation_runner.Operation_succeeded {outcome_ref="same-operation-finished"})
        ; on_execution_settled=(fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ -> ()) ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())}
      in
      let path = Filename.temp_file "direct-retry-owner" ".sqlite3" in
      Sys.remove path;
      Eio.Switch.on_release sw (fun () -> if Sys.file_exists path then Sys.remove path);
      let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [
        "name", `String keeper_name; "trace_id", `String "direct-wait-trace";
        "activation_mode", `String "manual"]) |> string_ok in
      let owner = Keeper_owner.start ~base_path:(Filename.dirname path) ~sw ~store:{replace=(fun _ -> Ok ()); remove=(fun _ -> Ok ())}
        ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces") ~now ~operation_runner:(Some runner)
        ~keeper_name ~initial_meta:(Some meta) |> ok in
      Eio.Promise.resolve resolve_owner owner;
      Keeper_owner.submit_operation owner ~operation_id ~source:(`Assoc ["kind", `String "dashboard"])
        ~input:(`Assoc ["message", `String "continue original effects"]) |> ok |> ignore;
      let operation = Keeper_owner.claim_next_operation owner |> ok |> Option.get in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"shared_a"
        ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"shared_a.test_model"
        ~later_runtime_ids:[] ~failure:(Agent_core.Error.Internal "refused") in
      let old_deadline = now () +. 3600. in
      let continuation = Semantic.runtime_retry ~not_before:(Some old_deadline) ~checkpoint
        ~assignment_id:"shared_a" ~failed_runtime_id:"shared_a.test_model"
        ~next_runtime_id:"shared_a.test_model" ~later_runtime_ids:[] |> string_ok in
      let retry_wait = Continuation.For_testing.retry_wait ~keeper_name ~dispatch_snapshot:snapshot ~lane in
      Keeper_owner.defer_direct_runtime_retry ~retry_wait owner ~operation_id
        ~execution_digest:operation.execution_digest ~continuation |> ok |> ignore;
      Keeper_owner.wake_operation_drain owner |> ok;
      Alcotest.(check bool) "unrelated wake cannot bypass old rest" false
        (Keeper_owner.operation_projection owner).has_claimable_queued;
      let next_order = if reassign then "other" else "shared_a" in
      let next = next_order ^ ".test_model" in
      let refused_at = Float.ceil (now ()) in
      Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:refused_at
        ~candidate:(quota_lane_candidate next) ~retry_after:(Some 7200.);
      if reassign then reload_runtime_config (config next_order);
      Keeper_owner.wake_operation_drain owner |> ok;
      let replaced = Keeper_owner.direct_runtime_retry owner ~operation_id |> ok |> Option.get in
      Alcotest.(check string) "current route persisted while resting" next_order replaced.assignment_id;
      Alcotest.(check bool) "extension preserves the saved checkpoint" true
        (Keeper_checkpoint_ref.equal checkpoint replaced.checkpoint);
      Alcotest.(check (option (float 0.))) "later release survives the first deadline"
        (Some (refused_at +. 7200.)) replaced.not_before;
      Alcotest.(check (option (float 0.))) "owner wake follows the persisted release"
        replaced.not_before (Keeper_owner.operation_projection owner).next_runtime_retry_wake;
      Keeper_owner.wake_operation_drain owner |> ok;
      Alcotest.(check bool) "the same evidence never moves the deadline forward" true
        (Keeper_owner.direct_runtime_retry owner ~operation_id |> ok = Some replaced);
      ready := true;
      let recovered_at = Float.succ refused_at in
      Runtime_candidate_backpressure.note_candidate_success_at ~started_at:recovered_at
        ~answered_at:recovered_at ~candidate:(quota_lane_candidate next);
      let actual = Eio.Time.with_timeout_exn env#clock 2.0 (fun () -> Eio.Promise.await resumed) in
      Alcotest.(check bool) "owner automatically resumes original operation before old reset" true
        (Operation.Operation_id.equal operation_id actual && now () < old_deadline)))) [false; true]
;;

let require label = function Ok v -> v | Error _ -> Alcotest.fail label

(* A direct operation whose turn stopped, and the Keeper's history once another
   operation's turn closed after it. *)
type stopped_operation =
  { owner : Masc.Keeper_owner.t
  ; base_path : string
  ; session_dir : string
  ; original : Agent_core.Types.message list
  ; newer : Agent_core.Types.message list
  }

let stopped_keeper = "direct-history"
let stopped_session = "direct-history-trace"
let stopped_request = "Continue the original operation"
let stopped_operation_id =
  Keeper_chat_operation.Operation_id.of_string "original-operation" |> Result.get_ok

let stopped_config candidates =
  runtime_toml_quota_lane_of candidates
  ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" stopped_keeper

let stopped_candidates = ["shared_a.test_model"; "other.test_model"]

(* [defer] stops the operation at the history its turn saved. [body] runs with
   the operation claimed again. *)
let with_stopped_operation ~defer body =
  let open Masc in
  let module Registry = Keeper_owner_registry in
  let module Store = Keeper_checkpoint_store in
  let module Scope = Keeper_repetition_snapshot in
  let keeper_name = stopped_keeper and session_id = stopped_session in
  let message = stopped_request and operation_id = stopped_operation_id in
  with_runtime_config (stopped_config stopped_candidates) @@ fun () ->
  reset_quota_lane_rests ();
  Masc_test_deps.with_server_state_ready @@ fun () ->
  Eio_main.run @@ fun env ->
  let base_path = Filename.temp_dir "direct-retry-history-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Eio.Path.rmtree Eio.Path.(env#fs / base_path)) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock
    ~mono_clock:env#mono_clock @@ fun () ->
  Fs_compat.set_fs env#fs;
  let workspace = Workspace.default_config base_path in
  ignore (Workspace.init workspace ~agent_name:(Some keeper_name));
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc
      ["name", `String keeper_name; "trace_id", `String session_id;
       "activation_mode", `String "manual"]) |> require "make retry Keeper" in
  Keeper_meta_store.replace_snapshot workspace meta |> require "save retry Keeper";
  Registry.install_from_store ~sw ~operation_runner:None workspace
  |> require "install retry owner" |> ignore;
  let owner = Registry.get ~base_path ~keeper_name |> require "get owner" in
  let input = Keeper_chat_operation_payload.input_to_json ~message ~user_blocks:[]
      ~turn_instructions:None ~surface_context:None ~attachments:[]
    |> Keeper_chat_operation.canonical_json |> require "canonical input" in
  Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source:(`Assoc []) ~input
  |> require "submit original" |> ignore;
  let claim () =
    let claimed = Keeper_owner.claim_next_operation owner |> require "claim" |> Option.get in
    Alcotest.(check bool) "same operation" true
      (Keeper_chat_operation.Operation_id.equal claimed.operation_id operation_id)
  in
  claim ();
  let session_dir = Keeper_fs.keeper_session_dir workspace session_id in
  Fs_compat.mkdir_p session_dir;
  let save turn_count current messages =
    let checkpoint = checkpoint_with_session_id session_id in
    let scope = Keeper_execution_scope_id.direct_operation current in
    let frame = Scope.admit Scope.empty (Scope.Fresh scope) |> require "install scope" in
    Keeper_repetition_scope.save checkpoint.context frame;
    Store.save_agent_core_classified ~session_dir ~history_retained:1
      ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      { checkpoint with agent_name = keeper_name; turn_count; messages }
    |> require "save checkpoint" |> ignore
  in
  let asks turn text =
    { (Agent_core.Types.user_msg text) with
      Agent_core.Types.metadata =
        [ Keeper_turn_ref_metadata.canonical_key
        , `String (Printf.sprintf "%s#%d" session_id turn) ] } in
  let original = [asks 1 message; Agent_core.Types.assistant_msg "Saved result"] in
  save 1 operation_id original;
  defer ~base_path ~session_dir;
  let newer =
    original @ [asks 2 "Another request"; Agent_core.Types.assistant_msg "Answered"] in
  let another =
    Keeper_chat_operation.Operation_id.of_string "another-operation" |> require "operation id" in
  save 2 another newer;
  claim ();
  body { owner; base_path; session_dir; original; newer }
;;

let stored_messages ~session_dir =
  let module Store = Masc.Keeper_checkpoint_store in
  Store.load_agent_core_exact_snapshot ~session_dir ~session_id:stopped_session
  |> require "read the stored history" |> Store.exact_snapshot_messages
;;

(* What a continuation that read the history back to message [from] holds. *)
let check_holds_the_end ~session_dir ~from installed =
  let open Masc in
  let history = Keeper_turn_history.installed_history installed in
  let checkpoint = Keeper_turn_history.checkpoint history in
  Alcotest.(check int) "the turn holds its history from there on" from
    (Keeper_turn_history.first_message history);
  Keeper_direct_runtime_continuation.For_testing.validate_scope
    ~operation_id:stopped_operation_id checkpoint
  |> require "restore original scope";
  Alcotest.(check bool) "what the turn holds is the end of what is stored" true
    (List.drop from (stored_messages ~session_dir) = checkpoint.messages)
;;

let finish_retry_with_client ~base_path ~session_dir ~stored resumed =
  let open Masc in
  let module Log_turn = Keeper_turn_log_turn in
  let module Bridge = Keeper_turn_bridge in
  let keeper_name = stopped_keeper and session_id = stopped_session in
  let expected = match Keeper_direct_runtime_continuation.recovery_input resumed with
    | Some reference -> reference
    | None -> Alcotest.fail "restoring a displaced scope must identify its recovery input" in
  let head () =
    Keeper_turn_log_head.read ~session_dir ~session_id |> require "read the message boundary" in
  Alcotest.(check int) "the retry instruction is the only open message" 1 (head ()).open_messages;
  let keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
  let place : Keeper_turn_log_recorder.place =
    { keepers_dir; base_path; keeper_name; session_dir; session_id } in
  let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:3 in
  let runtime = "codex.fixture" in
  let history = Keeper_context_runtime.create_session ~session_id
      ~base_dir:(Keeper_fs.session_store_path_for_base_path base_path) in
  let client : Bridge.session_key =
    { client_kind = Codex; runtime_id = runtime; session_id = "thread-fixture" } in
  Log_turn.around ~place ~turn_ref ~runtime ~task:No_task ~stimuli:[]
    ~succeeded:Result.is_ok (fun turn ->
      Log_turn.note_resumable_operation turn;
      Keeper_context_runtime.persist_message ~keeper_name ~turn_ref
        ~source:Keeper_types_support.Direct_assistant history (Agent_core.Types.assistant_msg "finished");
      Bridge.record_client_turn ~base_path ~keeper_name { turn_ref; session = Some client }
      |> require "record the settled client";
      Log_turn.note_settled_client turn;
      Log_turn.note_answered_retry turn expected;
      Ok ())
  |> require "client finished";
  let after = head () in
  Alcotest.(check int) "no retry tail blocks the read end" 0 after.open_messages;
  Alcotest.(check int) "every saved message can be read" (List.length stored) after.closed_messages;
  Alcotest.(check bool) "closing does not rewrite the conversation" true
    (stored_messages ~session_dir = stored);
  let path = Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
  (match Keeper_turn_log_store.read_tail path with
   | Ok (Written { open_turn = None;
                   last = Closed { outcome = Completed; own = [ slice ]; after; _ }; _ }) ->
     Alcotest.(check int) "the retry owns that one message" 1 slice.take;
     Alcotest.(check int) "the log reaches the closed head" (List.length stored) after.closed_messages
   | _ -> Alcotest.fail "the completed turn must carry the new message boundary");
  let carry existing_messages =
    Bridge.uncheckpointed_official_turns ~base_path ~keeper_name ~trace_id:session_id
      ~session_dir ~existing_messages |> require "read the official reply" in
  let reply = carry stored in
  Alcotest.(check (list string)) "the official answer is still handed off"
    ["finished"] (List.map Agent_core.Types.text_of_message reply);
  Alcotest.(check int) "the same answer is never carried twice" 0
    (List.length (carry (stored @ reply)))
;;

(* [from] is the message the retry reads the Keeper's history back to: 0 for
   the whole, or the end of the turn the retry stopped at. *)
let with_loaded_direct_retry ~remove_candidate ~from body =
  let open Masc in
  let module Store = Keeper_checkpoint_store in
  let module Retry = Keeper_direct_runtime_continuation in
  let keeper_name = stopped_keeper and session_id = stopped_session in
  let operation_id = stopped_operation_id in
  let config = stopped_config and candidates = stopped_candidates in
  let defer ~base_path ~session_dir =
    let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"quota_lane"
        ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"other.test_model"
        ~later_runtime_ids:[] ~failure:(Agent_core.Error.Internal "hand off saved work") in
    Retry.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
      ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name) lane
    |> require "defer retry" in
  with_stopped_operation ~defer @@ fun { owner; base_path; session_dir; original; newer } ->
  let load () =
    Retry.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
      ~from:(fun () -> from) in
  if remove_candidate then (
    let pending () = Keeper_owner.direct_runtime_retry owner ~operation_id
      |> require "read pending retry" |> Option.get in
    let observed = pending () in
    let head () =
      let path = Store.agent_core_checkpoint_path ~session_dir ~session_id in
      In_channel.with_open_bin path In_channel.input_all
    in
    let before = head () in
    (* Keep the assignment name, but remove every saved candidate. *)
    reload_runtime_config (config ["shared_b.test_model"]);
    let refusal = match Retry.For_testing.restore_retry ~keeper_name observed with
      | Error detail -> detail
      | Ok _ -> Alcotest.fail "the saved candidate is still available" in
    (match load () with
     | Error detail -> Alcotest.(check string) "missing retry candidate" refusal detail
     | Ok _ -> Alcotest.fail "the removed candidate resumed");
    Alcotest.(check bool) "the newer scope and messages remain byte-for-byte intact" true
      (String.equal before (head ()));
    Alcotest.(check bool) "the failed load did not consume the retry" true
      (pending () = observed);
    let retained = Store.load_retained_exact_snapshot ~session_dir ~reference:observed.checkpoint
      |> require "read original checkpoint after refusal" in
    Alcotest.(check bool) "original input and result are still available" true
      (Store.exact_snapshot_messages retained = original);
    reload_runtime_config (config candidates));
  let resumed = load () |> require "resume the original operation" |> Option.get in
  check_holds_the_end ~session_dir ~from (Retry.installed resumed);
  let stored = stored_messages ~session_dir in
  Alcotest.(check bool) "newer history survives" true
    (List.take (List.length newer) stored = newer);
  (match List.drop (List.length newer) stored with
   | [resume] when resume.origin = Agent_core.Types.Recovery_instruction
                   && resume.role = Agent_core.Types.User ->
     Alcotest.(check bool) "the instruction carries the original input" true
       (contains ~needle:stopped_request (Agent_core.Types.text_of_message resume))
   | _ -> Alcotest.fail "expected one recovery instruction after the newer history");
  body ~owner ~base_path ~session_dir ~load ~stored resumed
;;

let test_direct_retry_resumes_after_another_operation ?(readmit = false) ~remove_candidate ~from () =
  let open Masc in
  let module Retry = Keeper_direct_runtime_continuation in
  let keeper_name = stopped_keeper and operation_id = stopped_operation_id in
  with_loaded_direct_retry ~remove_candidate ~from
  @@ fun ~owner ~base_path ~session_dir ~load ~stored first ->
  let resumed =
    if not readmit then first
    else (
      (* The checkpoint survived, the Owner has yet to consume the retry,
         and the first admission is lost. *)
      let second = load () |> require "load the still pending retry" |> Option.get in
      check_holds_the_end ~session_dir ~from (Retry.installed second);
      Alcotest.(check bool) "the second admission does not append another instruction" true
        (stored_messages ~session_dir = stored);
      second)
  in
  Retry.consume ~base_path ~keeper_name ~operation_id resumed |> require "consume once";
  Alcotest.(check bool) "no pending retry after consumption" true
    (load () |> require "read consumed retry" = None);
  finish_retry_with_client ~base_path ~session_dir ~stored resumed;
  Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:resumed"
  |> require "complete resumed operation" |> ignore
;;

let test_direct_retry_does_not_claim_matching_prose () =
  let open Masc in
  let module Store = Keeper_checkpoint_store in
  let session_id = stopped_session in
  with_loaded_direct_retry ~remove_candidate:false ~from:2
  @@ fun ~owner:_ ~base_path:_ ~session_dir ~load ~stored _ ->
  let instruction = List.hd (List.rev stored) in
  let check metadata =
    let source = Store.load_agent_core_exact_snapshot ~session_dir ~session_id
      |> require "read the active retry scope" in
    let checkpoint = Store.exact_snapshot_checkpoint source in
    let earlier = List.take (List.length stored - 1) checkpoint.messages in
    let messages = earlier @ [{ instruction with metadata }] in
    Store.save_agent_core_over_snapshot ~session_dir ~source
      ~boundary:Agent_core.Checkpoint_objects.Turn_continues { checkpoint with messages }
    |> Store.require_confirmed_installation |> require "replace the last instruction" |> ignore;
    let resumed = load () |> require "re-admit over the same text" |> Option.get in
    Alcotest.(check bool) "same scope and prose cannot establish input ownership" true
      (Option.is_none (Keeper_direct_runtime_continuation.recovery_input resumed));
    let head = Keeper_turn_log_head.read ~session_dir ~session_id |> require "inspect the tail" in
    Alcotest.(check int) "the unrelated instruction remains open" 1 head.open_messages;
    Alcotest.(check bool) "the retry leaves the messages alone" true
      (stored_messages ~session_dir = messages)
  in
  check (List.map (fun (key, _) -> key, `String "another-operation") instruction.metadata);
  check []
;;

(* A turn that handed over at its input limit goes on the same way, and adds
   nothing to the history. *)
let test_a_handed_over_turn_goes_on_after_another_operation ~from () =
  let open Masc in
  let module Store = Keeper_checkpoint_store in
  let module Saved = Keeper_direct_checkpoint_continuation in
  let keeper_name = stopped_keeper and session_id = stopped_session in
  let operation_id = stopped_operation_id in
  let defer ~base_path ~session_dir =
    let returned = Store.load_agent_core_exact_snapshot ~session_dir ~session_id
      |> require "the turn's checkpoint" |> Store.exact_snapshot_checkpoint in
    Saved.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
      ~history:(Keeper_turn_history.Full returned) ~receipt_waits:[]
    |> require "defer the handed-over turn" in
  with_stopped_operation ~defer @@ fun { owner; base_path; session_dir; original = _; newer } ->
  let load () =
    Saved.load ~base_path ~keeper_name ~operation_id ~session_dir ~session_id
      ~from:(fun () -> from) in
  let resumed = load () |> require "go on with the operation" |> Option.get in
  (match Saved.installed resumed with
   | Some installed -> check_holds_the_end ~session_dir ~from installed
   | None -> Alcotest.fail "an Agent Core turn goes on from the Keeper's history");
  Alcotest.(check bool) "the stored history is the newer one" true
    (stored_messages ~session_dir = newer);
  Saved.consume ~base_path ~keeper_name ~operation_id resumed |> require "consume once";
  Alcotest.(check bool) "nothing is pending after consumption" true
    (Option.is_none (load () |> require "read the consumed checkpoint"));
  Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"turn:resumed"
  |> require "complete resumed operation" |> ignore
;;

let test_direct_retry_retains_turn_entry_dispatch_witness () =
  let module Keeper_owner = Masc.Keeper_owner in
  let module Semantic = Keeper_semantic_execution in
  let keeper_name = "direct-wait-inflight" in
  let config candidates = runtime_toml_quota_lane_with_shared_credential
    ~candidate_ids:candidates "SHARED_QUOTA_TEST_KEY"
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name in
  with_runtime_config (config ["shared_a.test_model"; "other.test_model"]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let checkpoint = Keeper_checkpoint_ref.of_persisted
        ~trace_id:(Keeper_id.Trace_id.of_string "inflight-retry-trace" |> Result.get_ok)
        ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "owned effects") |> Result.get_ok in
      let lane = Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"quota_lane"
        ~failed_runtime_id:"shared_a.test_model" ~next_runtime_id:"shared_a.test_model"
        ~later_runtime_ids:["other.test_model"] ~failure:(Agent_core.Error.Internal "refused") in
      List.iter (fun id -> Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate id) ~retry_after:(Some 3600.))
        ["shared_a.test_model"; "other.test_model"];
      (* The operator edits the same lane while the provider call is in flight,
         before its continuation and live revalidation callback are created. *)
      reload_runtime_config (config ["other.test_model"; "shared_a.test_model"]);
      let now = Unix.gettimeofday () in
      let observed = Semantic.runtime_retry ~not_before:(Some (now +. 3600.)) ~checkpoint
        ~assignment_id:"quota_lane" ~failed_runtime_id:"shared_a.test_model"
        ~next_runtime_id:"shared_a.test_model" ~later_runtime_ids:["other.test_model"] |> Result.get_ok in
      let wait = Masc.Keeper_direct_runtime_continuation.For_testing.retry_wait
        ~keeper_name ~dispatch_snapshot:snapshot ~lane in
      match wait ~now ~observed with
      | Ok (Keeper_owner.Update_retry_wait {replacement; next_wait}) ->
        Alcotest.(check string) "same-name edit changes durable next candidate" "other.test_model" replacement.next_runtime_id;
        Alcotest.(check bool) "new rest remains explicit" true (Option.is_some replacement.not_before);
        (match next_wait ~now:(now +. 1.) ~observed:replacement with
         | Ok Keeper_owner.Keep_retry_wait -> ()
         | Ok (Keeper_owner.Update_retry_wait _) | Error _ -> Alcotest.fail "unchanged replacement must not extend its deadline")
      | Ok Keeper_owner.Keep_retry_wait | Error _ -> Alcotest.fail "turn-entry witness lost same-name lane change"));
  with_runtime_config (config ["shared_a.test_model"; "other.test_model"]) (fun () ->
    let checkpoint = Keeper_checkpoint_ref.of_persisted
      ~trace_id:(Keeper_id.Trace_id.of_string "restart-retry-trace" |> Result.get_ok)
      ~turn_count:1 ~sha256:(Agent_core_sha256.digest_string "owned effects") |> Result.get_ok in
    let retry = Semantic.runtime_retry ~not_before:(Some 100.) ~checkpoint
      ~assignment_id:"quota_lane" ~failed_runtime_id:"shared_a.test_model"
      ~next_runtime_id:"other.test_model" ~later_runtime_ids:["shared_a.test_model"] |> Result.get_ok in
    let restore () = Masc.Keeper_direct_runtime_continuation.For_testing.restore_retry
      ~keeper_name retry in
    let original = restore () |> Result.get_ok in
    Alcotest.(check bool) "restart keeps suffix reordered by quota evidence" true (original = retry);
    reload_runtime_config (config ["other.test_model"]);
    let survivor = restore () |> Result.get_ok in
    Alcotest.(check string) "restart retains surviving next candidate" "other.test_model" survivor.next_runtime_id;
    Alcotest.(check (list string)) "removed later candidate is filtered" [] survivor.later_runtime_ids;
    Alcotest.(check (option (float 0.))) "restart preserves durable deadline" retry.not_before survivor.not_before;
    reload_runtime_config (config ["shared_a.test_model"]);
    let later = restore () |> Result.get_ok in
    Alcotest.(check string) "removed head advances to saved later candidate" "shared_a.test_model" later.next_runtime_id;
    reload_runtime_config (config ["shared_b.test_model"]);
    Alcotest.(check bool) "empty saved suffix cannot restart the full lane" true
      (Result.is_error (restore ())))
;;

let test_provider_wait_follows_dispatch_changes_and_path_recovery () =
  let keeper_name = "wait-dependency" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "shared_a") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let snapshot () = Runtime.keeper_dispatch_snapshot ~keeper_name in
      Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:now
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let original = snapshot () in
      let basis =
        match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:rate_limited_route
                ~assignment_id:"shared_a" None with
        | Some (Keeper_walk_rest.Wait_until { basis; _ }) -> basis
        | Some (Keeper_walk_rest.Dispatch_now _) | None -> Alcotest.fail "a refused path must wait"
      in
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name ~dispatch_snapshot:original ~assignment_id:"shared_a"
          ~deferred_runtime_lane:None ~basis
      in
      Alcotest.(check bool) "the same refusal keeps its wait" false (interrupt ~now);
      reload_runtime_config (config "shared_a");
      Alcotest.(check bool) "an unchanged reload keeps its wait" false (interrupt ~now);
      Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ now)
        ~candidate:(quota_lane_candidate "shared_a.test_model");
      Alcotest.(check bool) "an observed recovery ends the old wait" true (interrupt ~now);
      let prepared_after_recovery =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name ~dispatch_snapshot:original ~assignment_id:"shared_a"
          ~deferred_runtime_lane:None ~basis
      in
      Alcotest.(check bool) "recovery between the wait decision and sleep also releases it"
        true (prepared_after_recovery ~now);
      reload_runtime_config (config "other");
      Alcotest.(check bool) "reassignment invalidates the old dispatch" false
        (Runtime.same_keeper_dispatch original (snapshot ()));
      reload_runtime_config (config "quota_lane");
      let lane = snapshot () in
      let reordered =
        runtime_toml_quota_lane_with_shared_credential
          ~candidate_ids:["other.test_model"; "shared_a.test_model"]
          "SHARED_QUOTA_TEST_KEY"
        ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name
      in
      reload_runtime_config reordered;
      Alcotest.(check bool) "same lane name with edited candidates differs" false
        (Runtime.same_keeper_dispatch lane (snapshot ()));
      let rebound =
        runtime_toml_quota_lane_with_shared_credential "REBOUND_QUOTA_TEST_KEY"
        ^ Printf.sprintf "\n[runtime.assignments]\n%S = \"quota_lane\"\n" keeper_name
      in
      reload_runtime_config rebound;
      Alcotest.(check bool) "same IDs with a rebound credential differ" false
        (Runtime.same_keeper_dispatch lane (snapshot ()))))
;;

let test_reassignment_releases_an_actual_provider_sleep () =
  let keeper_name = "sleep-reassignment" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "shared_a") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 3600.);
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name)
          ~assignment_id:"shared_a" ~deferred_runtime_lane:None
          ~basis:Keeper_walk_rest.Observed_path_rest
      in
      Eio_main.run (fun env ->
        let module Signal = Masc.Keeper_keepalive_signal in
        let clock = Eio.Stdenv.clock env in
        let sleeping, enter_sleep = Eio.Promise.create () in
        let wakeup = wake_flag true in
        Eio.Time.with_timeout_exn clock 10.0 (fun () ->
          Eio.Fiber.both
            (fun () ->
              let outcome =
                Signal.interruptible_sleep
                  ~wake_policy:Signal.Serve_wakeup_after_duration
                  ~interrupt_when:(fun () -> interrupt ~now:(Unix.gettimeofday ()))
                  ~clock ~stop:(Atomic.make false) ~wakeup
                  (fun () -> Eio.Promise.resolve enter_sleep (); 3600.0)
              in
              Alcotest.(check bool) "the new assignment releases the sleeping lane" true
                (match outcome with Signal.Woken -> true | Signal.Stopped | Signal.Timeout -> false);
              Alcotest.(check bool) "pending hint is consumed" false (Masc.Keeper_wake_flag.get wakeup))
            (fun () ->
              Eio.Promise.await sleeping;
              Alcotest.(check bool) "a Board hint alone kept the refusal waiting" true
                (Masc.Keeper_wake_flag.get wakeup);
              reload_runtime_config (config "other"))))))
;;

(* An official client (Codex app server here) has no HTTP identity. A reload
   that leaves its provider, model and binding as they were must keep its
   observation cell, or any runtime.toml save puts a demoted head back at the
   front of its lane. *)
let test_official_client_rate_limit_survives_unchanged_reload () =
  with_runtime_config runtime_toml_checkpoint_lane (fun () ->
    let head = Option.get (Runtime.get_runtime_by_id "codex.codex") in
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:head.Runtime_instance.candidate_backpressure ~retry_after:None;
    let order () =
      match Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now:(Unix.gettimeofday ()) "checkpoint_lane" with
      | Ok walk -> walk.Keeper_walk_order.order
      | Error _ -> Alcotest.fail "the lane resolves"
    in
    Alcotest.(check (list string)) "the resting official client walks last"
      [ "primary.test_model"; "codex.codex" ] (order ());
    reload_runtime_config runtime_toml_checkpoint_lane;
    Alcotest.(check bool) "the reloaded row keeps its observation" true
      (Option.is_some (observed_candidate "codex.codex"));
    Alcotest.(check (list string)) "it still walks last after the reload"
      [ "primary.test_model"; "codex.codex" ] (order ()))
;;

let test_rate_limit_credential_rotation_under_same_reference () =
  let key = "MASC_HTTP429_CANDIDATE_ROTATION_TEST_KEY" in
  let original = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value original ~default:""))
    (fun () ->
      Unix.putenv key "fixture-credential-before";
      let toml = runtime_toml_quota_lane_with_shared_credential key in
      with_runtime_config toml (fun () ->
        let old = Option.get (Runtime.get_runtime_by_id "shared_a.test_model") in
        let result = Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:(fun (rt : Runtime_instance.t) -> rt.id)
          ~quota_scope_of:(fun rt -> Some (Runtime_instance.quota_scope_of_runtime rt))
          ~candidate_backpressure_of:(fun (rt : Runtime_instance.t) -> Some rt.candidate_backpressure)
          ~candidate_dispatchable:(fun _ -> true)
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
            Unix.putenv key "fixture-credential-after";
            reload_runtime_config toml;
            attempt_without_effect (Error (rate_limit_error_from_a_429 ~body:"{}" ())) None)
          [old] in
        (match result with
         | Error (Agent_core.Error.Api (Llm_provider.Retry.RateLimited _)) -> ()
         | Error _ | Ok _ -> Alcotest.fail "expected actual transport rate limit");
        Alcotest.(check bool) "old observation stays attached to dispatched value" true
          (Option.is_some (Runtime_candidate_backpressure.candidate_backpressure
            ~now:(Unix.gettimeofday ()) ~candidate:old.candidate_backpressure));
        Alcotest.(check bool) "same reference with new resolved credential has no old observation" true
          (Option.is_none (observed_candidate "shared_a.test_model"))))
;;

let test_attempt_quota_scope_survives_runtime_reload () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let attempted_runtime =
           Option.get (Runtime.get_runtime_by_id "shared_a.test_model")
         in
         let attempted_scope = Runtime_instance.quota_scope_of_runtime attempted_runtime in
         let result =
           Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
             ~runtime_id:"quota_lane"
             ~runtime_id_of:(fun (runtime : Runtime_instance.t) -> runtime.id)
             ~quota_scope_of:(fun runtime ->
               Some (Runtime_instance.quota_scope_of_runtime runtime))
             ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
             ~run_attempt:(fun ~idx:_ ~runtime_id:_ _candidate ->
               reload_runtime_config
                 (runtime_toml_quota_lane_with_shared_credential
                    "REBOUND_QUOTA_TEST_KEY");
               attempt_without_effect
                 (Error
                    (Agent_core.Error.Provider
                       (Llm_provider.Error.HardQuota
                          { provider = "shared_a"
                          ; refusal = Llm_provider.Retry.Limit_spent
                          ; retry_after = Some 300.0
                          ; detail = "old account quota exhausted"
                          })))
                 None)
             [ attempted_runtime ]
         in
         (match result with
          | Error (Agent_core.Error.Provider (Llm_provider.Error.HardQuota _)) -> ()
          | Error error ->
            Alcotest.failf
              "expected hard-quota result, got %s"
              (Agent_core.Error.to_string error)
          | Ok _ -> Alcotest.fail "hard-quota attempt unexpectedly succeeded");
         let rebound_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
         in
         let now = Unix.gettimeofday () in
         Alcotest.(check bool)
           "response remains attributed to attempted credential"
           true
           (Option.is_some
              (Runtime_quota_window.active_until ~scope:attempted_scope ~now));
         Alcotest.(check (option (float 0.0)))
           "replacement credential is not charged for old response"
           None
           (Runtime_quota_window.active_until ~scope:rebound_scope ~now)))

let test_deferred_quota_order_is_frozen_before_predispatch () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Runtime_quota_window.reset_for_testing ();
    Fun.protect
      ~finally:Runtime_quota_window.reset_for_testing
      (fun () ->
         let shared_scope =
           Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
         in
         Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
           ~scope:shared_scope
           ~resets_at:500.0;
         let hint =
           Keeper_turn_driver.For_testing.make_deferred_runtime_lane
             ~assignment_id:"quota_lane"
             ~failed_runtime_id:"previous.test_model"
             ~next_runtime_id:"shared_a.test_model"
             ~later_runtime_ids:
               [ "shared_b.test_model"; "other.test_model" ]
             ~failure:(retryable_network_error "previous cycle failed")
         in
         let ordered =
           Keeper_walk_order.resumed_runtime_lane ~spill:Runtime.Own_assignment_only ~now:100.0 hint
         in
         Alcotest.(check (list string))
           "pre-dispatch and driver share the same reordered suffix"
           [ "other.test_model"
           ; "shared_a.test_model"
           ; "shared_b.test_model"
           ]
           (Keeper_walk_order.resumed_walk_ids ordered)))

(* An undated observation is a rest MASC chose. Noted after the suffix was
   frozen, it does not move the walk off the runtime the request was shaped
   for. *)
let test_deferred_dispatch_preserves_predispatch_quota_order () =
  Alcotest.(check (list string))
    "dispatch keeps the runtime frozen before pre-dispatch"
    [ "http://127.0.0.1:1" ]
    (dispatches_of_a_frozen_suffix ~note_after_freeze:(fun ~scope ->
       Runtime_quota_window.note_observed_exhausted
         ~source:Runtime_quota_window.Provider_quota_refused ~scope))

let test_checkpoint_denial_defers_exact_frozen_suffix_once () =
  let attempts = ref [] in
  let deferred = ref [] in
  let err =
    Agent_core.Error.Api
      (Agent_core.Retry.ServerError
         { status = 500; message = "checkpoint-observed failure" })
  in
  let result =
    Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_walk_deferral.Restart_cycle deferred)
      ~runtime_id:"lane.frozen"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := runtime_id :: !attempts;
        attempt_without_effect (Error err) None)
      [ "runtime.a"; "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "checkpoint denial must end the current run");
  Alcotest.(check (list string))
    "no same-run second POST"
    [ "runtime.a" ]
    (List.rev !attempts);
  match List.rev !deferred with
  | [ hint ] ->
    Alcotest.(check string)
      "failed runtime"
      "runtime.a"
      hint.Keeper_walk_order.failed_runtime_id;
    Alcotest.(check (list string))
      "frozen suffix preserved"
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
      (Keeper_walk_order.deferred_runtime_ids hint);
    Alcotest.(check bool)
      "nothing can happen twice, so the suffix opens the next turn"
      true
      (Keeper_walk_order.deferred_lane_opens_a_turn hint)
  | hints ->
    Alcotest.failf "expected one deferred suffix, got %d" (List.length hints)

let test_deferred_cycle_starts_at_supplied_successor_and_keeps_tail () =
  let attempts = ref [] in
  let result =
    Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"runtime.b"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        attempts := runtime_id :: !attempts;
        match runtime_id with
        | "runtime.b" ->
          attempt_without_effect (Error (retryable_network_error "b failed")) None
        | "runtime.c" -> attempt_without_effect (Ok runtime_id) None
        | "runtime.a" ->
          Alcotest.fail "failed lane prefix must not replay on the next cycle"
        | other -> Alcotest.failf "unexpected runtime %s" other)
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with
   | Ok runtime_id ->
     Alcotest.(check string) "same-run tail succeeds" "runtime.c" runtime_id
   | Error error ->
     Alcotest.failf "expected suffix success: %s" (Agent_core.Error.to_string error));
  Alcotest.(check (list string))
    "next cycle starts at B then advances to C"
    [ "runtime.b"; "runtime.c" ]
    (List.rev !attempts)

let test_deferred_cycle_post_checkpoint_replaces_hint_with_tail () =
  let deferred = ref [] in
  let result =
    Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_walk_deferral.Restart_cycle deferred)
      ~runtime_id:"runtime.b"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _candidate ->
        Alcotest.(check string) "only B attempted" "runtime.b" runtime_id;
        attempt_without_effect
          (Error (retryable_network_error "b checkpoint failure"))
          None)
      [ "runtime.b"; "runtime.c"; "runtime.d" ]
  in
  (match result with Error _ -> () | Ok _ -> Alcotest.fail "expected B failure");
  match List.rev !deferred with
  | [ hint ] ->
    Alcotest.(check (list string))
      "replacement hint is C,D"
      [ "runtime.c"; "runtime.d" ]
      (Keeper_walk_order.deferred_runtime_ids hint)
  | hints ->
    Alcotest.failf "expected one replacement hint, got %d" (List.length hints)

let test_single_candidate_checkpoint_failure_has_no_hint () =
  let deferred = ref [] in
  let result =
    Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
      ~retry_deferral:(collecting_deferral Keeper_walk_deferral.Restart_cycle deferred)
      ~runtime_id:"runtime.only"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id:_ _candidate ->
        attempt_without_effect
          (Error (retryable_network_error "only failed"))
          None)
      [ "runtime.only" ]
  in
  (match result with Error _ -> () | Ok _ -> Alcotest.fail "expected failure");
  Alcotest.(check int) "no successor means no hint" 0 (List.length !deferred)

(* §3.4: in a lane of that one path, the wait of a same-path suffix is the
   rest recorded on the path. A server error records none, so the retry
   dispatches at once; a 429 that stated its wait holds the path until then.
   A lane with another candidate walks on to it instead of waiting.

   This pins a branch the resume relies on and does not change: a walk of one
   path reads that path's rest. It is here as the record of what the resume
   inherits -- in particular that a server error, a dropped stream and a
   timeout resume with no wait at all, which is the case RFC §1.1 was written
   about (RFC §7 measures how often a resume with no wait fails again before
   running a tool). *)
let test_a_same_path_suffix_waits_only_for_a_recorded_rest () =
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let path = "other.test_model" in
      let same_path failure =
        Keeper_turn_driver.For_testing.make_deferred_runtime_lane
          ~assignment_id:"quota_lane" ~failed_runtime_id:path ~next_runtime_id:path
          ~later_runtime_ids:[] ~failure
      in
      let next ~route failure =
        let now = Unix.gettimeofday () in
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane"
             (Some (same_path failure)))
      in
      let server_route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution bad_gateway
      in
      Alcotest.(check string) "a server error dispatches the same path at once"
        ("dispatch " ^ path) (next ~route:server_route bad_gateway);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate path) ~retry_after:(Some 120.);
      Alcotest.(check string) "a stated 429 rest holds the same path until it ends"
        ("wait 120s for " ^ path)
        (next ~route:rate_limited_route bad_gateway)))
;;

(* The heartbeat loop's own restart path: one loop records the suffix a failed
   cycle left, a fresh loop on the same base path starts from it, and the
   settlement or an assignment change removes the file. *)
let test_heartbeat_restart_resumes_deferred_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.restart"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:"runtime.b"
        ~later_runtime_ids:[ "runtime.c" ]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    let before = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    Loop.record_deferred_lane before hint;
    let after = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    (match Loop.deferred_lane_for_assignment after ~assignment_id:"lane.restart" with
     | Some restored ->
       Alcotest.(check (list string))
         "restarted loop starts from the frozen successor"
         [ "runtime.b"; "runtime.c" ]
         (Keeper_walk_order.deferred_runtime_ids restored);
       Alcotest.(check bool)
         "typed accept rejection survives the restart"
         true
         (match Keeper_internal_error.classify_masc_internal_error restored.failure with
          | Some (Keeper_internal_error.Accept_rejected { reason_kind; _ }) ->
            reason_kind = Some Keeper_internal_error.Accept_no_usable_progress
          | _ -> false);
       Loop.consume_deferred_lane after restored
     | None -> Alcotest.fail "restarted heartbeat lost the deferred suffix");
    (* Dispatch consumed the suffix and runtime.b is running; a restart now,
       before the cycle settles, must still start from runtime.b. *)
    (match
       Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
         (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend")
     with
     | Some mid_run ->
       Alcotest.(check (list string))
         "restart while the successor runs resumes on it"
         [ "runtime.b"; "runtime.c" ]
         (Keeper_walk_order.deferred_runtime_ids mid_run)
     | None -> Alcotest.fail "restart during the successor's run walked back to runtime.a");
    Loop.settle_deferred_lane after None;
    Alcotest.(check bool)
      "settled suffix is not restored again"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend")));
    Loop.record_deferred_lane after hint;
    let reassigned = Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend" in
    Alcotest.(check bool)
      "changed assignment gets no suffix"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment reassigned ~assignment_id:"lane.other"));
    Alcotest.(check bool)
      "dropped suffix is not restored again"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend"))))
;;

(* The stored suffix keeps the fence, so a restart does not make the suffix a
   reason for a turn. *)
let test_a_restart_keeps_the_fence_of_a_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let restore () =
      Loop.restore_deferred_lane_slot ~lane_now:unchanged_lane ~base_path
        ~keepers_dir:(workspace_keepers_dir base_path) ~keeper_name:"backend"
    in
    Loop.record_deferred_lane (restore ())
      (Keeper_turn_driver.For_testing.make_deferred_runtime_lane
         ~assignment_id:"lane.restart"
         ~failed_runtime_id:"runtime.a"
         ~next_runtime_id:"runtime.b"
         ~later_runtime_ids:[ "runtime.c" ]
         ~failure:(effect_fence "runtime.a"));
    match Loop.deferred_lane_for_assignment (restore ()) ~assignment_id:"lane.restart" with
    | None -> Alcotest.fail "the restart lost the suffix"
    | Some restored ->
      Alcotest.(check (list string)) "the next turn still starts with the untried runtimes"
        [ "runtime.b"; "runtime.c" ]
        (Keeper_walk_order.deferred_runtime_ids restored);
      Alcotest.(check bool) "and still needs a reason of its own" false
        (Keeper_walk_order.deferred_lane_opens_a_turn restored))
;;

(* A cycle that raises after its dispatch consumed the suffix leaves no
   outcome to settle from. The lane settles empty: a restart then walks from
   the head like the in-process next cycle does, instead of resurrecting a
   suffix the live loop never sees. *)
let test_crashing_cycle_settles_no_suffix () =
  with_deferred_store (fun base_path ->
    let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
    let keepers_dir = workspace_keepers_dir base_path in
    let hint =
      Keeper_turn_driver.For_testing.make_deferred_runtime_lane
        ~assignment_id:"lane.restart"
        ~failed_runtime_id:"runtime.a"
        ~next_runtime_id:"runtime.b"
        ~later_runtime_ids:[ "runtime.c" ]
        ~failure:(accept_empty_no_progress_error "runtime.a")
    in
    let slot =
      Loop.restore_deferred_lane_slot
        ~lane_now:unchanged_lane ~base_path ~keepers_dir ~keeper_name:"backend"
    in
    Loop.record_deferred_lane slot hint;
    Loop.consume_deferred_lane slot hint;
    (match
       Loop.run_cycle_and_settle_lane
         ~run:(fun () -> raise (Failure "cycle crashed"))
         ~settle:(Loop.settle_deferred_lane slot)
         ~lane_of_outcome:(fun () -> Alcotest.fail "no outcome on raise")
     with
     | _ -> Alcotest.fail "the crash did not propagate"
     | exception (Failure msg) when String.equal msg "cycle crashed" -> ()
     | exception _ -> Alcotest.fail "the crash propagated as another exception");
    Alcotest.(check bool)
      "a restart after the crash walks from the head"
      true
      (Option.is_none
         (Loop.deferred_lane_for_assignment ~assignment_id:"lane.restart"
            (Loop.restore_deferred_lane_slot
               ~lane_now:unchanged_lane ~base_path ~keepers_dir ~keeper_name:"backend"))))
;;

(* The success path settles the outcome's own hint and returns the outcome. *)
let test_completed_cycle_settles_its_hint () =
  let module Loop = Masc.Keeper_heartbeat_loop.For_testing in
  let settled = ref [] in
  let outcome =
    Loop.run_cycle_and_settle_lane
      ~run:(fun () -> `Done)
      ~settle:(fun lane -> settled := lane :: !settled)
      ~lane_of_outcome:(function `Done -> Some "hint-b")
  in
  Alcotest.(check bool) "outcome is returned" true (outcome = `Done);
  Alcotest.(check (list (option string)))
    "outcome hint is settled"
    [ Some "hint-b" ]
    !settled
;;

let suites =
  [ ( "deferred suffix and direct retry"
    , [ Alcotest.test_case "a deferred suffix waits only while its walk head rests" `Quick
            test_a_deferred_suffix_waits_only_while_its_walk_head_rests
      ; Alcotest.test_case "a suffix after a possible effect waits for the cadence" `Quick
            test_a_suffix_after_a_possible_effect_waits_for_the_cadence
      ; Alcotest.test_case "reporting cannot restart an expired refusal" `Quick
            test_delayed_failure_release
      ; Alcotest.test_case "a dated quota refusal is a rest" `Quick
            test_a_dated_quota_refusal_is_a_rest
      ; Alcotest.test_case "a chat retry follows the shared next dispatch" `Quick
            test_a_chat_retry_follows_the_shared_next_dispatch
      ; Alcotest.test_case "a same-path suffix waits only for a recorded rest" `Quick
            test_a_same_path_suffix_waits_only_for_a_recorded_rest
      ; Alcotest.test_case "rate limit survives only unchanged binding reload" `Quick
            test_rate_limit_candidate_survives_unchanged_reload_only
      ; Alcotest.test_case "rate limit survives a keyless reload" `Quick
            test_rate_limit_survives_reload_without_keys
      ; Alcotest.test_case "direct retry retains in-flight dispatch witness" `Quick
            test_direct_retry_retains_turn_entry_dispatch_witness
      ; Alcotest.test_case "direct retry preserves another operation's newer history" `Quick
            (test_direct_retry_resumes_after_another_operation ~remove_candidate:false ~from:0)
      ; Alcotest.test_case "direct retry goes on from the end of the newer history" `Quick
            (test_direct_retry_resumes_after_another_operation ~remove_candidate:false ~from:2)
      ; Alcotest.test_case "a second retry load closes its one answered instruction" `Quick
            (test_direct_retry_resumes_after_another_operation ~readmit:true ~remove_candidate:false ~from:2)
      ; Alcotest.test_case "a second retry load leaves an unrelated instruction open" `Quick
            test_direct_retry_does_not_claim_matching_prose
      ; Alcotest.test_case "a handed-over turn goes on from the whole newer history" `Quick
            (test_a_handed_over_turn_goes_on_after_another_operation ~from:0)
      ; Alcotest.test_case "a handed-over turn goes on from the end of the newer history" `Quick
            (test_a_handed_over_turn_goes_on_after_another_operation ~from:2)
      ; Alcotest.test_case "removed retry candidate leaves the newer checkpoint alone" `Quick
            (test_direct_retry_resumes_after_another_operation ~remove_candidate:true ~from:2)
      ; Alcotest.test_case "direct retry owner follows recovery and reassignment" `Quick
            test_direct_retry_owner_revalidates_recovery_and_reassignment
      ; Alcotest.test_case "provider wait follows dispatch changes and recovery" `Quick
            test_provider_wait_follows_dispatch_changes_and_path_recovery
      ; Alcotest.test_case "reassignment releases an actual provider sleep" `Quick
            test_reassignment_releases_an_actual_provider_sleep
      ; Alcotest.test_case "official client rate limit survives unchanged reload" `Quick
            test_official_client_rate_limit_survives_unchanged_reload
      ; Alcotest.test_case "rate limit identity detects same-reference credential rotation" `Quick
            test_rate_limit_credential_rotation_under_same_reference
      ; Alcotest.test_case
            "hard quota keeps attempted scope across runtime reload"
            `Quick
            test_attempt_quota_scope_survives_runtime_reload
      ; Alcotest.test_case
            "deferred quota order is frozen before pre-dispatch"
            `Quick
            test_deferred_quota_order_is_frozen_before_predispatch
      ; Alcotest.test_case
            "deferred dispatch preserves pre-dispatch quota order"
            `Quick
            test_deferred_dispatch_preserves_predispatch_quota_order
      ; Alcotest.test_case
            "checkpoint denial defers exact frozen suffix once"
            `Quick
            test_checkpoint_denial_defers_exact_frozen_suffix_once
      ; Alcotest.test_case
            "deferred cycle starts at supplied successor and keeps tail"
            `Quick
            test_deferred_cycle_starts_at_supplied_successor_and_keeps_tail
      ; Alcotest.test_case
            "deferred post-checkpoint failure replaces hint with tail"
            `Quick
            test_deferred_cycle_post_checkpoint_replaces_hint_with_tail
      ; Alcotest.test_case
            "single candidate checkpoint failure has no hint"
            `Quick
            test_single_candidate_checkpoint_failure_has_no_hint
      ; Alcotest.test_case
            "heartbeat restart resumes the deferred suffix"
            `Quick
            test_heartbeat_restart_resumes_deferred_suffix
      ; Alcotest.test_case
            "a restart keeps the fence of a suffix"
            `Quick
            test_a_restart_keeps_the_fence_of_a_suffix
      ; Alcotest.test_case
            "crashing cycle settles no suffix"
            `Quick
            test_crashing_cycle_settles_no_suffix
      ; Alcotest.test_case
            "completed cycle settles its hint"
            `Quick
            test_completed_cycle_settles_its_hint
      ] )
  ]
