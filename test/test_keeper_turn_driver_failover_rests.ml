open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Dispatch = Masc.Keeper_attempt_dispatch
module Keeper_walk_deferral = Masc.Keeper_walk_deferral
module Keeper_composed_request = Masc.Keeper_composed_request

(* A 429 that named no wait is a rest MASC chose: it orders the walk and
   takes no candidate out of it (RFC-provider-path-rest 6.1, K4). A wait the
   provider stated is the tests further down. *)
let test_rate_limit_order_never_excludes_and_success_clears () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let ids = ["shared_a.test_model"; "shared_b.test_model"] in
    List.iter (fun id ->
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_rate_limit ~candidate:runtime.candidate_backpressure
        ~retry_after:None) ids;
    Alcotest.(check (list string)) "all observed candidates remain in declared order"
      ids (backpressure_order ids);
    let attempts = ref [] in
    let result = Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [runtime_id];
        attempt_without_effect
          (if String.equal runtime_id "shared_a.test_model" then
            Error (rate_limit_error_from_a_429 ~retry_after_header:(Some 300.) ~body:"{}" ())
           else Ok ()) None)
      (backpressure_order ids) in
    (match result with Ok () -> () | Error _ -> Alcotest.fail "all-demoted fallback was blocked");
    Alcotest.(check (list string)) "a rest without a stated time is ordering, not admission"
      ids !attempts;
    Alcotest.(check bool) "success clears the mark" true
      (Option.is_none (observed_candidate "shared_b.test_model"));
    match observed_candidate "shared_a.test_model" with
    | Some
        { Runtime_candidate_backpressure.rate_limit =
            Some (Runtime_candidate_backpressure.Unknown_scope_rate_limit { retry_after = Some seconds; _ })
        ; failed_attempt = _
        } ->
        Alcotest.(check (float 0.)) "actual HTTP header survives driver ingress" 300. seconds
    | Some _ | None ->
        Alcotest.fail "actual Retry-After hint was lost")
;;

(* The manifest sink may yield. An independent walk on the exact same
   candidate can finish before this walk publishes its observation. *)
let test_result_time_precedes_manifest_io () =
  let module B = Runtime_candidate_backpressure in
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let candidate = quota_lane_candidate id in
      let run outcome =
        let later = ref None in
        let emit_runtime_manifest ?status ?decision:_ _ =
          if status = Some "failed" || status = Some "completed" then (
            (* A strictly later request even on a coarse clock. *)
            let started_at = Float.succ (B.mark_attempt_started ()) in
            later := Some started_at;
            B.note_candidate_success_at ~candidate ~started_at ~answered_at:started_at)
        in
        let result = walk_once ~emit_runtime_manifest (fun _ -> outcome) [id] in
        Alcotest.(check bool) "the original result" (Result.is_ok outcome) (Result.is_ok result);
        Alcotest.(check bool) "the later attempt ran" true (Option.is_some !later);
        let held, answered = B.standing_evidence ~candidate ~now:(Unix.gettimeofday ()) in
        Alcotest.(check bool) "no delayed failure" true (Option.is_none held.failed_attempt);
        Alcotest.(check bool) "no delayed 429" true (Option.is_none held.rate_limit);
        Alcotest.(check (option (float 0.))) "the manifest cannot redate the prior answer"
          !later (Option.map (fun (answer : B.answered) -> answer.at) answered)
      in
      run (Error (retryable_network_error "overlap"));
      run (Error (rate_limit_error_from_a_429 ~retry_after_header:(Some 120.)
        ~body:{|{"error":{"message":"limited"}}|} ()));
      run (Ok ())))
;;

(* The roster row and the forecast write a basis and the TUI reads it back. *)
let test_a_release_basis_reads_back_from_its_own_spelling () =
  List.iter
    (fun basis ->
       let wire = Keeper_walk_rest.release_basis_to_wire basis in
       Alcotest.(check bool) (wire ^ " reads back") true
         (Keeper_walk_rest.release_basis_of_wire wire = Some basis))
    [ Keeper_walk_rest.Stated_by_provider; Keeper_walk_rest.Bounded_by_masc ];
  Alcotest.(check bool) "another spelling is no basis" true
    (Keeper_walk_rest.release_basis_of_wire "Stated_by_provider" = None)
;;

let test_provider_reset_tied_with_a_local_floor () =
  let head = "shared_a.test_model" in
  with_runtime_config (runtime_toml_quota_lane_of [ head ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Runtime_candidate_backpressure.mark_attempt_started () in
      let ends = now +. Keeper_walk_order.rate_limit_rest_sec ~retry_after:None in
      Runtime_candidate_backpressure.note_rate_limit_at
        ~candidate:(quota_lane_candidate head) ~noted_at:now ~retry_after:None;
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head)) ~resets_at:ends;
      match Keeper_walk_rest.path_rest ~now head with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = Keeper_walk_rest.Stated_by_provider } ->
        Alcotest.(check (float 0.)) "scope reset" ends release_at
      | Keeper_walk_rest.Path_resting { release_basis = Keeper_walk_rest.Bounded_by_masc; _ }
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "provider scope lost a tie to the local floor"))
;;

let test_short_provider_wait_does_not_hide_a_later_throttle () =
  let head = "shared_a.test_model" in
  with_runtime_config (runtime_toml_quota_lane_of [ head ]) (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let module B = Runtime_candidate_backpressure in
      let candidate = quota_lane_candidate head in
      let start = B.mark_attempt_started () in
      B.note_rate_limit_at ~candidate ~noted_at:start ~retry_after:(Some 10.);
      B.note_rate_limit_at ~candidate ~noted_at:(start +. 1.) ~retry_after:None;
      let now = start +. 2. in
      let stated = Runtime_candidate_standing.stated_until ~now ~quota_scope_of:(fun _ -> None)
          ~candidate_backpressure_of:(fun _ -> Some candidate) head in
      Alcotest.(check (option (float 0.))) "only the first refusal dated a reset"
        (Some (start +. 10.)) stated;
      match Keeper_walk_rest.path_rest ~now head with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = Keeper_walk_rest.Bounded_by_masc } ->
        Alcotest.(check (float 0.)) "Keeper retries after both rests"
          (start +. 1. +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
          release_at
      | Keeper_walk_rest.Path_resting { release_basis = Keeper_walk_rest.Stated_by_provider; _ }
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "the newer throttle was hidden"))
;;

let test_provider_resets_outlive_the_fallback_cap () =
  with_runtime_config
    (runtime_toml_quota_lane_of [ "shared_a.test_model"; "other.test_model" ])
    (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
      let head = "shared_a.test_model" and next = "other.test_model" in
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate head) ~retry_after:(Some (cap +. 7200.));
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id next))
        ~resets_at:(now +. cap +. 3600.);
      let suffix = quota_lane_suffix [head; next] in
      (match Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now suffix with
       | Keeper_walk_rest.Walk_waits_until { release_at; release_basis; resting_runtime_id } ->
         Alcotest.(check (float 0.01)) "wait until the earliest stated reset"
           (now +. cap +. 3600.) release_at;
         Alcotest.(check string) "the quota path releases first" next resting_runtime_id;
         Alcotest.(check string) "the provider stated that release" "stated_by_provider"
           (Keeper_walk_rest.release_basis_to_wire release_basis)
       | Keeper_walk_rest.Walk_head_serving _ -> Alcotest.fail "both paths are resting");
      (match Keeper_walk_rest.deferred_lane_rest ~spill:Runtime.Own_assignment_only ~now:(now +. cap +. 3601.) suffix with
       | Keeper_walk_rest.Walk_head_serving { runtime_id } ->
         Alcotest.(check string) "the released path takes the continuation" next runtime_id
       | Keeper_walk_rest.Walk_waits_until _ -> Alcotest.fail "the quota path is released")))
;;

(* The Keeper list publishes the same walk the failed-cycle wait reads, so a
   Keeper whose lane is out of quota no longer looks the same as one that can
   dispatch. A resting row carries the time the walk releases and who set it.
   A quota the provider did not date ends at MASC's cap, fixed when it was
   noted, so the row does not move between reads. *)
let quota_lane_path_rest ~now =
  Masc.Keeper_tool_surface_ops.runtime_path_rest_json ~keeper_name:"failover-test" ~now
    "quota_lane"
;;

let check_path_rest label ~status ~runtime_id ~release_basis json =
  let member key = Yojson.Safe.Util.member key json in
  Alcotest.(check string) (label ^ ": status") status
    (Yojson.Safe.Util.to_string (member "status"));
  Alcotest.(check string) (label ^ ": runtime") runtime_id
    (Yojson.Safe.Util.to_string (member "runtime_id"));
  Alcotest.(check bool) (label ^ ": release basis") true
    (Yojson.Safe.equal release_basis (member "release_basis"))
;;

let row_release_at json =
  match Yojson.Safe.Util.member "release_at" json with
  | `Float at -> Some at
  | _ -> None
;;

let test_the_list_row_says_serving_when_no_path_rests () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let row = quota_lane_path_rest ~now:(Unix.gettimeofday ()) in
      check_path_rest "the declared head serves"
        ~status:"serving" ~runtime_id:"shared_a.test_model" ~release_basis:`Null row;
      Alcotest.(check (option (float 0.))) "a serving row names no release" None
        (row_release_at row)))
;;

let test_the_list_row_says_resting_when_every_path_is_out_of_quota () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
             ~resets_at:(now +. 600.))
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ];
      let row = quota_lane_path_rest ~now in
      check_path_rest "a lane whose paths all rest is resting"
        ~status:"resting" ~runtime_id:"shared_a.test_model"
        ~release_basis:(`String "stated_by_provider") row;
      Alcotest.(check (option (float 0.01))) "until the stated reset" (Some (now +. 600.))
        (row_release_at row);
      check_path_rest "the row is serving again once the window ends"
        ~status:"serving" ~runtime_id:"shared_a.test_model" ~release_basis:`Null
        (quota_lane_path_rest ~now:(now +. 601.))))
;;

let test_an_undated_quota_row_does_not_move_between_reads () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id)))
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ];
      let first = quota_lane_path_rest ~now in
      check_path_rest "an undated quota is resting until MASC's cap"
        ~status:"resting" ~runtime_id:"shared_a.test_model"
        ~release_basis:(`String "bounded_by_masc") first;
      Alcotest.(check bool) "at the cap after it was noted" true
        (match row_release_at first with
         | Some at ->
           Float.abs (at -. (now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec ()))
           < 5.0
         | None -> false);
      Alcotest.(check bool) "a later read says the same thing" true
        (Yojson.Safe.equal first (quota_lane_path_rest ~now:(now +. 60.)))))
;;

(* Exhausting a lane does not turn the last candidate's quota reset into a
   deadline for every sibling. Use the observed fresh-walk rest and otherwise
   let the normal failed-cycle cadence run. *)
let test_a_failure_without_a_suffix_waits_until_a_fresh_walk_head_serves () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let decide () =
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only
             ~now ~route:rate_limited_route ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a serving sibling keeps ordinary cadence"
        "no provider wait" (decide ());
      Runtime_candidate_backpressure.note_rate_limit_at ~noted_at:now
        ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 600.);
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:(quota_lane_candidate "shared_b.test_model") ~retry_after:None;
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 900.);
      let floor = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec in
      Alcotest.(check string) "a resting fresh walk waits for its earliest release"
        (Printf.sprintf "wait %.0fs for shared_b.test_model" floor)
        (decide ());
      let last_quota = Keeper_runtime_failure_route.Retry_after_observed
        {retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = Some 3600.} in
      Alcotest.(check string) "last candidate quota cannot outlast the next walk's release"
        (Printf.sprintf "wait %.0fs for shared_b.test_model" floor)
        (describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:last_quota
            ~assignment_id:"quota_lane" None));
      Runtime_candidate_backpressure.note_candidate_success ~started_at:(Float.succ now)
        ~candidate:(quota_lane_candidate "shared_a.test_model");
      Alcotest.(check string) "an available sibling is not held by the last quota response"
        "no provider wait"
        (describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:last_quota
            ~assignment_id:"quota_lane" None))))
;;

(* A Muse turn refused for a spent subscription ends fenced
   ([Observation_unavailable]), so its route is [Exhausted_visible_alive]
   while its attempt rested the one path until the stated reset. On 2026-11-05
   a one-path Keeper sent that path 457 refused turns in 7 hours, each woken by
   the stimuli the last failed turn kept. The next dispatch reads the walk's
   rest whatever the route. *)
let test_a_fenced_failure_waits_for_the_rest_its_attempt_recorded () =
  with_runtime_config (runtime_toml_quota_lane_of [ "other.test_model" ]) (fun () ->
    Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
      reset_quota_lane_rests ();
      let now = Unix.gettimeofday () in
      let fenced =
        Keeper_runtime_failure_route.Exhausted_visible_alive
          { terminal =
              Keeper_runtime_failure_route.Provider_attempt_effect_fenced
                Keeper_runtime_failure_route.Fenced_observation_unavailable
          }
      in
      let decide ~now =
        describe_dispatch ~now
          (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:fenced
             ~assignment_id:"quota_lane" None)
      in
      Alcotest.(check string) "a fenced failure on a serving path keeps ordinary cadence"
        "no provider wait" (decide ~now);
      Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:(now +. 88441.0);
      Alcotest.(check string) "a fenced failure waits for the quota its attempt recorded"
        "wait 88441s for other.test_model" (decide ~now);
      let rotated =
        Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now
          ~route:(Keeper_runtime_failure_route.Rotate_now
                    { rotate = Keeper_runtime_failure_route.Auth_failed })
          ~assignment_id:"quota_lane" None
      in
      Alcotest.(check string) "a rotation with no candidate left waits for the same rest"
        "wait 88441s for other.test_model" (describe_dispatch ~now rotated);
      Alcotest.(check bool) "the wait is the walk's observed rest" true
        (match rotated with
         | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Observed_path_rest; _ }) -> true
         | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ })
         | Some (Keeper_walk_rest.Dispatch_now _) | None -> false);
      Alcotest.(check string) "the stated reset ends the wait"
        "no provider wait" (decide ~now:(now +. 88442.0))))
;;

let test_retry_floor_distinguishes_expiry_from_recovery () =
  let module B = Runtime_candidate_backpressure in
  let module Loop = Masc.Keeper_heartbeat_loop in
  let module Route = Keeper_runtime_failure_route in
  let keeper_name = "short-hint" and assignment_id = "other" in
  let runtime_id = "other.test_model" in
  let config = runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name assignment_id in
  with_runtime_config config (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let candidate = quota_lane_candidate runtime_id in
      let dispatch_snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let err = rate_limit_error_from_a_429
          ~body:{|{"error":{"message":"slow down"},"retry_after":0.25}|} () in
      let terminal = ref None and mark = ref None in
      let result = Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:assignment_id ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ ->
            mark := (fst (B.standing_evidence ~candidate ~now:0.)).rate_limit)
          ~on_lane_terminal_error:(fun t -> terminal := Some t)
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error err) None)
          [runtime_id] in
      Alcotest.(check bool) "an actual refusal reached the caller" true (Result.is_error result);
      let noted_at, failure_release_at, route = match !mark, !terminal with
        | Some (B.Unknown_scope_rate_limit {noted_at; retry_after = Some hint}),
          Some {Keeper_lane_walk.failure_release_at = Some floor; lane_error; _} ->
          Alcotest.(check (float 0.)) "the wire hint" 0.25 hint;
          noted_at, floor, Route.route_of_error ~boundary:Route.Agent_core_execution lane_error
        | _ -> Alcotest.fail "a 429 should supply both the hint and its retry floor" in
      let at seconds = noted_at +. seconds in
      let interrupt_at now =
        match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~failure_release_at
                ~route ~assignment_id None with
        | Some (Keeper_walk_rest.Wait_until { basis; release_at; _ }) ->
          Alcotest.(check (float 0.)) "the retry minimum" (at 1.) release_at;
          Loop.For_testing.provider_wait_interrupt ~keeper_name ~dispatch_snapshot
            ~assignment_id ~deferred_runtime_lane:None ~basis
        | None | Some (Keeper_walk_rest.Dispatch_now _) -> Alcotest.fail "no retry floor" in
      Alcotest.(check (option (float 0.))) "path release is the provider's own deadline"
        (Some (at 0.25))
        (Keeper_walk_rest.assignment_next_dated_release ~now:(at 0.1) ~spill:Runtime.Own_assignment_only
           assignment_id);
      let before = interrupt_at (at 0.1) in
      Alcotest.(check bool) "a clock tick does not prove recovery" false (before ~now:(at 0.3));
      let after = interrupt_at (at 0.3) in
      Alcotest.(check bool) "late reporting sees the same floor" false (after ~now:(at 0.4));
      B.note_candidate_success_at ~candidate ~started_at:noted_at ~answered_at:(at 0.5);
      Alcotest.(check bool) "a simultaneous start is insufficient" false (before ~now:(at 0.5));
      B.note_candidate_success_at ~candidate ~started_at:(at 0.3) ~answered_at:(at 0.6);
      B.note_unstarted_answer_at ~candidate ~answered_at:(at 0.7);
      Alcotest.(check bool) "a later successful attempt releases both decisions" true
        (before ~now:(at 0.7) && after ~now:(at 0.7));
      B.note_rate_limit_at ~candidate ~noted_at:(at 0.8) ~retry_after:(Some 30.);
      Alcotest.(check bool) "a newer wait remains authoritative" false (before ~now:(at 0.9))))
;;

(* RFC-provider-path-rest 6.1. A time the provider stated -- a quota reset or
   a usable Retry-After -- is a time the walk does not call the candidate
   before (K1). The candidate stays in the walk and is treated as one that
   was called and refused, without the call (K2). A walk left with only such
   candidates ends on the candidate that just failed (K5). *)
let with_quota_lane_rests_reset ?(config=runtime_toml_quota_lane) f =
  with_runtime_config config (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests f)
;;

let shared_quota_scope () =
  Option.get (Runtime.quota_scope_of_runtime_id "shared_a.test_model")
;;

(* [shared_a] and [shared_b] share the credential, so one stated reset holds
   both. *)
let note_shared_reset_ahead () =
  Runtime_quota_window.note_exhausted
    ~source:Runtime_quota_window.Provider_quota_refused
    ~scope:(shared_quota_scope ())
    ~resets_at:(Unix.gettimeofday () +. 300.0)
;;

let shared_account_refusal provider =
  Agent_core.Error.Provider
    (Llm_provider.Error.HardQuota
       { provider
       ; refusal = Llm_provider.Retry.Limit_spent
       ; retry_after = Some 300.0
       ; detail = "account quota exhausted"
       })
;;

let unexpected_candidate id = Alcotest.failf "unexpected candidate %s" id

(* The candidates the walk called, in order, and what the walk returned. *)
let recorded_walk ?allow_retry ?retry_deferral ?on_lane_terminal_error outcomes ids =
  let attempts = ref [] in
  let result =
    Lane_walk_fixture.walk
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
      ?allow_retry
      ?retry_deferral
      ?on_lane_terminal_error
      ~runtime_id:"quota_lane"
      ~runtime_id_of:Fun.id
      ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
      ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
        attempts := !attempts @ [ runtime_id ];
        attempt_without_effect (outcomes runtime_id) None)
      ids
  in
  !attempts, result
;;

let test_wait_during_probe_resumes_on_the_first_available_path () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let check_wait candidates expected tail delay =
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-wait" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
          deferred
      in
      let checked runtime_id =
        let release_at = now +. 600. in
        Runtime_quota_window.note_exhausted ~scope:(shared_quota_scope ())
          ~source:Payment_refused ~resets_at:release_at;
        Runtime_quota_window.note_exhausted
          ~scope:(Option.get (Runtime.quota_scope_of_runtime_id other))
          ~source:Provider_quota_refused ~resets_at:(now +. 60.);
        Error (Keeper_internal_error.core_error_of_masc_internal_error
                 (Provider_paths_waiting { runtime_id; release_at }))
      in
      let attempts = ref [] in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~contact_of:(fun ~attempt:_ -> Dispatch.Scope_probe)
          ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Scope_probe_only)
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch _ ->
            attempts := (runtime_id, dispatch) :: !attempts)
          ~attempt_continuation:(fun ~dispatch _ ->
            match dispatch with
            | Masc.Keeper_attempt_dispatch.Rejected_before_dispatch ->
              Runtime_attempt_dispatch.Next_may_dispatch
            | Dispatched -> Runtime_attempt_dispatch.Original_must_resolve)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempt_without_effect (checked runtime_id) None)
          candidates in
      Alcotest.(check bool) "the learned wait stopped the turn before dispatch" true
        (!attempts = [primary, Masc.Keeper_attempt_dispatch.Rejected_before_dispatch]);
      (match result with
       | Error e ->
         (match Keeper_internal_error.classify_masc_internal_error e with
          | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at }) ->
            Alcotest.(check string) "earliest runtime" expected runtime_id;
            Alcotest.(check (float 0.001)) "earliest release" (now +. delay) release_at
          | _ -> Alcotest.fail "lost the provider wait")
       | Ok _ -> Alcotest.fail "no path was ready");
      match !deferred with
      | [lane] ->
        Alcotest.(check string) "resume the saved operation" expected lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "keep remaining paths" tail lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check (float 0.001)) "retry follows earliest release" (now +. delay) at
         | _ -> Alcotest.fail "expected a deferred restart")
      | _ -> Alcotest.fail "resume the checkpoint exactly once")
  in
  check_wait [primary] primary [] 600.;
  check_wait [primary; other] other [primary] 60.
;;

let test_probe_retry_after ?(during_attempt = ignore) ?(also_count = false) ~refusal ~expect_wait () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let run contact composition later expect_resume =
    let ids = primary :: later in
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-retry" |> Result.get_ok in
      let deferred = ref [] and reported = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
          deferred in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
            reported := (runtime_id, dispatch, error) :: !reported)
          ~contact_of:(fun ~attempt -> if attempt = 0 then contact else Dispatch.Scope_probe)
          ~composed_request_of:(fun ~attempt ->
            if attempt = 0 then composition else Keeper_composed_request.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            during_attempt runtime_id;
            attempt_without_effect (Error refusal) None)
          ids in
      Alcotest.(check bool) "keep the provider refusal on the lane" true
        (result = Error refusal);
      Alcotest.(check bool) "record dispatched failures before scheduling" true
        (List.rev !reported =
          List.map (fun id -> id, Masc.Keeper_attempt_dispatch.Dispatched, refusal) ids);
      match expect_resume, !deferred with
      | false, [] -> ()
      | true, [lane] ->
        Alcotest.(check string) "first release" primary lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "all other waiting bindings remain"
          later lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "provider's 60 second wait"
             true (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected the stated wait")
      | _ -> Alcotest.fail "only an unsent turn should resume, and only once")
  in
  if also_count then (
    run Dispatch.Input_count Keeper_composed_request.Not_composed [] expect_wait;
    run Dispatch.Input_count Keeper_composed_request.Not_composed [other] expect_wait);

  run Dispatch.Scope_probe Keeper_composed_request.Scope_probe_only [] expect_wait;
  run Dispatch.Scope_probe Keeper_composed_request.Scope_probe_only [other] expect_wait;
  run Dispatch.Turn_request (Keeper_composed_request.Composed { transmitted_bytes = 20 }) [] false;
  run Dispatch.Turn_request Keeper_composed_request.Not_composed [] false;
  run Dispatch.Turn_request (Keeper_composed_request.Composed { transmitted_bytes = 20 }) [other] false;
  run Dispatch.Turn_request Keeper_composed_request.Not_composed [other] false
;;

(* The second path became unavailable after selection. A check without
   a dispatch cannot make the earlier, transmitted turn a zero-call wait. *)
let test_wait_after_dispatch () =
  let sent = "shared_a.test_model" and waiting = "other.test_model" in
  let exercise ~probe ~restarts failure =
    with_quota_lane_rests_reset (fun () ->
      let before = Unix.gettimeofday () in
      let release_at = before +. 600. in
      let deferred = ref [] and terminal = ref None in
      let restarted = ref 0 in
      let on_input_restart () = incr restarted; true in
      let operation_id = Keeper_operation_id.of_string "kmsg-later-wait" |> Result.get_ok in
      let retry_deferral = collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint
           { operation_id; start = From_admitted_input { on_input_restart } })
        deferred
      in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun record -> terminal := Some record)
          ~contact_of:(fun ~attempt ->
            if attempt = 0 then Dispatch.Turn_request
            else match probe with
              | `Preflight -> Dispatch.Local
              | `During_check | `Probe_429 -> Dispatch.Scope_probe)
          ~composed_request_of:(fun ~attempt ->
            if attempt = 0 then Keeper_composed_request.Composed { transmitted_bytes = 20 }
            else match probe with
              | `Preflight -> Keeper_composed_request.Not_composed
              | `During_check | `Probe_429 -> Keeper_composed_request.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            if String.equal runtime_id sent then attempt_without_effect (Error failure) None
            else
              let waiting =
                Keeper_internal_error.core_error_of_masc_internal_error
                  (Provider_paths_waiting { runtime_id; release_at })
              in
              match probe with
              | `Preflight -> attempt_rejected_before_dispatch waiting
              | `During_check -> attempt_without_effect (Error waiting) None
              | `Probe_429 ->
                attempt_without_effect (Error (Agent_core.Error.Api
                  (Agent_core.Retry.RateLimited { retry_after = Some 600.; message = "probe" })))
                  None)
          [sent; waiting]
      in
      Alcotest.(check bool) "the sent attempt owns the failure" true (result = Error failure);
      Alcotest.(check int) "do not replay a sent turn" 0 (List.length !deferred);
      Alcotest.(check int) "only a stalled turn restarts its admitted input" restarts !restarted;
      match !terminal with
      | Some { origin_runtime_id; origin_attempt; held = []; last_composed_request;
               checked_waits = [{runtime_id; until}]; _ } ->
        Alcotest.(check string) "transmitting owner" sent origin_runtime_id;
        Alcotest.(check int) "first attempt" 0 origin_attempt;
        Alcotest.(check bool) "transmission kept" true
          (last_composed_request = Keeper_composed_request.Composed { transmitted_bytes = 20 });
        Alcotest.(check string) "later check stays visible" waiting runtime_id;
        (match probe with
         | `Preflight | `During_check ->
           Alcotest.(check (float 0.)) "only this path waits" release_at until
         | `Probe_429 ->
           Alcotest.(check bool) "only the probe waited"
             true (until >= release_at && until <= Unix.gettimeofday () +. 600.))
      | _ -> Alcotest.fail "missing or unattributed terminal evidence")
  in
  List.iter (fun probe ->
    exercise ~probe ~restarts:0 (Agent_core.Error.Api
      (Agent_core.Retry.RateLimited { retry_after = Some 5.; message = "rate" }));
    exercise ~probe ~restarts:0 (Agent_core.Error.Api
      (Agent_core.Retry.ServerError { status = 503; message = "busy" }));
    exercise ~probe ~restarts:1 (retryable_network_error "stream went silent"))
    [`Preflight; `During_check; `Probe_429]
;;

let test_connection_failure_then_check () =
  let sent = "shared_a.test_model" and dns = "other.test_model"
  and waiting = "shared_b.test_model" in
  let network = Agent_core.Error.Api
    (Agent_core.Retry.Connect_failed
       { message = "could not resolve"; kind = Llm_provider.Http_error.Dns_failure }) in
  let busy = Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 503; message = "busy" }) in
  let exercise ?(first_unopened = false) ~contact ~failure ~check start ids =
    let input = ref [] in
    with_quota_lane_rests_reset ~config:(runtime_toml_quota_lane_of ids) (fun () ->
      let operation_id = Keeper_operation_id.of_string "kmsg-dns-check" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start }) deferred
      in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~contact_of:(fun ~attempt ->
            let id = List.nth ids attempt in
            if String.equal id dns then contact
            else if String.equal id sent then
              (if first_unopened then Dispatch.Local else Dispatch.Turn_request)
            else check)
          ~attempt_continuation:(fun ~dispatch _ ->
            input := dispatch :: !input;
            Runtime_attempt_dispatch.Next_may_dispatch)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            if String.equal runtime_id waiting && check = Dispatch.Scope_probe then
              attempt_without_effect (Error (Agent_core.Error.Api
                (Agent_core.Retry.RateLimited { retry_after = Some 600.; message = "probe" }))) None
            else if String.equal runtime_id waiting then
              attempt_rejected_before_dispatch
                (Keeper_internal_error.core_error_of_masc_internal_error
                   (Provider_paths_waiting { runtime_id; release_at = Unix.gettimeofday () +. 600. }))
            else if String.equal runtime_id dns then attempt_without_effect (Error failure) None
            else if first_unopened then attempt_rejected_before_dispatch network
            else attempt_without_effect (Error busy) None)
          ids
      in
      Alcotest.(check bool) "a count or a check did not send the turn" true
        (List.rev !input = List.map (fun id ->
           if String.equal id sent && not first_unopened then Dispatch.Dispatched
           else if String.equal id dns then Dispatch.turn contact
           else Dispatch.Rejected_before_dispatch) ids);
      let now = Unix.gettimeofday () in
      List.iter (fun (lane : Keeper_walk_order.deferred_runtime_lane) ->
        let held runtime_id =
          List.exists (Runtime_candidate_standing.holds_runtime ~now ~runtime_id) lane.stated_paths
        in
        Alcotest.(check bool) "only the sibling's check can hold it"
          (List.mem waiting ids) (held waiting);
        Alcotest.(check bool) "no quota wait was invented for the count" false (held dns);
        match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
        | After_stall_interval at ->
          Alcotest.(check (float 0.)) "the interrupted request waits the configured interval"
            (now +. Env_config_keeper.KeeperKeepalive.stall_retry_interval_sec ()) at
        | Claimable_now -> Alcotest.fail "a stalled preflight became immediately claimable"
        | After_path_rest at -> Alcotest.failf "recovery followed another path's wait until %f" at)
        !deferred;
      result, List.map (fun lane -> lane.Keeper_walk_order.next_runtime_id) !deferred)
  in
  let check_recovery (contact, failure) =
    List.iter (fun check ->
      let run = exercise ~contact ~failure ~check in
      let restarts = ref 0 in
      let initial = Keeper_walk_deferral.From_admitted_input
          { on_input_restart = (fun () -> incr restarts; true) } in
      let answer, resumed = run initial [dns; waiting] in
      Alcotest.(check bool) "the interrupted path owns the stall" true (answer = Error failure);
      Alcotest.(check int) "input restart exactly once" 1 !restarts;
      Alcotest.(check (list string)) "no checkpoint on first attempt" [] resumed;
      let retry = Keeper_walk_deferral.From_runtime_retry in
      let interrupted ids =
        let answer, resumed = run retry ids in
        Alcotest.(check bool) "retry keeps the original failure" true (answer = Error failure);
        Alcotest.(check (list string)) "only the unsent path resumes" [dns] resumed
      in
      interrupted [dns; waiting];
      if check = Dispatch.Local then interrupted [dns];
      List.iter (fun ids ->
        let _, resumed = run retry ids in
        Alcotest.(check (list string)) "an earlier send prevents unsent retry" [] resumed)
        [[sent; dns]; [sent; dns; waiting]])
      [ Dispatch.Local; Dispatch.Scope_probe ]
  in
  let dropped = retryable_network_error "counting connection closed" in
  List.iter check_recovery
    [ Dispatch.Turn_request, network
    ; Dispatch.Local, network
    ; Dispatch.Input_count, dropped
    ; Dispatch.Input_count, Agent_core.Error.Api (Agent_core.Retry.Timeout
        { message = "count deadline"; phase = None })
    ];
  (* The failed count demotes its runtime below the first one, which did
     not open a connection. Neither is an untried alternative. *)
  let failure, retry = exercise ~first_unopened:true ~contact:Dispatch.Input_count
      ~failure:dropped ~check:Dispatch.Local Keeper_walk_deferral.From_runtime_retry [sent; dns] in
  Alcotest.(check bool) "the second stall ended the walk" true (failure = Error dropped);
  Alcotest.(check (list string)) "the exhausted walk keeps the interrupted count" [dns] retry;
  let _, resumed = exercise ~contact:Dispatch.Turn_request ~failure:dropped ~check:Dispatch.Local
      Keeper_walk_deferral.From_runtime_retry [dns; waiting] in
  Alcotest.(check (list string)) "a lost generation reply cannot be replayed" [] resumed
;;

let test_preflight_limit_keeps_runtime_retry () =
  let primary = "shared_a.test_model" and other = "other.test_model" in
  let check_wait later =
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-model-preflight" |> Result.get_ok in
      let deferred = ref [] and attempted = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
          deferred
      in
      List.iter (fun id ->
        Runtime_quota_window.note_exhausted
          ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
          ~source:Payment_refused ~resets_at:(now +. 300.)) later;
      let refusal = Agent_core.Error.Provider (Llm_provider.Error.RateLimit
        { provider = "acp"; retry_after = Some 60.; detail = "model group spent" }) in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Not_composed)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempted := runtime_id :: !attempted;
            attempt_rejected_before_dispatch refusal)
          (primary :: later)
      in
      Alcotest.(check bool) "the preflight did not answer the turn" true (result = Error refusal);
      Alcotest.(check (list string)) "only the callable candidate" [primary] !attempted;
      match !deferred with
      | [lane] ->
        Alcotest.(check string) "earliest release" primary lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "retain the resting sibling" later lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "keep the preflight's release" true
             (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected a dated retry")
      | _ -> Alcotest.fail "resume the checkpoint exactly once")
  in
  check_wait [];
  check_wait [other]
;;

let test_probe_concurrent_release ~refusal () =
  (* A sibling learns the provider's reset after admission, while the
     probe is in flight. The refusal itself gives no retry time. *)
  let during_attempt runtime_id =
    let scope = Option.get (Runtime.quota_scope_of_runtime_id runtime_id) in
    Runtime_quota_window.note_exhausted ~scope ~source:Payment_refused
      ~resets_at:(Unix.gettimeofday () +. 60.)
  in
  test_probe_retry_after ~during_attempt ~refusal ~expect_wait:true ()
;;

let test_probe_wait_expires_while_reporting () =
  with_quota_lane_rests_reset (fun () ->
    let runtime_id = "shared_a.test_model" in
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-done" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
        deferred in
    let refusal = Agent_core.Error.Api (Agent_core.Retry.RateLimited
      { retry_after = Some 0.001; message = "short wait" }) in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _ -> Unix.sleepf 0.005)
        ~contact_of:(fun ~attempt:_ -> Dispatch.Scope_probe)
        ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Scope_probe_only)
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Error refusal) None)
        [runtime_id] in
    Alcotest.(check bool) "keep the original response" true (result = Error refusal);
    match !deferred with
    | [lane] ->
      (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start
               ~now:(Unix.gettimeofday ()) lane with
       | Claimable_now -> ()
       | _ -> Alcotest.fail "the wait ended during reporting")
    | _ -> Alcotest.fail "an elapsed wait must still leave the checkpoint claimable")
;;

let test_client_refusal_after_dated_probe () =
  let module EC = Masc.Keeper_error_classify in
  let primary = "other.test_model" and sent = "shared_a.test_model"
  and other = "shared_b.test_model" in
  let busy = Agent_core.Error.Api
    (Agent_core.Retry.ServerError { status = 503; message = "down" }) in
  let dns = Agent_core.Error.Api
    (Agent_core.Retry.Connect_failed
       { message = "could not resolve"; kind = Llm_provider.Http_error.Dns_failure }) in
  let exercise ?(failure = busy) candidates continuation ~rescheduled =
    with_quota_lane_rests_reset (fun () ->
      let attempted = ref [] in
      let quota = Agent_core.Error.Api
          (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" }) in
      let refusal = Keeper_account_refusal.core_error Client_needs_native_tools in
      let deferred = ref [] and terminal = ref None in
      let retry_deferral = collecting_deferral continuation deferred in
      let before = Unix.gettimeofday () in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~on_lane_terminal_error:(fun record -> terminal := Some record)
          ~contact_of:(fun ~attempt ->
            let id = List.nth candidates attempt in
            if String.equal id sent then Dispatch.Turn_request
            else if String.equal id primary then Dispatch.Scope_probe
            else Dispatch.Local)
          ~composed_request_of:(fun ~attempt ->
            let id = List.nth candidates attempt in
            if String.equal id sent then Keeper_composed_request.Composed { transmitted_bytes = 20 }
            else if String.equal id primary then Keeper_composed_request.Scope_probe_only
            else Keeper_composed_request.Not_composed)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempted := runtime_id :: !attempted;
            if String.equal runtime_id primary then attempt_without_effect (Error quota) None
            else if String.equal runtime_id sent then attempt_without_effect (Error failure) None
            else if String.equal runtime_id other then attempt_rejected_before_dispatch refusal
            else unexpected_candidate runtime_id)
          candidates
      in
      Alcotest.(check (list string)) "the walk attempted each path in order" candidates (List.rev !attempted);
      Alcotest.(check bool) "keep the final client refusal" true (result = Error refusal);
      (match !terminal with
       | Some { origin_runtime_id; held = []; checked_waits = [{runtime_id; until}]; _ } ->
         Alcotest.(check string) "the terminal client differs from the wait" other origin_runtime_id;
         Alcotest.(check string) "keep the attempted path" primary runtime_id;
         Alcotest.(check bool) "the release is exactly the provider's wait after the probe" true
           (until >= before +. 60. && until <= Unix.gettimeofday () +. 60.)
       | _ -> Alcotest.fail "a checked path must not be reported as uncalled");
      match !deferred with
      | [lane] when rescheduled ->
        let retry = EC.degraded_retry_of_deferred_lane lane in
        Alcotest.(check string) "resume on the candidate already probed" primary retry.next_runtime;
        Alcotest.(check string) "the receipt preserves the wait" Keeper_internal_error.provider_paths_waiting_kind
          (EC.degraded_retry_reason_to_string retry.fallback_reason)
      | [] when not rescheduled -> ()
      | _ -> Alcotest.fail "the wait must not change the input's continuation policy")
  in
  let operation_id = Keeper_operation_id.of_string "kmsg-probe-client" |> Result.get_ok in
  let resume = Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry } in
  exercise [primary; other] resume ~rescheduled:true;
  exercise [sent; primary; other] resume ~rescheduled:false;
  exercise [primary; sent; other] resume ~rescheduled:false;
  exercise ~failure:dns [primary; sent; other] resume ~rescheduled:true;
  exercise ~failure:dns [sent; primary; other] resume ~rescheduled:true;
  exercise [primary; other] resume_chat_operation ~rescheduled:false;
  exercise [primary; other] Keeper_walk_deferral.Restart_cycle ~rescheduled:false
;;

let test_unsent_final_candidate_keeps_earlier_and_waiting_rest_waits () =
  let primary = "shared_a.test_model" and sibling = "shared_b.test_model"
  and other = "other.test_model" in
  let dated_429 =
    Agent_core.Error.Api
      (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" })
  in
  let dated_402 =
    Agent_core.Error.Api
      (Agent_core.Retry.PaymentRequired { status = 402; retry_after = Some 60.; message = "pay" })
  in
  let server_503 =
    Agent_core.Error.Api (Agent_core.Retry.ServerError { status = 503; message = "down" })
  in
  let dns_failure =
    Agent_core.Error.Api
      (Agent_core.Retry.Connect_failed
         { message = "failed to resolve hostname"
         ; kind = Llm_provider.Http_error.Dns_failure
         })
  in
  (* 1. Earlier candidate learned a dated wait during its probe; last candidate
        ends on an undated probe refusal (check_wait = None). Keep the earlier
        wait (and any sibling waiting on the same scope) so the resumed
        checkpoint is not dropped. *)
  List.iter (fun (ids, first_err, expected_tail) ->
    with_quota_lane_rests_reset (fun () ->
      let now = Unix.gettimeofday () in
      let operation_id = Keeper_operation_id.of_string "kmsg-probe-tail-undated" |> Result.get_ok in
      let deferred = ref [] in
      let retry_deferral =
        collecting_deferral
          (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
          deferred
      in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~contact_of:(fun ~attempt:_ -> Dispatch.Scope_probe)
          ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Scope_probe_only)
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            let err =
              if String.equal runtime_id primary then first_err
              else if String.equal runtime_id other then payment_error
              else unexpected_candidate runtime_id
            in
            attempt_without_effect (Error err) None)
          ids
      in
      Alcotest.(check bool) "keep the final candidate refusal on the lane" true
        (result = Error payment_error);
      match !deferred with
      | [ lane ] ->
        Alcotest.(check string) "resume on the earlier waiting candidate" primary
          lane.Keeper_walk_order.next_runtime_id;
        Alcotest.(check (list string)) "keep all waiting bindings" expected_tail
          lane.later_runtime_ids;
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
         | After_path_rest at ->
           Alcotest.(check bool) "preserve earlier candidate's 60 second wait" true
             (at >= now +. 60. && at <= Unix.gettimeofday () +. 60.)
         | _ -> Alcotest.fail "expected the earlier stated wait")
      | _ -> Alcotest.fail "earlier probe wait must preserve the resumed checkpoint"))
    [ [ primary; other ], dated_429, []
    ; [ primary; other; sibling ], dated_402, [ sibling ]
    ];
  (* 2. K5: callable candidate ends on an undated probe refusal while a sibling
        in waiting_rest is inside a provider-stated wait. *)
  with_quota_lane_rests_reset (fun () ->
    let now = Unix.gettimeofday () in
    Runtime_quota_window.note_exhausted ~scope:(shared_quota_scope ())
      ~source:Payment_refused ~resets_at:(now +. 60.);
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-k5-undated" |> Result.get_ok in
    let deferred = ref [] and terminal = ref None in
    let retry_deferral =
      collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
        deferred
    in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~contact_of:(fun ~attempt:_ -> Dispatch.Scope_probe)
        ~composed_request_of:(fun ~attempt:_ -> Keeper_composed_request.Scope_probe_only)
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error payment_error) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "keep the callable candidate refusal under K5" true
      (result = Error payment_error);
    (match !terminal with
     | Some lane_terminal ->
       Alcotest.(check (list string)) "held names the waiting sibling" [ primary ]
         (List.map (fun (h : Keeper_runtime_walk_evidence.held) -> h.runtime_id) lane_terminal.held)
     | None -> Alcotest.fail "expected lane terminal error");
    match !deferred with
    | [ lane ] ->
      Alcotest.(check string) "resume on the waiting sibling" primary lane.Keeper_walk_order.next_runtime_id;
      Alcotest.(check (list string)) "no extra waiting bindings" [] lane.later_runtime_ids;
      (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
       | After_path_rest at ->
         Alcotest.(check (float 0.001)) "preserve waiting sibling release time" (now +. 60.) at
       | _ -> Alcotest.fail "expected the waiting sibling's stated wait")
    | _ -> Alcotest.fail "K5 waiting sibling must preserve the resumed checkpoint");
  (* 3. Negative guard: if the final candidate actually sent the turn, do not
        defer the pre-turn checkpoint using an earlier candidate's probe wait. *)
  with_quota_lane_rests_reset (fun () ->
    let operation_id = Keeper_operation_id.of_string "kmsg-probe-tail-sent" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
        deferred
    in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~contact_of:(fun ~attempt -> if attempt = 0 then Dispatch.Scope_probe else Dispatch.Turn_request)
        ~composed_request_of:(fun ~attempt ->
          if attempt = 0 then Keeper_composed_request.Scope_probe_only
          else Keeper_composed_request.Composed { transmitted_bytes = 20 })
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          let err = if String.equal runtime_id primary then dated_429 else server_503 in
          attempt_without_effect (Error err) None)
        [ primary; other ]
    in
    Alcotest.(check bool) "keep the sent turn's failure" true (result = Error server_503);
    Alcotest.(check int) "do not defer checkpoint once a later candidate sent the turn" 0
      (List.length !deferred));
  (* 4. Connection_not_opened guard: a plain DNS/connect failure on the only
        callable candidate keeps its own stall restart (From_admitted_input)
        and same-path retry (From_runtime_retry) instead of waiting on another
        account's 300s stated reset. *)
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let operation_id = Keeper_operation_id.of_string "kmsg-dns-admitted" |> Result.get_ok in
    let deferred = ref [] and restarts = ref 0 in
    let retry_deferral =
      collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint
           { operation_id
           ; start = Keeper_walk_deferral.From_admitted_input { on_input_restart = (fun () -> incr restarts; true) }
           })
        deferred
    in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error dns_failure) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "DNS failure remains visible" true (result = Error dns_failure);
    Alcotest.(check int) "From_admitted_input still restarts after DNS failure" 1 !restarts;
    Alcotest.(check int) "From_admitted_input does not defer onto waiting sibling" 0
      (List.length !deferred));
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let operation_id = Keeper_operation_id.of_string "kmsg-dns-retry" |> Result.get_ok in
    let deferred = ref [] in
    let retry_deferral =
      collecting_deferral
        (Keeper_walk_deferral.Resume_operation_checkpoint { operation_id; start = Keeper_walk_deferral.From_runtime_retry })
        deferred
    in
    let result =
      Lane_walk_fixture.walk
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id ~retry_deferral
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
          if String.equal runtime_id other
          then attempt_without_effect (Error dns_failure) None
          else unexpected_candidate runtime_id)
        [ other; primary ]
    in
    Alcotest.(check bool) "DNS failure remains visible on retry" true (result = Error dns_failure);
    match !deferred with
    | [ lane ] ->
      Alcotest.(check string) "From_runtime_retry resumes on the connect-failed path, not the 300s waiting sibling"
        other lane.Keeper_walk_order.next_runtime_id;
      Alcotest.(check (list string)) "no forced waiting sibling tail" [] lane.later_runtime_ids
    | _ -> Alcotest.fail "expected same-path deferral on connect-failed candidate")
;;

let test_a_walk_leaves_a_candidate_uncalled_before_its_stated_reset () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" -> Ok ()
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    (match result with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf "the candidate that can be called did not serve: %s"
         (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "neither candidate of the resting account is called"
      [ "other.test_model" ] attempts;
    Alcotest.(check bool) "an answer elsewhere leaves the stated reset in place" true
      (Option.is_some
         (Runtime_quota_window.active_until ~scope:(shared_quota_scope ())
            ~now:(Unix.gettimeofday ()))))
;;

let test_a_walk_calls_a_candidate_once_its_stated_reset_has_passed () =
  with_quota_lane_rests_reset (fun () ->
    Runtime_quota_window.note_exhausted
      ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(shared_quota_scope ())
      ~resets_at:(Unix.gettimeofday () -. 1.0);
    let attempts, result =
      recorded_walk
        (function
          | "shared_a.test_model" -> Ok ()
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "other.test_model" ]
    in
    (match result with
     | Ok () -> ()
     | Error error ->
       Alcotest.failf "the head did not serve: %s" (Agent_core.Error.to_string error));
    Alcotest.(check (list string)) "the head is called after its reset"
      [ "shared_a.test_model" ] attempts)
;;

(* The same rule for a Retry-After a 429 carried, which rests the candidate
   alone. The walk calls the other candidate first, and when that one fails
   nothing is left to call. *)
let test_a_walk_leaves_a_candidate_uncalled_inside_its_stated_retry_after () =
  with_quota_lane_rests_reset (fun () ->
    Runtime_candidate_backpressure.note_rate_limit
      ~candidate:(quota_lane_candidate "shared_a.test_model") ~retry_after:(Some 300.);
    let attempts, result =
      recorded_walk
        (function
          | "shared_b.test_model" ->
            Error (retryable_network_error "shared_b dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "only the candidate outside a stated wait is called"
      [ "shared_b.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError _)) -> ()
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

(* shared_a's refusal dates the account shared_b also uses, while the walk
   runs. When other then fails, the walk has no candidate it can call and
   ends on that failure. Before, it called shared_b into the same refusal. *)
let test_a_walk_ends_on_the_last_candidate_it_can_call () =
  with_quota_lane_rests_reset (fun () ->
    let attempts, result =
      recorded_walk
        (function
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | "other.test_model" -> Error (retryable_network_error "other dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    Alcotest.(check (list string)) "the sibling the refusal dated is not called"
      [ "shared_a.test_model"; "other.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError _)) -> ()
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

let held_runtime_ids (terminal : Keeper_lane_walk.lane_terminal_error) =
  List.map (fun (held : Keeper_runtime_walk_evidence.held) -> held.runtime_id) terminal.held
;;

(* #57730: the lane's terminal names the candidates K5 left uncalled and the
   time each waits for, so the turn's receipt says why the walk stopped
   before them. Before, only a log line without the Keeper's name said so. *)
let test_a_walk_that_ends_with_candidates_waiting_names_them_and_their_times () =
  with_quota_lane_rests_reset (fun () ->
    let terminal = ref None in
    let before = Unix.gettimeofday () in
    let attempts, (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        (function
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | "other.test_model" -> Error (retryable_network_error "other dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ]
    in
    Alcotest.(check (list string)) "the sibling the refusal dated is not called"
      [ "shared_a.test_model"; "other.test_model" ] attempts;
    match !terminal with
    | None -> Alcotest.fail "the walk reported no terminal"
    | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
      Alcotest.(check string) "the walk ends on the candidate that just failed"
        "other.test_model" terminal.origin_runtime_id;
      Alcotest.(check (list string)) "the uncalled sibling is named"
        [ "shared_b.test_model" ] (held_runtime_ids terminal);
      Alcotest.(check bool) "with the reset the refusal stated, 300 s on" true
        (List.for_all
           (fun (held : Keeper_runtime_walk_evidence.held) -> held.until >= before +. 300.)
           terminal.held))
;;

let test_a_walk_that_ends_on_its_last_candidate_names_none_waiting () =
  with_quota_lane_rests_reset (fun () ->
    let terminal = ref None in
    let (_ : string list), (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~on_lane_terminal_error:(fun lane_terminal -> terminal := Some lane_terminal)
        (function
          | "shared_a.test_model" | "other.test_model" ->
            Error (retryable_network_error "dropped the connection")
          | id -> unexpected_candidate id)
        [ "shared_a.test_model"; "other.test_model" ]
    in
    match !terminal with
    | None -> Alcotest.fail "the walk reported no terminal"
    | Some (terminal : Keeper_lane_walk.lane_terminal_error) ->
      Alcotest.(check (list string)) "no candidate is left waiting" []
        (held_runtime_ids terminal))
;;

(* The turn's outcome follows the candidate the walk called. Before, the walk
   went on to the sibling inside its stated reset, heard the dated refusal
   again, and the turn ended as a rest that waited on the rate-limited
   candidate: 157 of the 157 rested cycles in the 2026-11-21..27 log. The walk
   now ends on the rate limit, and a rate limit is a failure, not a rest
   (RFC-provider-path-rest 6.1, K5). *)
let test_a_walk_that_ends_on_a_rate_limit_is_a_failure_though_a_sibling_waits () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" ->
            Error
              (Agent_core.Error.Api
                 (Agent_core.Retry.RateLimited { retry_after = None; message = "rate limited" }))
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "the candidates inside the stated reset are not called"
      [ "other.test_model" ] attempts;
    match result with
    | Error (Agent_core.Error.Api (Agent_core.Retry.RateLimited _) as error) ->
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          error
      in
      Alcotest.(check bool) "the turn that ends on the rate limit does not rest" true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only
              ~now:(Unix.gettimeofday ()) ~route ~assignment_id:"quota_lane" None))
    | Error error ->
      Alcotest.failf "the walk ended on another error: %s" (Agent_core.Error.to_string error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

let test_an_overflow_outranks_the_failure_a_shortened_walk_ends_on () =
  with_quota_lane_rests_reset (fun () ->
    let attempts, result =
      recorded_walk
        (function
          | "other.test_model" -> Error (context_overflow_error "prompt exceeds context window")
          | "shared_a.test_model" -> Error (shared_account_refusal "shared_a")
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "the walk ends where nothing is left to call"
      [ "other.test_model"; "shared_a.test_model" ] attempts;
    match result with
    | Error error ->
      Alcotest.(check bool) "the overflow represents the lane" true
        (is_provider_context_overflow error)
    | Ok () -> Alcotest.fail "no candidate answered")
;;

(* A failure the walk may not retry in this turn is not K5's: the input is
   handed to the candidates the walk did not reach, though they wait. *)
let test_a_walk_that_cannot_retry_still_hands_its_suffix_to_waiting_candidates () =
  with_quota_lane_rests_reset (fun () ->
    note_shared_reset_ahead ();
    let deferred = ref [] in
    let attempts, (_ : (unit, Agent_core.Error.t) result) =
      recorded_walk
        ~allow_retry:(fun ~runtime_id:_ ~attempt:_ _ -> false)
        ~retry_deferral:(collecting_deferral Keeper_walk_deferral.Restart_cycle deferred)
        (function
          | "other.test_model" ->
            Error (retryable_network_error "other failed after a checkpoint")
          | id -> unexpected_candidate id)
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "only the candidate that can be called is called"
      [ "other.test_model" ] attempts;
    Alcotest.(check (list (list string))) "the candidates not reached receive the input"
      [ [ "shared_a.test_model"; "shared_b.test_model" ] ]
      (List.map Keeper_walk_order.deferred_runtime_ids !deferred))
;;

(* RFC-provider-path-rest §6.1 (K3): a walk whose every candidate is inside
   a provider-stated wait ends without calling any candidate, returns
   [Provider_paths_waiting] dated to the earliest stated release, carries
   every waiting candidate in [held], expires cleanly at [now >= release_at],
   and preserves a direct chat [From_runtime_retry] checkpoint without
   busy-looping when a wider assignment sibling is serving. *)
let test_k3_walk_whose_every_candidate_waits_calls_nothing () =
  let module Keeper_owner = Masc.Keeper_owner in
  let module Semantic = Keeper_semantic_execution in
  let keeper_name = "k3-wait-keeper" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  with_runtime_config (config "quota_lane") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_reset = now +. 300.0 in
      Runtime_candidate_backpressure.note_rate_limit_at
        ~candidate:(quota_lane_candidate "shared_a.test_model")
        ~noted_at:now
        ~retry_after:(Some 900.0);
      Runtime_quota_window.note_exhausted
        ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id "other.test_model"))
        ~resets_at:other_reset;
      let attempts = ref [] in
      let attempt_errors = ref [] in
      let terminal_err = ref None in
      let result =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            attempt_errors := runtime_id :: !attempt_errors)
          ~on_lane_terminal_error:(fun terminal -> terminal_err := Some terminal)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            attempts := runtime_id :: !attempts;
            attempt_without_effect (Ok ()) None)
          [ "shared_a.test_model"; "other.test_model" ]
      in
      Alcotest.(check (list string)) "no provider candidate is called" [] !attempts;
      Alcotest.(check (list string)) "no attempt error is emitted" [] !attempt_errors;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected K3 Provider_paths_waiting error"
      in
      let release_at =
        match Keeper_internal_error.classify_masc_internal_error err with
        | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id; release_at }) ->
          Alcotest.(check string) "earliest waiting candidate is named"
            "other.test_model" runtime_id;
          Alcotest.(check (float 0.01)) "earliest stated release is carried"
            other_reset release_at;
          release_at
        | Some other ->
          Alcotest.failf "expected Provider_paths_waiting, got %s"
            (Keeper_internal_error.kind_of_masc_internal_error other)
        | None ->
          Alcotest.failf "expected typed Provider_paths_waiting, got %s"
            (Agent_core.Error.to_string err)
      in
      (match !terminal_err with
       | Some
           { Keeper_lane_walk.origin_runtime_id
           ; origin_attempt
           ; failure_release_at
           ; last_composed_request
           ; held
           ; checked_waits
           ; lane_error = _
           ; checkpoint_after = _
           } ->
         Alcotest.(check bool) "no checks in an all-held walk" true (checked_waits = []);
         Alcotest.(check string) "terminal origin is earliest candidate"
           "other.test_model" origin_runtime_id;
         Alcotest.(check int) "zero attempts were opened" 0 origin_attempt;
         Alcotest.(check (option (float 0.))) "no failed response deadline"
           None failure_release_at;
         Alcotest.(check bool) "no request was composed" true
           (last_composed_request = Keeper_composed_request.Not_composed);
         Alcotest.(check (list string)) "every waiting candidate is recorded in held"
           [ "shared_a.test_model"; "other.test_model" ]
           (List.map (fun (h : Keeper_runtime_walk_evidence.held) -> h.runtime_id) held)
       | None -> Alcotest.fail "on_lane_terminal_error was not notified");
      (* One_shot_walk follows the same K3 zero-call rule with 0 on_attempt_error. *)
      let oneshot_attempts = ref [] in
      let oneshot_errors = ref [] in
      let oneshot_result =
        Lane_walk_fixture.walk
          ~walk_owner:Keeper_walk_owner.One_shot_walk
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            oneshot_errors := runtime_id :: !oneshot_errors)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id _ ->
            oneshot_attempts := runtime_id :: !oneshot_attempts;
            attempt_without_effect (Ok ()) None)
          [ "shared_a.test_model"; "other.test_model" ]
      in
      Alcotest.(check (list string)) "One_shot_walk calls nothing under K3" [] !oneshot_attempts;
      Alcotest.(check (list string)) "One_shot_walk emits no attempt error under K3" [] !oneshot_errors;
      (match oneshot_result with
       | Error e ->
         (match Keeper_internal_error.classify_masc_internal_error e with
          | Some (Keeper_internal_error.Provider_paths_waiting { runtime_id = "other.test_model"; _ }) -> ()
          | Some other ->
            Alcotest.failf "One_shot_walk expected Provider_paths_waiting, got %s"
              (Keeper_internal_error.kind_of_masc_internal_error other)
          | None ->
            Alcotest.failf "One_shot_walk expected typed Provider_paths_waiting, got %s"
              (Agent_core.Error.to_string e))
       | Ok () -> Alcotest.fail "One_shot_walk must fail with Provider_paths_waiting");
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      Alcotest.(check string) "route kind is wait_for_stated_release"
        "wait_for_stated_release"
        (Keeper_runtime_failure_route.route_kind_label route);
      (* Even though shared_b.test_model is serving in the wider quota_lane,
         K3's Wait_for_stated_release carries its own Stated_walk_wait rest
         while [now < release_at], and expires cleanly at [now >= release_at]. *)
      (match Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"quota_lane" None with
       | Some { Keeper_walk_rest.release_at = r; waiting_on; basis = Keeper_walk_rest.Stated_walk_wait _ } ->
         Alcotest.(check (float 0.01)) "rest release matches K3" release_at r;
         Alcotest.(check string) "rest names earliest candidate" "other.test_model" waiting_on
       | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Observed_path_rest; _ }
       | None -> Alcotest.fail "K3 route must yield Stated_walk_wait provider rest");
      Alcotest.(check bool) "expired Wait_for_stated_release yields no rest" true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route ~assignment_id:"quota_lane" None));
      Alcotest.(check bool) "expired Wait_for_stated_release yields no wait without suffix" true
        (Option.is_none
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route ~assignment_id:"quota_lane" None));
      let narrowed_lane =
        Keeper_walk_order.restore_deferred_runtime_lane
          ~assignment_id:"quota_lane"
          ~failed_runtime_id:"other.test_model"
          ~next_runtime_id:"other.test_model"
          ~later_runtime_ids:[ "shared_a.test_model" ]
          ~failure:err
      in
      (match
         Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now:release_at ~route
           ~assignment_id:"quota_lane" (Some narrowed_lane)
       with
       | Some (Keeper_walk_rest.Dispatch_now { runtime_id }) ->
         Alcotest.(check string) "expired Wait_for_stated_release with suffix dispatches now"
           "other.test_model" runtime_id
       | Some (Keeper_walk_rest.Wait_until _) | None ->
         Alcotest.fail "expired Wait_for_stated_release with suffix must dispatch immediately");
      Alcotest.(check bool) "expired K3 direct retry is Claimable_now" true
        (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start
                 ~now:release_at narrowed_lane with
         | Masc.Keeper_direct_runtime_continuation.For_testing.Claimable_now -> true
         | After_path_rest _ | After_stall_interval _ -> false);
      (* Narrowed-walk direct-chat retry_wait: must hold Keep_retry_wait before
         release_at even while wider sibling shared_b is serving, clear once
         release_at elapses, and rebase immediately on reassignment. *)
      let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
      let checkpoint =
        Keeper_checkpoint_ref.of_persisted
          ~trace_id:(Keeper_id.Trace_id.of_string "k3-narrowed-retry-trace" |> Result.get_ok)
          ~turn_count:1
          ~sha256:(Agent_core_sha256.digest_string "k3 narrowed effects")
        |> Result.get_ok
      in
      let observed =
        Semantic.runtime_retry
          ~not_before:(Some release_at)
          ~checkpoint
          ~assignment_id:"quota_lane"
          ~failed_runtime_id:"other.test_model"
          ~next_runtime_id:"other.test_model"
          ~later_runtime_ids:[ "shared_a.test_model" ]
        |> Result.get_ok
      in
      let retry_wait =
        Masc.Keeper_direct_runtime_continuation.For_testing.retry_wait
          ~keeper_name ~dispatch_snapshot:snapshot ~lane:narrowed_lane
      in
      (match retry_wait ~now:(now +. 10.0) ~observed with
       | Ok Keeper_owner.Keep_retry_wait -> ()
       | Ok (Keeper_owner.Update_retry_wait _) | Error _ ->
         Alcotest.fail "K3 retry_wait must keep deadline before release_at despite serving wider sibling");
      (match retry_wait ~now:release_at ~observed with
       | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait = _ }) ->
         Alcotest.(check (option (float 0.01)))
           "K3 retry_wait becomes claimable once release_at elapses"
           None replacement.not_before
       | Ok Keeper_owner.Keep_retry_wait | Error _ ->
         Alcotest.fail "K3 retry_wait must clear not_before at release_at");
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:snapshot
          ~assignment_id:"quota_lane"
          ~deferred_runtime_lane:None
          ~basis:(Keeper_walk_rest.Stated_walk_wait [])
      in
      Alcotest.(check bool) "Stated_walk_wait ignores serving wider sibling while dispatch unchanged"
        false (interrupt ~now);
      reload_runtime_config (config "other");
      Alcotest.(check bool) "reassignment interrupts Stated_walk_wait immediately"
        true (interrupt ~now);
      (match retry_wait ~now:(now +. 10.0) ~observed with
       | Ok (Keeper_owner.Update_retry_wait { replacement; next_wait = _ }) ->
         Alcotest.(check string) "reassignment rebases K3 retry_wait to new assignment"
           "other" replacement.assignment_id
       | Ok Keeper_owner.Keep_retry_wait | Error _ ->
         Alcotest.fail "reassignment must rebase K3 retry_wait immediately")));
  (* Direct chat retry preservation under K3: From_runtime_retry keeps its
     checkpoint and defers to After_path_rest; From_admitted_input does not. *)
  with_quota_lane_rests_reset (fun () ->
    let now = Unix.gettimeofday () in
    note_shared_reset_ahead ();
    let op_id =
      match Keeper_operation_id.of_string "kmsg-k3-direct-retry" with
      | Ok id -> id
      | Error detail -> failwith detail
    in
    let deferred_retry = ref [] in
    let attempts_retry, _ =
      recorded_walk
        ~retry_deferral:
          (collecting_deferral
             (Keeper_walk_deferral.Resume_operation_checkpoint
                { operation_id = op_id; start = Keeper_walk_deferral.From_runtime_retry })
             deferred_retry)
        unexpected_candidate
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "From_runtime_retry calls nothing under K3" [] attempts_retry;
    (match !deferred_retry with
     | [ lane ] ->
       Alcotest.(check string) "deferred head is earliest waiting candidate"
         "shared_a.test_model" lane.Keeper_walk_order.next_runtime_id;
       Alcotest.(check (list string)) "deferred tail keeps remaining waiting candidates"
         [ "shared_b.test_model" ] lane.Keeper_walk_order.later_runtime_ids;
       (match Masc.Keeper_direct_runtime_continuation.For_testing.retry_start ~now lane with
        | Masc.Keeper_direct_runtime_continuation.For_testing.After_path_rest at ->
          Alcotest.(check bool) "direct retry waits until stated release" true
            (Float.compare at (now +. 250.0) > 0)
        | Claimable_now | After_stall_interval _ ->
          Alcotest.fail "K3 deferred retry must wait for After_path_rest")
     | [] | _ :: _ :: _ ->
       Alcotest.fail "From_runtime_retry must defer exactly once under K3");
    let deferred_admitted = ref [] in
    let restarts = ref 0 in
    let attempts_admitted, _ =
      recorded_walk
        ~retry_deferral:
          (collecting_deferral
             (Keeper_walk_deferral.Resume_operation_checkpoint
                { operation_id = op_id
                ; start =
                    Keeper_walk_deferral.From_admitted_input
                      { on_input_restart = (fun () -> incr restarts; true) }
                })
             deferred_admitted)
        unexpected_candidate
        [ "shared_a.test_model"; "shared_b.test_model" ]
    in
    Alcotest.(check (list string)) "From_admitted_input calls nothing under K3"
      [] attempts_admitted;
    Alcotest.(check int) "From_admitted_input does not defer under K3"
      0 (List.length !deferred_admitted);
    Alcotest.(check int) "From_admitted_input does not restart under K3" 0 !restarts)
;;

(* Issue #58306 + RFC-provider-path-rest §6.1 K3/K4:
   - Provider-stated waits (429 Retry-After, dated usage limit): K3 ends the
     walk with 0 provider calls and sleeps via Serve_wakeup_after_duration
     (Board/schedule wakeups cannot cut the wait short; operator reassignment
     releases it immediately).
   - MASC-bounded undated rests (K4 / RFC-0433, e.g. undated budget exhaustion
     / Payment_refused or undated 429): remain an ordering preference, never a
     silent admission gate on a single-candidate lane — Turn 1 records the
     failure visibly and sleeps until cap ignoring Board/schedule wakes, while
     a multi-candidate lane promotes any healthy fallback ahead of the
     budget-exhausted primary so the exhausted primary is never called first. *)
let test_issue_58306_k3_stated_wait_and_k4_undated_budget_fallback () =
  let keeper_name = "keeper-58306" in
  let config route =
    runtime_toml_quota_lane
    ^ Printf.sprintf "\n[runtime.assignments]\n%S = %S\n" keeper_name route
  in
  (* (a) Single-runtime lane with a provider-stated reset (429 Retry-After or
     dated usage limit): K3 makes 0 provider calls and sleeps via
     Serve_wakeup_after_duration ignoring Board/schedule wakeups. *)
  with_runtime_config (config "other") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
      Runtime_quota_window.note_exhausted
        ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:other_scope
        ~resets_at:(now +. 1800.0);
      let attempts, result = recorded_walk unexpected_candidate [ "other.test_model" ] in
      Alcotest.(check (list string)) "dated usage limit makes 0 provider calls (K3)" [] attempts;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected K3 Provider_paths_waiting"
      in
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      let rest_release_at, rest_basis =
        match Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None with
        | Some { Keeper_walk_rest.release_at; waiting_on; basis = Keeper_walk_rest.Stated_walk_wait _ } ->
          Alcotest.(check string) "K3 rest names waiting runtime" "other.test_model" waiting_on;
          Alcotest.(check (float 0.5)) "K3 rest matches stated reset" (now +. 1800.0) release_at;
          release_at, Keeper_walk_rest.Stated_walk_wait []
        | Some { Keeper_walk_rest.basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Observed_path_rest; _ } | None ->
          Alcotest.fail "K3 route must produce Stated_walk_wait rest"
      in
      let interrupt =
        Masc.Keeper_heartbeat_loop.For_testing.provider_wait_interrupt
          ~keeper_name
          ~dispatch_snapshot:(Runtime.keeper_dispatch_snapshot ~keeper_name)
          ~assignment_id:"other"
          ~deferred_runtime_lane:None
          ~basis:rest_basis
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
                  (fun () ->
                    ignore (Eio.Promise.try_resolve enter_sleep ());
                    Float.max 1.0 (rest_release_at -. Unix.gettimeofday ()))
              in
              Alcotest.(check bool) "operator reassignment releases stated wait" true
                (match outcome with Signal.Woken -> true | Signal.Stopped | Signal.Timeout -> false))
            (fun () ->
              Eio.Promise.await sleeping;
              Alcotest.(check bool) "Board/schedule wake alone does not cut K3 rest short" true
                (Masc.Keeper_wake_flag.get wakeup);
              reload_runtime_config (config "shared_a"))))));
  (* (b) K4 preservation on single-candidate lane with undated budget
     exhaustion: the walk does not silently exclude it;
     the refusal stays visible and next_dispatch_after_failure waits until cap. *)
  with_runtime_config (config "other") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      let other_scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
      Runtime_quota_window.note_observed_exhausted
        ~source:Runtime_quota_window.Payment_refused
        ~scope:other_scope;
      let payment_err =
        Agent_core.Error.Api
          (Agent_core.Retry.PaymentRequired
              { status = 402; retry_after = None; message = "billing_api_budget_exhausted" })
      in
      let attempts, result =
        recorded_walk
          (function
            | "other.test_model" -> Error payment_err
            | id -> unexpected_candidate id)
          [ "other.test_model" ]
      in
      Alcotest.(check (list string)) "K4: undated exhaustion does not silently exclude only candidate"
        [ "other.test_model" ] attempts;
      let err =
        match result with
        | Error err -> err
        | Ok () -> Alcotest.fail "expected PaymentRequired error"
      in
      let route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          err
      in
      Alcotest.(check bool) "undated PaymentRequired is a visible failure, not silent rest (#31958)"
        true
        (Option.is_none
           (Keeper_walk_rest.provider_rest_of_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None));
      match Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route ~assignment_id:"other" None with
      | Some (Keeper_walk_rest.Wait_until { release_at; waiting_on = _; basis = Keeper_walk_rest.Observed_path_rest }) ->
        Alcotest.(check bool) "after refusal, heartbeat sleeps until fallback cap" true
          (Float.compare release_at (now +. 59.0) > 0)
      | Some (Keeper_walk_rest.Wait_until { basis = Keeper_walk_rest.Failure_response | Keeper_walk_rest.Retry_floor _ | Keeper_walk_rest.Stated_walk_wait _; _ })
      | Some (Keeper_walk_rest.Dispatch_now _) | None ->
        Alcotest.fail "undated PaymentRequired must schedule Observed_path_rest wait"));
  (* (c) Multi-candidate lane: budget-exhausted primary skips straight to
     healthy fallback without hitting the exhausted primary first. *)
  with_runtime_config (config "quota_lane") (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let now = Unix.gettimeofday () in
      Runtime_quota_window.note_observed_exhausted
        ~source:Runtime_quota_window.Payment_refused
        ~scope:(shared_quota_scope ());
      let walk_order =
        match
          Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only
            ~walk:(Keeper_walk_owner.Fresh_walk_by test_recorder) ~now "quota_lane"
        with
        | Ok walk -> walk.Keeper_walk_order.order
        | Error _ -> Alcotest.fail "quota_lane must resolve"
      in
      Alcotest.(check (list string)) "healthy fallback is promoted ahead of budget-exhausted primary"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        walk_order;
      let attempts, result =
        recorded_walk
          (function
            | "other.test_model" -> Ok ()
            | id -> unexpected_candidate id)
          walk_order
      in
      Alcotest.(check (list string)) "exhausted primary is never called when fallback serves"
        [ "other.test_model" ] attempts;
      Alcotest.(check bool) "fallback turn completes" true (Result.is_ok result)))
;;

(* The account slot waits its turn when the walk has nowhere else to go, and
   gives up at once when it has. A sibling inside a stated wait is nowhere to
   go. *)
let test_a_waiting_candidate_is_not_a_remaining_candidate () =
  with_quota_lane_rests_reset (fun () ->
    let seen_by_the_head () =
      let observed = ref [] in
      let (_ : (unit, Agent_core.Error.t) result) =
        Lane_walk_fixture.walk
          ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
          ~runtime_id:"quota_lane"
          ~runtime_id_of:Fun.id
          ~on_attempt_context:(fun ~has_remaining_candidates ->
            observed := has_remaining_candidates :: !observed)
          ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
          ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ -> attempt_without_effect (Ok ()) None)
          [ "other.test_model"; "shared_a.test_model" ]
      in
      List.rev !observed
    in
    Alcotest.(check (list bool)) "a sibling the walk can go on to is a remaining candidate"
      [ true ] (seen_by_the_head ());
    note_shared_reset_ahead ();
    Alcotest.(check (list bool)) "a sibling inside its stated wait is not"
      [ false ] (seen_by_the_head ()))
;;

let test_the_alternative_starts_resting_while_the_first_account_is_full () =
  with_quota_lane_rests_reset (fun () ->
    let eligibility = ref [] in
    let result =
      Lane_walk_fixture.walk ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane" ~runtime_id_of:Fun.id
        ~on_attempt_context:(fun ~has_remaining_candidates ->
          eligibility := has_remaining_candidates :: !eligibility)
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~run_attempt:(fun ~idx ~runtime_id _ ->
          match idx, runtime_id with
          | 0, "other.test_model" ->
            note_shared_reset_ahead ();
            attempt_rejected_before_dispatch
              (Keeper_provider_refusal.core_error
                 (Keeper_provider_refusal.Account_busy { provider = "other"; account_id = "other" }))
          | 1, "other.test_model" -> attempt_without_effect (Ok ()) None
          | _ -> Alcotest.fail "called a resting account or repeated a refusal")
        [ "other.test_model"; "shared_a.test_model" ]
    in
    Alcotest.(check (list bool)) "only the first call could pass" [true; false] (List.rev !eligibility);
    Alcotest.(check bool) "the original account served the turn" true (Result.is_ok result))
;;

let suites =
  [ ( "rests and resets"
    , [ Alcotest.test_case "a rate limit without a stated wait never excludes and success clears"
            `Quick test_rate_limit_order_never_excludes_and_success_clears
      ; Alcotest.test_case "a newly resting alternative leaves the original account eligible"
            `Quick test_the_alternative_starts_resting_while_the_first_account_is_full
      ; Alcotest.test_case "a walk leaves a candidate uncalled before its stated reset" `Quick
            test_a_walk_leaves_a_candidate_uncalled_before_its_stated_reset
      ; Alcotest.test_case "a walk calls a candidate once its stated reset has passed" `Quick
            test_a_walk_calls_a_candidate_once_its_stated_reset_has_passed
      ; Alcotest.test_case "a walk leaves a candidate uncalled inside its stated Retry-After"
            `Quick test_a_walk_leaves_a_candidate_uncalled_inside_its_stated_retry_after
      ; Alcotest.test_case "a walk ends on the last candidate it can call" `Quick
            test_a_walk_ends_on_the_last_candidate_it_can_call
      ; Alcotest.test_case "a walk that ends with candidates waiting names them and their times"
            `Quick test_a_walk_that_ends_with_candidates_waiting_names_them_and_their_times
      ; Alcotest.test_case "a walk that ends on its last candidate names none waiting" `Quick
            test_a_walk_that_ends_on_its_last_candidate_names_none_waiting
      ; Alcotest.test_case "a walk that ends on a rate limit is a failure though a sibling waits"
            `Quick test_a_walk_that_ends_on_a_rate_limit_is_a_failure_though_a_sibling_waits
      ; Alcotest.test_case "an overflow outranks the failure a shortened walk ends on" `Quick
            test_an_overflow_outranks_the_failure_a_shortened_walk_ends_on
      ; Alcotest.test_case "a walk that cannot retry still hands its suffix to waiting candidates"
            `Quick test_a_walk_that_cannot_retry_still_hands_its_suffix_to_waiting_candidates
      ; Alcotest.test_case "a walk whose every candidate waits calls nothing (K3)" `Quick
            test_k3_walk_whose_every_candidate_waits_calls_nothing
      ; Alcotest.test_case "a wait during a probe preserves the earliest checkpoint retry" `Quick
            test_wait_during_probe_resumes_on_the_first_available_path
      ; Alcotest.test_case "an undated 402 alone cannot schedule a probe retry" `Quick
            (test_probe_retry_after ~refusal:payment_error ~expect_wait:false)
      ; Alcotest.test_case "a reset learned during an undated 402 probe keeps the checkpoint"
            `Quick (test_probe_concurrent_release ~refusal:payment_error)
      ; Alcotest.test_case "a reset learned during an unexplained refusal keeps the checkpoint"
            `Quick (test_probe_concurrent_release ~refusal:refused_without_reason_error)
      ; Alcotest.test_case "an unexplained refusal alone cannot schedule a probe retry"
            `Quick (test_probe_retry_after ~refusal:refused_without_reason_error ~expect_wait:false)
      ; Alcotest.test_case "a probe or count with a dated 402 preserves the pending checkpoint" `Quick
            (test_probe_retry_after ~also_count:true ~expect_wait:true ~refusal:(Agent_core.Error.Api
               (Agent_core.Retry.PaymentRequired
                  { status = 402; retry_after = Some 60.; message = "payment" })))
      ; Alcotest.test_case "a probe or count with a dated 429 preserves the pending checkpoint" `Quick
            (test_probe_retry_after ~also_count:true ~expect_wait:true ~refusal:(Agent_core.Error.Api
               (Agent_core.Retry.RateLimited { retry_after = Some 60.; message = "limit" })))
      ; Alcotest.test_case "a dated preflight refusal keeps an unsent retry" `Quick
            test_preflight_limit_keeps_runtime_retry
      ; Alcotest.test_case "a preflight wait cannot erase a sent turn" `Quick
            test_wait_after_dispatch
      ; Alcotest.test_case "a count or connection stall retains its recovery across a wait" `Quick
            test_connection_failure_then_check
      ; Alcotest.test_case "a probe wait can elapse while its failure is reported" `Quick
            test_probe_wait_expires_while_reporting
      ; Alcotest.test_case "client admission preserves an earlier scope probe wait" `Quick
            test_client_refusal_after_dated_probe
      ; Alcotest.test_case "an unsent final candidate keeps earlier and waiting-rest waits" `Quick
            test_unsent_final_candidate_keeps_earlier_and_waiting_rest_waits
      ; Alcotest.test_case "K3 stated wait and K4 undated budget fallback (#58306)" `Quick
            test_issue_58306_k3_stated_wait_and_k4_undated_budget_fallback
      ; Alcotest.test_case "a waiting candidate is not a remaining candidate" `Quick
            test_a_waiting_candidate_is_not_a_remaining_candidate
      ; Alcotest.test_case "a result keeps its time across manifest I/O" `Quick
            test_result_time_precedes_manifest_io
      ; Alcotest.test_case "a stated reset wins a tied local floor" `Quick
            test_provider_reset_tied_with_a_local_floor
      ; Alcotest.test_case "short provider wait keeps a later throttle" `Quick
            test_short_provider_wait_does_not_hide_a_later_throttle
      ; Alcotest.test_case "provider resets outlive the fallback cap" `Quick
            test_provider_resets_outlive_the_fallback_cap
      ; Alcotest.test_case "a release basis reads back from its own spelling" `Quick
            test_a_release_basis_reads_back_from_its_own_spelling
      ; Alcotest.test_case "the list row says serving when no path rests" `Quick
            test_the_list_row_says_serving_when_no_path_rests
      ; Alcotest.test_case "the list row says resting when every path is out of quota" `Quick
            test_the_list_row_says_resting_when_every_path_is_out_of_quota
      ; Alcotest.test_case "an undated quota row does not move between reads" `Quick
            test_an_undated_quota_row_does_not_move_between_reads
      ; Alcotest.test_case "a failure without a suffix waits until a fresh walk head serves"
            `Quick test_a_failure_without_a_suffix_waits_until_a_fresh_walk_head_serves
      ; Alcotest.test_case "a fenced failure waits for the rest its attempt recorded" `Quick
            test_a_fenced_failure_waits_for_the_rest_its_attempt_recorded
      ; Alcotest.test_case "a short hint can expire before the retry minimum" `Quick
            test_retry_floor_distinguishes_expiry_from_recovery
      ] )
  ]
