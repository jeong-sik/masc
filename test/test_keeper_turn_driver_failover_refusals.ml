open Test_keeper_turn_driver_failover_fixture

module Keeper_walk_owner = Masc.Keeper_walk_owner
module Keeper_walk_order = Masc.Keeper_walk_order
module Keeper_walk_rest = Masc.Keeper_walk_rest
module Keeper_lane_walk = Masc.Keeper_lane_walk
module Keeper_turn_driver = Masc.Keeper_turn_driver

let failed_attempt_of runtime_id =
  match observed_candidate runtime_id with
  | Some
      { Runtime_candidate_backpressure.failed_attempt =
          Some (Runtime_candidate_backpressure.Failed_attempt { failure; noted_at = _; recorded_by = _ })
      ; rate_limit = _
      } -> Some failure
  | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ } | None -> None
;;

let attempt_failure : Runtime_candidate_backpressure.attempt_failure option Alcotest.testable =
  Alcotest.testable
    (fun fmt failure ->
       Format.pp_print_string fmt
         (match failure with
          | None -> "none"
          | Some Runtime_candidate_backpressure.Server_error -> "server_error"
          | Some Runtime_candidate_backpressure.Provider_capacity -> "provider_capacity"
          | Some Runtime_candidate_backpressure.Network_transient -> "network_transient"
          | Some Runtime_candidate_backpressure.Provider_timeout -> "provider_timeout"))
    ( = )
;;

(* A timeout, a server error and a network failure leave the
   same kind of evidence a 429 does, carry no time and make no dispatch wait,
   and an answer from that candidate clears it. Before, the driver recorded
   only 429, 402 and HardQuota, and the next turn led with the dead head. *)
let test_failed_attempts_demote_until_the_candidate_answers () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let ids = ["shared_a.test_model"; "shared_b.test_model"; "other.test_model"] in
      let result =
        walk_once
          (function
            | "shared_a.test_model" ->
              Error (Agent_core.Error.Api
                (Agent_core.Retry.Timeout { message = "no first token"; phase = None }))
            | "shared_b.test_model" ->
              Error (Agent_core.Error.Api
                (Agent_core.Retry.ServerError { status = 503; message = "unavailable" }))
            | "other.test_model" -> Ok ()
            | other -> Alcotest.failf "unexpected candidate %s" other)
          ids
      in
      (match result with
       | Ok () -> ()
       | Error error -> Alcotest.failf "fallback failed: %s" (Agent_core.Error.to_string error));
      Alcotest.check attempt_failure "a timeout is evidence"
        (Some Runtime_candidate_backpressure.Provider_timeout) (failed_attempt_of "shared_a.test_model");
      Alcotest.check attempt_failure "a server error is evidence"
        (Some Runtime_candidate_backpressure.Server_error) (failed_attempt_of "shared_b.test_model");
      Alcotest.check attempt_failure "the candidate that answered holds none"
        None (failed_attempt_of "other.test_model");
      Alcotest.(check (list string)) "the next walk leads with the candidate that answered"
        ["other.test_model"; "shared_a.test_model"; "shared_b.test_model"]
        (backpressure_order ids);
      let now = Unix.gettimeofday () in
      List.iter
        (fun id ->
           match Keeper_walk_rest.path_rest ~now id with
           | Keeper_walk_rest.Path_serving -> ()
           | Keeper_walk_rest.Path_resting _ -> Alcotest.failf "%s: a failed attempt made the path rest" id)
        ["shared_a.test_model"; "shared_b.test_model"];
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (function
            | "shared_a.test_model" -> Ok ()
            | other -> Alcotest.failf "unexpected candidate %s" other)
          ["shared_a.test_model"]
      in
      Alcotest.check attempt_failure "an answer clears the timeout"
        None (failed_attempt_of "shared_a.test_model");
      Alcotest.(check (list string)) "the answered candidate returns to its declared place"
        ["shared_a.test_model"; "other.test_model"; "shared_b.test_model"]
        (backpressure_order ids)))
;;

(* #38061: a head that answers HTTP 529 every turn is a provider out of
   capacity, the same fact a 503 is. The turn walks on to the next candidate,
   the head leaves failed-attempt evidence, and the next walk starts from the
   candidate that answered. Before, the route called a 529 MASC's own
   capacity: no evidence was kept and every turn led with the same head. *)
let test_a_529_head_is_demoted_and_the_walk_moves_on () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let head = "shared_a.test_model" and next = "shared_b.test_model" in
      let ids = [ head; next; "other.test_model" ] in
      let attempts = ref [] in
      let result =
        walk_once
          (fun runtime_id ->
             attempts := runtime_id :: !attempts;
             if String.equal runtime_id head
             then Error (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" }))
             else Ok ())
          ids
      in
      (match result with
       | Ok () -> ()
       | Error error -> Alcotest.failf "the walk did not move on: %s" (Agent_core.Error.to_string error));
      Alcotest.(check (list string)) "the turn walks from the 529 head to the next candidate"
        [ head; next ] (List.rev !attempts);
      Alcotest.check attempt_failure "the 529 head keeps failed-attempt evidence"
        (Some Runtime_candidate_backpressure.Provider_capacity) (failed_attempt_of head);
      Alcotest.(check (list string)) "the next walk leads with the candidate that answered"
        [ next; "other.test_model"; head ]
        (backpressure_order ids);
      let now = Unix.gettimeofday () in
      (match Keeper_walk_rest.path_rest ~now head with
       | Keeper_walk_rest.Path_serving -> ()
       | Keeper_walk_rest.Path_resting _ -> Alcotest.fail "a 529 made the path rest instead of demoting it");
      let overloaded_route =
        Keeper_runtime_failure_route.route_of_error
          ~boundary:Keeper_runtime_failure_route.Agent_core_execution
          (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" }))
      in
      Alcotest.(check string) "a 529 on the last candidate keeps the cadence, not a capacity wait"
        "no provider wait"
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:overloaded_route
              ~assignment_id:"quota_lane" None))))
;;

(* An attributed empty completion is still an answer from the candidate. It
   must clear stale failure and undated-quota evidence even though the turn
   itself remains an error because it produced no usable assistant content. *)
let test_an_empty_completion_clears_stale_unavailability_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:runtime.candidate_backpressure
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.candidate_backpressure ~retry_after:None;
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
      let error =
        Agent_core.Error.Provider
          (Llm_provider.Error.EmptyCompletion
             { provider = "openrouter"
             ; stop_reason = Llm_provider.Types.MaxTokens
             ; detail = "empty assistant turn"
             })
      in
      let result = walk_once (fun _ -> Error error) [ id ] in
      (match result with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "an empty completion unexpectedly succeeded");
      Alcotest.(check bool) "the stale candidate evidence is cleared" true
        (Option.is_none (observed_candidate id));
      Alcotest.(check bool) "the undated quota observation is cleared" false
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()))))
;;

(* A credential denial (401) rotates to the next candidate
   within the turn and leaves no evidence. The next turn tries the head first,
   so a head whose credential works again answers without waiting for a
   restart. A 403 refuses the account instead; the test after this one covers
   it. *)
let test_access_refusal_rotates_this_turn_and_the_next_turn_tries_the_head () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let refused = "shared_a.test_model" and fallback = "shared_b.test_model" in
      let ids = [ refused; fallback ] in
      (* 401 is AuthError, which routes to [Auth_failed]. *)
      List.iter
        (fun code ->
           reset_quota_lane_rests ();
           let label what = Printf.sprintf "HTTP %d: %s" code what in
           let attempts = ref [] in
           let access_refusal =
             Agent_core.Provider_failure_attribution.core_error_of_http_error
               ~provider:"candidate-access-fixture"
               (Llm_provider.Http_error.HttpError
                  { code
                  ; body = Llm_provider.Http_error.Received "arbitrary provider denial"
                  ; retry_after_header = None
                  })
           in
           let head_refuses = ref true in
           let turn () =
             walk_once
               (fun runtime_id ->
                  attempts := runtime_id :: !attempts;
                  if String.equal runtime_id refused && !head_refuses
                  then Error access_refusal
                  else Ok ())
               ids
           in
           (match turn () with
            | Ok () -> ()
            | Error error ->
              Alcotest.failf "%s" (label ("access fallback failed: " ^ Agent_core.Error.to_string error)));
           Alcotest.(check (list string)) (label "the refused turn rotates within the declared lane")
             ids (List.rev !attempts);
           Alcotest.(check bool) (label "the refusal leaves no candidate evidence") true
             (Option.is_none (observed_candidate refused));
           Alcotest.(check (list string)) (label "the next turn keeps the declared order")
             ids (backpressure_order ids);
           attempts := [];
           head_refuses := false;
           (match turn () with
            | Ok () -> ()
            | Error error ->
              Alcotest.failf "%s" (label ("restored head failed: " ^ Agent_core.Error.to_string error)));
           Alcotest.(check (list string)) (label "the next turn tries the head first and it answers")
             [ refused ] (List.rev !attempts))
        [ 401 ]))
;;

(* Kimi For Coding answers a spent 5-hour window with this 403, captured from
   api.kimi.com/coding/v1 on 2026-09-25. [type] is the only machine-readable
   field and the same value also answers a client the plan does not admit, so
   nothing here reads it; the status is the fact. *)
let kimi_usage_limit_403_body =
  {|{"error":{"message":"You've reached your 5-hour usage limit. Your quota will reset when the current 5-hour window ends. To continue now, purchase extra usage or upgrade your plan: https://www.kimi.com/membership/subscription?tab=quota","type":"access_terminated_error"}}|}
;;

(* The [other] account of [runtime_toml_quota_lane] with a Kimi usage
   endpoint declared. The fetch is injected, so no request leaves the test. *)
let runtime_toml_quota_lane_with_usage_read =
  runtime_toml_quota_lane
  ^ {|
[providers.other.usage-read]
shape = "kimi-coding-usages"
url = "https://127.0.0.1/coding/v1/usages"
|}
;;

let rfc3339_of_epoch seconds =
  let tm = Unix.gmtime seconds in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (tm.Unix.tm_year + 1900)
    (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec
;;

(* The shape GET /coding/v1/usages answered on 2026-09-25 while the 5-hour
   window was spent (the plan-period counts and the reset are the test's).
   [usages.limit_5h.used_ratio] is 0 there as well, as it was live
   (MoonshotAI/kimi-code#3951); nothing reads it. *)
let kimi_usages_body ~five_hour_used ~five_hour_reset =
  Printf.sprintf
    {|{"usage":{"limit":"100","used":"66","remaining":"34","resetTime":"2099-09-30T10:10:16.485718Z"},"limits":[{"window":{"duration":300,"timeUnit":"TIME_UNIT_MINUTE"},"detail":{"limit":"100","used":"%d","remaining":"%d","resetTime":"%s"}}],"usages":{"limit_5h":{"used_ratio":0,"reset_time":"%s"},"limit_7d":{"used_ratio":0,"reset_time":"2099-09-30T10:10:15Z"}}}|}
    five_hour_used (100 - five_hour_used) five_hour_reset five_hour_reset
;;

let kimi_account_refusal () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"kimi_coding"
    (Llm_provider.Http_error.HttpError
       { code = 403
       ; body = Llm_provider.Http_error.Received kimi_usage_limit_403_body
       ; retry_after_header = None
       })
;;

module Usage_read = Runtime_provider_usage_read

(* The production read ([read_runtime_after_account_refusal]) with only the
   GET replaced, asked as the walk asks it: only for a runtime whose provider
   declares a usage read. *)
let read_usage_with ~fetch runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> Alcotest.failf "no runtime %s" runtime_id
  | Some runtime ->
    (match Usage_read.http_read_of_runtime runtime with
     | None -> ()
     | Some http ->
       let (_ : Usage_read.account_refusal_outcome) =
         Usage_read.read_runtime_after_account_refusal ~fetch runtime http
       in
       ())
;;

let outcome_label : Usage_read.account_refusal_outcome -> string = function
  | Read (Spent_until _) -> "read: spent until"
  | Read Spent_without_reset -> "read: spent without reset"
  | Read No_window_spent -> "read: no window spent"
  | Read_failed _ -> "read failed"
  | Read_raised name -> "raised " ^ name
  | Skipped Scope_rest_dated -> "skipped: scope rest already dated"
  | Skipped Scope_read_found_no_reset -> "skipped: a read found no reset"
  | Skipped Running_read_rested_nothing -> "skipped: the running read rested nothing"
  | Skipped No_net_or_clock -> "skipped: no net or clock"
;;

(* 2026-09-25: after a restart the lane heads rested on their quota and Kimi,
   declared last, was the one candidate with no mark, so every walk led with
   it and failed 17 of 17 times. The 403 alone rests nothing; the usage read
   it triggers decides. *)
let with_refusal_lane ~toml f =
  with_env "OTHER_QUOTA_TEST_KEY" "fixture-kimi-key" (fun () ->
    with_runtime_config toml (fun () ->
      Fun.protect ~finally:reset_quota_lane_rests (fun () ->
        reset_quota_lane_rests ();
        f ())))
;;

let refused_walk_case ~toml ~usages_body ~refusal check =
  with_refusal_lane ~toml (fun () ->
    let head = "shared_a.test_model"
    and sibling = "shared_b.test_model"
    and refused = "other.test_model" in
    let lane = [ head; sibling; refused ] in
    Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head));
    Alcotest.(check (list string)) "the unmarked last candidate leads while the heads rest"
      [ refused; head; sibling ] (backpressure_order lane);
    let fetched = ref [] in
    let fetch ~api_key:_ url =
      fetched := url :: !fetched;
      Ok usages_body
    in
    (match
       walk_once
         ~read_usage_after_account_refusal:(read_usage_with ~fetch)
         (fun _ -> Error refusal)
         [ refused ]
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the refused candidate unexpectedly answered");
    check
      ~fetched:(List.rev !fetched)
      ~refused
      ~refused_scope:(Option.get (Runtime.quota_scope_of_runtime_id refused))
      ~order:(backpressure_order lane)
      ~lane)
;;

let account_refusal_case ~toml ~usages_body check =
  let account_refusal = kimi_account_refusal () in
  (match account_refusal with
   | Agent_core.Error.Api (Llm_provider.Retry.AuthorizationError _) -> ()
   | other ->
     Alcotest.failf "the 403 is not an authorization error: %s"
       (Agent_core.Error.to_string other));
  refused_walk_case ~toml ~usages_body ~refusal:account_refusal
    (fun ~fetched ~refused ~refused_scope ~order ~lane ->
      Alcotest.check attempt_failure "a 403 is never a failed attempt" None
        (failed_attempt_of refused);
      check ~fetched ~refused_scope ~order ~lane)
;;

let test_a_403_with_a_spent_window_rests_until_its_reset () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  account_refusal_case
    ~toml:runtime_toml_quota_lane_with_usage_read
    ~usages_body:
      (kimi_usages_body ~five_hour_used:100 ~five_hour_reset:(rfc3339_of_epoch resets_at))
    (fun ~fetched ~refused_scope ~order ~lane ->
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/coding/v1/usages" ] fetched;
      Alcotest.(check (option (float 0.0))) "the scope rests until the spent window resets"
        (Some resets_at)
        (Runtime_quota_window.active_until ~scope:refused_scope ~now:(Unix.gettimeofday ()));
      Alcotest.(check (list string)) "the refused account rests with the heads in declared order"
        lane order)
;;

let test_a_403_with_spent_window_promotes_before_report_and_deferral () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  with_refusal_lane ~toml:runtime_toml_quota_lane_with_usage_read (fun () ->
    let refused = "other.test_model" in
    let usages_body =
      kimi_usages_body ~five_hour_used:100 ~five_hour_reset:(rfc3339_of_epoch resets_at)
    in
    let fetch ~api_key:_ _url = Ok usages_body in
    let reported = ref None and release = ref None in
    let deferred = ref false in
    let result =
      Keeper_turn_driver.For_testing.attempt_runtime_candidates
        ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn test_fleet_turn)
        ~runtime_id:"quota_lane"
        ~runtime_id_of:Fun.id
        ~emit_runtime_manifest:(fun ?status:_ ?decision:_ _ -> ())
        ~quota_scope_of:Runtime.quota_scope_of_runtime_id
        ~read_usage_after_account_refusal:(read_usage_with ~fetch)
        ~on_lane_terminal_error:(fun t -> release := t.failure_release_at)
        ~on_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ err ->
          reported := Some err)
        ~tool_results_saved:(fun () -> true)
        ~retry_deferral:
          { Keeper_lane_walk.continuation = resume_chat_operation
          ; on_deferred = (fun _ -> deferred := true)
          }
        ~run_attempt:(fun ~idx:_ ~runtime_id:_ _ ->
          attempt_without_effect (Error (kimi_account_refusal ())) None)
        [ refused ]
    in
    Alcotest.(check (option (float 0.))) "the original usage-read reset" (Some resets_at) !release;
    (match !reported with
     | Some (Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = Some wait; _ }))
       when wait > 0.0 -> ()
     | Some other ->
       Alcotest.failf "expected on_attempt_error to observe promoted HardQuota, got %s"
         (Agent_core.Error.to_string other)
     | None -> Alcotest.fail "on_attempt_error was not invoked");
    Alcotest.(check bool)
      "promoted HardQuota route admits same-path deferral after saved tool results"
      true !deferred;
    (match result with
     | Error (Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = Some _; _ })) ->
       ()
     | Error other ->
       Alcotest.failf "expected promoted HardQuota terminal error, got %s"
         (Agent_core.Error.to_string other)
     | Ok () -> Alcotest.fail "unexpected Ok"))
;;

let test_a_403_with_headroom_rests_nothing () =
  account_refusal_case
    ~toml:runtime_toml_quota_lane_with_usage_read
    ~usages_body:
      (kimi_usages_body ~five_hour_used:20 ~five_hour_reset:"2099-09-24T15:10:16Z")
    (fun ~fetched ~refused_scope ~order ~lane ->
      Alcotest.(check int) "the usage endpoint is read" 1 (List.length fetched);
      Alcotest.(check bool) "a refusal with headroom is not a spent quota" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now:(Unix.gettimeofday ()));
      Alcotest.(check (list string)) "the order is what it was before the 403"
        (match lane with
         | [ head; sibling; refused ] -> [ refused; head; sibling ]
         | _ -> lane)
        order)
;;

let test_a_403_without_usage_read_rests_nothing () =
  account_refusal_case
    ~toml:runtime_toml_quota_lane
    ~usages_body:(kimi_usages_body ~five_hour_used:100 ~five_hour_reset:"2099-09-24T15:10:16Z")
    (fun ~fetched ~refused_scope ~order:_ ~lane:_ ->
      Alcotest.(check (list string)) "nothing is read without usage-read" [] fetched;
      Alcotest.(check bool) "the status alone rests nothing" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now:(Unix.gettimeofday ())))
;;

(* Ollama Cloud answered a spent session window with this 429 on 2026-10-05
   and 10-06 (the account name and the request ref are the test's). It states
   no wait: no [Retry-After] header and no [retry_after] in the body. *)
let ollama_session_limit_429_body =
  {|{"error":{"message":"you (fixture) have reached your session usage limit, add usage credits: https://ollama.com/settings","type":"api_error","code":null}}|}
;;

let ollama_rate_limit ?retry_after_header () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"ollama_cloud"
    (Llm_provider.Http_error.HttpError
       { code = 429
       ; body = Llm_provider.Http_error.Received ollama_session_limit_429_body
       ; retry_after_header
       })
;;

let runtime_toml_quota_lane_with_ollama_balance =
  runtime_toml_quota_lane
  ^ {|
[providers.other.usage-read]
shape = "ollama-balance"
url = "https://127.0.0.1/api/balance"
|}
;;

(* The legacy-plan shape GET /api/balance answers; the percentages and the
   resets are the test's. *)
let ollama_balance_body ~session_remaining ~session_reset =
  Printf.sprintf
    {|{"included":{"session":{"remaining_percent":%s,"resets_at":"%s"},"weekly":{"remaining_percent":40.5,"resets_at":"2099-10-12T00:00:00Z"}},"purchased":{"balance_usd":0}}|}
    session_remaining session_reset
;;

let rate_limit_case ?retry_after_header ~usages_body check =
  let refusal = ollama_rate_limit ?retry_after_header () in
  (match refusal with
   | Agent_core.Error.Api (Llm_provider.Retry.RateLimited _) -> ()
   | other ->
     Alcotest.failf "the 429 is not a rate limit: %s" (Agent_core.Error.to_string other));
  refused_walk_case
    ~toml:runtime_toml_quota_lane_with_ollama_balance
    ~usages_body
    ~refusal
    (fun ~fetched ~refused ~refused_scope ~order:_ ~lane:_ ->
      check ~fetched ~refused ~refused_scope ~now:(Unix.gettimeofday ()))
;;

(* 2026-10-05 and 10-06: after the session window ran out, every keeper on
   the lane called Ollama again about once a minute, because a 429 that
   states no wait rests a path only the throttle floor. *)
let test_a_429_without_a_wait_and_a_spent_window_rests_until_its_reset () =
  let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
  rate_limit_case
    ~usages_body:
      (ollama_balance_body ~session_remaining:"0" ~session_reset:(rfc3339_of_epoch resets_at))
    (fun ~fetched ~refused ~refused_scope ~now ->
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/api/balance" ] fetched;
      Alcotest.(check (option (float 0.0))) "the scope rests until the spent window resets"
        (Some resets_at)
        (Runtime_quota_window.active_until ~scope:refused_scope ~now);
      match Keeper_walk_rest.path_rest ~now refused with
      | Keeper_walk_rest.Path_resting { release_at; release_basis } ->
        Alcotest.(check (float 0.0)) "the path rests until the reset, not the throttle floor"
          resets_at release_at;
        Alcotest.(check bool) "the reset the read found is the provider's" true
          (match release_basis with
           | Keeper_walk_rest.Stated_by_provider -> true
           | Keeper_walk_rest.Bounded_by_masc -> false)
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "the refused path serves again")
;;

let test_a_429_without_a_wait_and_headroom_rests_only_the_floor () =
  rate_limit_case
    ~usages_body:
      (ollama_balance_body ~session_remaining:"31.5" ~session_reset:"2099-10-07T08:00:00Z")
    (fun ~fetched ~refused ~refused_scope ~now ->
      Alcotest.(check int) "the usage endpoint is read" 1 (List.length fetched);
      Alcotest.(check bool) "a throttle with headroom is not a spent quota" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now);
      match Keeper_walk_rest.path_rest ~now refused with
      | Keeper_walk_rest.Path_resting { release_at; release_basis = _ } ->
        Alcotest.(check bool) "the path rests the throttle floor" true
          (Float.compare
             release_at
             (now +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_floor_sec)
           <= 0)
      | Keeper_walk_rest.Path_serving -> Alcotest.fail "a throttled path serves at once")
;;

(* Who set a path's release is read from the rest that ends last, because
   that end is the release. A 429 that states a wait past the fallback cap
   outlasts a quota observation, so the provider set the release; a shorter
   stated wait is outlasted by the cap, so MASC bounded it. *)
let test_the_rest_that_ends_last_names_who_set_the_release () =
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  let basis_name = function
    | Keeper_walk_rest.Stated_by_provider -> "stated_by_provider"
    | Keeper_walk_rest.Bounded_by_masc -> "bounded_by_masc"
  in
  List.iter
    (fun (stated_sec, expected, label) ->
       with_runtime_config runtime_toml_quota_lane (fun () ->
         reset_quota_lane_rests ();
         Fun.protect ~finally:reset_quota_lane_rests (fun () ->
           let id = "shared_a.test_model" in
           let runtime = Option.get (Runtime.get_runtime_by_id id) in
           Runtime_candidate_backpressure.note_rate_limit
             ~candidate:runtime.candidate_backpressure ~retry_after:(Some stated_sec);
           Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
             ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id));
           match Keeper_walk_rest.path_rest ~now:(Unix.gettimeofday ()) id with
           | Keeper_walk_rest.Path_resting { release_basis; release_at = _ } ->
             Alcotest.(check string) label (basis_name expected) (basis_name release_basis)
           | Keeper_walk_rest.Path_serving -> Alcotest.failf "%s: the path serves" label)))
    [ ( cap +. 3600.0
      , Keeper_walk_rest.Stated_by_provider
      , "a stated wait past the cap: the provider set the release" )
    ; ( cap /. 2.0
      , Keeper_walk_rest.Bounded_by_masc
      , "a stated wait inside the cap: MASC bounded the release" )
    ]
;;

let test_a_429_that_states_its_wait_reads_nothing () =
  rate_limit_case
    ~retry_after_header:30.0
    ~usages_body:(ollama_balance_body ~session_remaining:"0" ~session_reset:"2099-10-07T08:00:00Z")
    (fun ~fetched ~refused:_ ~refused_scope ~now ->
      Alcotest.(check (list string)) "a stated wait is not asked about" [] fetched;
      Alcotest.(check bool) "the stated wait rests the path, not the scope" false
        (Runtime_quota_window.is_exhausted ~scope:refused_scope ~now))
;;

(* [quota_lane] as the 2026-11-06 chain [sonnet-500k-then-glm]: a head whose
   account rests for days, then [other] standing for GLM with Z.AI's usage
   endpoint declared. The fetch is injected, so no request leaves the test. *)
let runtime_toml_resting_head_then_glm =
  runtime_toml_quota_lane_of [ "shared_a.test_model"; "other.test_model" ]
  ^ {|
[providers.other.usage-read]
shape = "zai-quota-limit"
url = "https://127.0.0.1/api/monitor/usage/quota/limit"
|}
;;

(* The shape GET /api/monitor/usage/quota/limit answers while the 5-hour
   token window is spent (the reset is the test's). *)
let zai_spent_five_hour_body ~resets_at =
  Printf.sprintf
    {|{"code":200,"msg":"Operation successful","success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":100,"nextResetTime":%.0f}]}}|}
    (resets_at *. 1000.0)
;;

(* The same answer when Z.AI names no reset for the spent window. *)
let zai_spent_five_hour_body_without_reset =
  {|{"code":200,"msg":"Operation successful","success":true,"data":{"limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":100}]}}|}
;;

(* What Agent Core returns for GLM's 1308 (a spent usage window): a hard quota
   whose reset is not stated, because Z.AI writes it only in the message. *)
let glm_spent_window_refusal () =
  Agent_core.Provider_failure_attribution.core_error_of_http_error
    ~provider:"glm-coding"
    (Llm_provider.Http_error.ProviderFailure
       { kind = Llm_provider.Http_error.Hard_quota { retry_after = None }
       ; message =
           "Glm error 1308: Usage limit reached for 5 hour. Your limit will reset at \
            2026-11-06 14:20:44"
       })
;;

(* The 2026-11-06 chain at the moment GLM refused it: the head's account rests
   for three days, GLM's 5-hour window resets in 976 s. [f] gets the two
   runtime ids, GLM's quota scope, GLM's reset, a walk of GLM alone that
   answers [refusal] (GLM's 1308 unless named) and reads its usage with
   [read], and the runtimes whose failure the walks reported, in order. *)
let with_glm_refusing_behind_a_resting_head f =
  with_refusal_lane ~toml:runtime_toml_resting_head_then_glm (fun () ->
    let head = "shared_a.test_model" and glm = "other.test_model" in
    let now = Unix.gettimeofday () in
    let glm_resets_at = Float.round (now +. 976.0) in
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Option.get (Runtime.quota_scope_of_runtime_id head))
      ~resets_at:(now +. (3.0 *. 86400.0));
    let refusal = glm_spent_window_refusal () in
    (match refusal with
     | Agent_core.Error.Provider (Llm_provider.Error.HardQuota { retry_after = None; _ }) -> ()
     | other ->
       Alcotest.failf "the refusal is not a hard quota without a reset: %s"
         (Agent_core.Error.to_string other));
    let reported = ref [] in
    let walk ?(refusal = refusal) ~read () =
      match
        walk_once
          ~read_usage_after_account_refusal:read
          ~on_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch:_ _ ->
            reported := runtime_id :: !reported)
          (fun _ -> Error refusal)
          [ glm ]
      with
      | Error _ -> ()
      | Ok () -> Alcotest.fail "the refused candidate unexpectedly answered"
    in
    f ~now ~head ~glm
      ~glm_scope:(Option.get (Runtime.quota_scope_of_runtime_id glm))
      ~glm_resets_at ~walk ~reported:(fun () -> List.rev !reported))
;;

let hard_quota_without_a_reset =
  Keeper_runtime_failure_route.Retry_after_observed
    { retry_class = (Keeper_runtime_failure_route.Hard_quota Keeper_runtime_failure_route.Provider_quota_refused); retry_after = None }
;;

let quota_lane_wait ~now =
  describe_dispatch ~now
    (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:hard_quota_without_a_reset
       ~assignment_id:"quota_lane" None)
;;

(* 2026-11-06 06:04:32Z: GLM refused wkbl-front's chain with 1308 and came back
   at 06:20:44Z, but the failed cycle planned a 323,727 s wait for the resting
   head: GLM's rest named no time, and the walk then did not promote such a
   path at its release. The usage read dates GLM's rest, so the wait ends when
   GLM's window resets. *)
let test_a_hard_quota_without_a_reset_waits_for_the_dated_usage_window () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope:_ ~glm_resets_at ~walk ~reported:_ ->
      let fetched = ref [] in
      let fetch ~api_key:_ url =
        fetched := url :: !fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check (list string)) "the declared usage endpoint is read once"
        [ "https://127.0.0.1/api/monitor/usage/quota/limit" ] (List.rev !fetched);
      (match Keeper_walk_rest.path_rest ~now glm with
       | Keeper_walk_rest.Path_resting { release_at; release_basis } ->
         Alcotest.(check (float 0.0)) "GLM rests until its window resets" glm_resets_at
           release_at;
         Alcotest.(check bool) "the reset is the one Z.AI stated" true
           (match release_basis with
            | Keeper_walk_rest.Stated_by_provider -> true
            | Keeper_walk_rest.Bounded_by_masc -> false)
       | Keeper_walk_rest.Path_serving -> Alcotest.fail "the refused path serves again");
      Alcotest.(check string) "the failed cycle waits for GLM, not for the resting head"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* The same chain when GLM first answered a 429 that named no wait (a throttle
   such as 1302) and then the 1308. Until 2026-11-06 the throttle's mark held
   GLM behind the resting head until GLM answered, so the window the read
   dated did not shorten the wait and the cycle waited for the head. The
   throttle now holds GLM back only for the floor. *)
let test_a_429_without_a_wait_before_the_1308_still_waits_for_the_dated_window () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope:_ ~glm_resets_at ~walk ~reported:_ ->
      walk
        ~refusal:
          (Agent_core.Error.Api
             (Agent_core.Retry.RateLimited { retry_after = None; message = "Glm error 1302" }))
        ~read:(fun _ -> ())
        ();
      walk
        ~read:
          (read_usage_with ~fetch:(fun ~api_key:_ _ ->
             Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)))
        ();
      Alcotest.(check string) "the failed cycle waits for GLM's reset, not for the resting head"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* A read that fails leaves the refusal's undated rest. That rest must not stop
   the next refusal's read, or the rest stays undated until GLM answers. *)
let test_an_undated_rest_from_a_failed_read_is_dated_by_the_next_refusal () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope ~glm_resets_at ~walk ~reported:_ ->
      walk ~read:(read_usage_with ~fetch:(fun ~api_key:_ _ -> failwith "usage read timed out")) ();
      Alcotest.(check bool) "the failed read leaves the refusal's rest" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      Alcotest.(check (option (float 0.0))) "that rest names no time" None
        (Runtime_quota_window.active_until ~scope:glm_scope ~now);
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the next refusal reads the undated scope" 1 !fetched;
      Alcotest.(check string) "the dated rest lets the cycle wait for GLM"
        (Printf.sprintf "wait %.0fs for %s" (glm_resets_at -. now) glm)
        (quota_lane_wait ~now))
;;

(* A read that found the window spent with no reset has answered what the
   refusal asks; the next refusal reads nothing until a success clears it. A
   read on every refusal would only find the same. *)
let test_a_read_that_found_no_reset_is_not_asked_again () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm:_ ~glm_scope ~glm_resets_at:_ ~walk ~reported:_ ->
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok zai_spent_five_hour_body_without_reset
      in
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the first refusal reads the usage endpoint" 1 !fetched;
      Alcotest.(check bool) "the read rests GLM" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      walk ~read:(read_usage_with ~fetch) ();
      Alcotest.(check int) "the next refusal does not read again" 1 !fetched)
;;

(* A payment refusal (HTTP 402) takes the hard-quota route but names no usage
   window, so a usage read cannot date its rest; it is not asked. *)
let test_a_payment_refusal_reads_no_usage () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm:_ ~glm_scope ~glm_resets_at ~walk ~reported:_ ->
      let fetched = ref 0 in
      let fetch ~api_key:_ _ =
        incr fetched;
        Ok (zai_spent_five_hour_body ~resets_at:glm_resets_at)
      in
      walk
        ~refusal:(Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
            { status = 402; retry_after = None; message = "pay" }))
        ~read:(read_usage_with ~fetch)
        ();
      Alcotest.(check int) "a 402 reads no usage" 0 !fetched;
      Alcotest.(check bool) "the 402 still rests the account" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now))
;;

(* The read is an HTTP GET inside the walk. A turn cancelled while it runs (a
   person queued, a yield) must still leave the refusal recorded, or the next
   turn starts on the spent path, and must still report the failure, or the
   turn's walk evidence loses the refusal that ended it. *)
let test_a_turn_cancelled_during_the_read_still_records_the_refusal () =
  with_glm_refusing_behind_a_resting_head
    (fun ~now ~head:_ ~glm ~glm_scope ~glm_resets_at:_ ~walk ~reported ->
      (match walk ~read:(fun _ -> raise (Eio.Cancel.Cancelled Exit)) () with
       | exception Eio.Cancel.Cancelled _ -> ()
       | () -> Alcotest.fail "the cancelled read did not end the walk");
      Alcotest.(check bool) "the refusal rests GLM before the read starts" true
        (Runtime_quota_window.is_exhausted ~scope:glm_scope ~now);
      Alcotest.(check (list string)) "the cancelled walk still reports GLM's failure"
        [ glm ] (reported ()))
;;

let test_usage_observer_preserves_the_response_clock () =
  with_refusal_lane ~toml:runtime_toml_resting_head_then_glm (fun () ->
    let refused = Option.get (Runtime.get_runtime_by_id "other.test_model") in
    let scope = Runtime_instance.quota_scope_of_runtime refused in
    let http = Option.get (Usage_read.http_read_of_runtime refused) in
    let module Usage = Runtime_provider_usage_window in
    let answered = ref false in
    Fun.protect ~finally:(fun () ->
      Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ())) @@ fun () ->
    Usage.set_record_observer (fun ~scope:seen ~observed_at _ ->
      if Runtime_quota_window.scope_equal scope seen then (
        answered := true;
        Runtime_quota_window.note_succeeded_at ~scope ~answered_at:observed_at));
    let fetch ~api_key:_ _ = Ok zai_spent_five_hour_body_without_reset in
    (match Usage_read.read_after_account_refusal ~fetch ~scope http with
     | Ok Spent_without_reset -> ()
     | _ -> Alcotest.fail "expected usage without a reset");
    Alcotest.(check bool) "a sibling answered while recording the report" true !answered;
    Alcotest.(check bool) "a late rest cannot cross that answer" false
      (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ())))
;;

(* The seams of the production read: no Eio context, a raising GET, one read
   per scope at a time that a second caller waits for, and no second read once
   the scope rests. *)
let test_the_read_after_a_403_skips_and_contains_its_failures () =
  with_refusal_lane ~toml:runtime_toml_quota_lane_with_usage_read (fun () ->
    let refused = Option.get (Runtime.get_runtime_by_id "other.test_model") in
    let scope = Runtime_instance.quota_scope_of_runtime refused in
    let http = Option.get (Usage_read.http_read_of_runtime refused) in
    let read ?fetch () =
      outcome_label (Usage_read.read_runtime_after_account_refusal ?fetch refused http)
    in
    Alcotest.(check string) "outside a server there is no net or clock to read with"
      "skipped: no net or clock" (read ());
    Alcotest.(check string) "a raising GET is contained and named by its constructor"
      "raised Failure"
      (read ~fetch:(fun ~api_key:_ _ -> failwith "boom with a secret") ());
    Alcotest.(check bool) "a raising GET rests nothing" false
      (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
    let resets_at = Float.round (Unix.gettimeofday () +. 3600.0) in
    (* 2026-11-06 06:04:32Z: a Keeper refused while a sibling read the same
       account skipped the read, waited the 60 s floor and was refused again
       (#49193). The second caller now waits for the running read. *)
    let race ~five_hour_used =
      let entered, enter = Eio.Promise.create () in
      let finish, allow_finish = Eio.Promise.create () in
      let first = ref "" and second = ref "" in
      Eio_main.run (fun _env ->
        Eio.Fiber.both
          (fun () ->
            first := read ~fetch:(fun ~api_key:_ _ ->
              Eio.Promise.resolve enter ();
              Eio.Promise.await finish;
              Ok (kimi_usages_body ~five_hour_used ~five_hour_reset:(rfc3339_of_epoch resets_at)))
              ())
          (fun () ->
            Eio.Promise.await entered;
            Eio.Fiber.both
              (fun () ->
                second := read ~fetch:(fun ~api_key:_ _ ->
                  Alcotest.fail "a second read ran while one held the scope") ())
              (fun () -> Eio.Promise.resolve allow_finish ())));
      !first, !second
    in
    let first, second = race ~five_hour_used:20 in
    Alcotest.(check string) "a read with headroom rests nothing" "read: no window spent" first;
    Alcotest.(check string) "the waiting caller does not read again after a read that rested nothing"
      "skipped: the running read rested nothing" second;
    let first, second = race ~five_hour_used:100 in
    Alcotest.(check string) "the first read rests the scope" "read: spent until" first;
    Alcotest.(check string) "a read for the same scope while one runs waits and sees its rest"
      "skipped: scope rest already dated" second;
    Alcotest.(check string) "a scope whose rest is dated is not read again"
      "skipped: scope rest already dated"
      (read ~fetch:(fun ~api_key:_ _ -> Alcotest.fail "a resting scope was read again") ()))
;;

(* A refreshable credential is not refreshed for the diagnostic read after a
   refusal: the read fails without a request. *)
let test_the_read_after_a_403_does_not_refresh_a_credential () =
  Runtime_quota_window.reset_for_testing ();
  let refreshed = ref false in
  let http : Usage_read.http_read =
    { credential =
        ( Llm_provider.Provider_config.Refreshable_credential
            (fun () ->
              refreshed := true;
              Ok (Llm_provider.Secret.of_string "fresh"))
        , Llm_provider.Secret.of_string "materialized" )
    ; usage_read =
        { Runtime_schema.shape = Runtime_schema.Kimi_coding_usages
        ; url = "https://127.0.0.1/coding/v1/usages"
        ; refresh_s = None
        ; credit_url = None
        }
    }
  in
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"refresh-fixture" None in
  (match
     Usage_read.read_after_account_refusal
       ~fetch:(fun ~api_key:_ _ -> Alcotest.fail "a refreshable credential was sent")
       ~scope
       http
   with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "the read ran with a refreshable credential");
  Alcotest.(check bool) "the credential is not refreshed" false !refreshed
;;

(* The evidence follows the failure route. A closed runtime connection is
   routed as a server error, so it is evidence; MASC's own capacity, a
   candidate that answered badly, and a failure of the turn's input are not
   facts about the candidate. *)
let test_only_the_candidates_own_failures_are_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let one id error =
        let (_ : (unit, Agent_core.Error.t) result) =
          walk_once (fun _ -> Error error) [id]
        in
        failed_attempt_of id
      in
      Alcotest.check attempt_failure "a closed runtime connection"
        (Some Runtime_candidate_backpressure.Server_error)
        (one "shared_a.test_model"
           (Keeper_internal_error.core_error_of_masc_internal_error
              (Keeper_internal_error.Runtime_connection_closed
                 { runtime_id = "shared_a.test_model"; detail = "stdout closed"; turn_accepted = true })));
      Alcotest.check attempt_failure "a network failure"
        (Some Runtime_candidate_backpressure.Network_transient)
        (one "shared_b.test_model" (retryable_network_error "connection refused"));
      reset_quota_lane_rests ();
      (* #38403: the request never left, so it is no fact about the
         candidate (RFC #52028 §3.6). *)
      Alcotest.check attempt_failure "a connection that did not open"
        None
        (one "shared_b.test_model"
           (Agent_core.Error.Api
              (Agent_core.Retry.Connect_failed
                 { message = "connection refused"; kind = Llm_provider.Http_error.Connection_refused })));
      reset_quota_lane_rests ();
      Alcotest.check attempt_failure "a provider overload (HTTP 529)"
        (Some Runtime_candidate_backpressure.Provider_capacity)
        (one "shared_a.test_model"
           (Agent_core.Error.Api (Agent_core.Retry.Overloaded { message = "overloaded" })));
      reset_quota_lane_rests ();
      Alcotest.check attempt_failure "a provider that sent no first token"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (one "shared_a.test_model"
           (Agent_core.Error.Provider
              (Llm_provider.Error.Timeout
                 { provider = "shared_a"
                 ; timeout_phase = Some Llm_provider.Http_error.First_token
                 ; detail = "no first token"
                 })));
      reset_quota_lane_rests ();
      List.iter
        (fun (label, error) ->
           Alcotest.check attempt_failure label None (one "other.test_model" error);
           Alcotest.(check bool) (label ^ " leaves no rate limit either") true
             (Option.is_none (observed_candidate "other.test_model")))
        [ "a permit that MASC's own queue never granted"
        , Agent_core.Error.Provider
            (Llm_provider.Error.Timeout
               { provider = "other"
               ; timeout_phase = Some Llm_provider.Http_error.Queue
               ; detail = "no admission permit"
               })
        ; "local capacity that expired before sending"
        , Agent_core.Error.Api
            (Agent_core.Retry.Timeout
               { message = "capacity"; phase = Some Llm_provider.Http_error.Capacity_backpressure })
        ; "a model the provider does not serve"
        , Agent_core.Error.Api (Agent_core.Retry.NotFound { message = "no such model" })
        ; "a context overflow is the turn's input"
        , Agent_core.Error.Api
            (Agent_core.Retry.ContextOverflow { message = "too long"; limit = None })
        ]))
;;

(* #38403: a host without network fails every candidate with a connection that
   did not open. The walk still moves on, but no candidate moves in any
   Keeper's order, and a mark already held is neither replaced nor cleared.
   A failure after the request left still marks the candidate (RFC-0458
   §3.4): the recorder's next fresh walk calls it again, every other walk
   puts it behind (RFC #52028 §3.6). *)
let test_a_connection_that_did_not_open_keeps_the_order () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let ids = [ "shared_a.test_model"; "shared_b.test_model"; "other.test_model" ] in
      let peer = Runtime_candidate_backpressure.keeper_recorder ~keeper_name:"peer-keeper" in
      let fresh_order recorder =
        match
          Keeper_walk_order.assignment_walk_order ~spill:Runtime.Own_assignment_only ~walk:(Keeper_walk_owner.Fresh_walk_by recorder)
            ~now:(Unix.gettimeofday ()) "quota_lane"
        with
        | Ok { Keeper_walk_order.order; _ } -> order
        | Error Keeper_walk_order.Assignment_missing ->
          Alcotest.fail "the lane resolves"
      in
      let not_opened kind =
        Error
          (Agent_core.Error.Api
             (Agent_core.Retry.Connect_failed { message = "could not open"; kind }))
      in
      let attempts = ref [] in
      let walk outcomes =
        walk_once
          (fun id ->
             attempts := !attempts @ [ id ];
             outcomes id)
          ids
      in
      (match
         walk (function
           | "shared_a.test_model" -> not_opened Llm_provider.Http_error.Dns_failure
           | "shared_b.test_model" -> not_opened Llm_provider.Http_error.Connection_refused
           | "other.test_model" -> Ok ()
           | other -> Alcotest.failf "unexpected candidate %s" other)
       with
       | Ok () -> ()
       | Error error -> Alcotest.failf "the walk stopped: %s" (Agent_core.Error.to_string error));
      Alcotest.(check (list string)) "the walk still moves past both" ids !attempts;
      List.iter
        (fun id -> Alcotest.check attempt_failure (id ^ " holds no mark") None (failed_attempt_of id))
        ids;
      Alcotest.(check (list string)) "a deferred walk keeps the declared order" ids
        (backpressure_order ids);
      Alcotest.(check (list string)) "the recorder's fresh walk keeps it" ids
        (fresh_order test_recorder);
      Alcotest.(check (list string)) "a peer's fresh walk keeps it" ids (fresh_order peer);
      reset_quota_lane_rests ();
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:(quota_lane_candidate "shared_a.test_model")
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:peer;
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ -> not_opened Llm_provider.Http_error.Dns_failure)
          [ "shared_a.test_model" ]
      in
      Alcotest.check attempt_failure "a mark already held stays as it was"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (failed_attempt_of "shared_a.test_model");
      Alcotest.(check (list string)) "and keeps the peer's mark for this Keeper"
        [ "shared_b.test_model"; "other.test_model"; "shared_a.test_model" ]
        (fresh_order test_recorder);
      reset_quota_lane_rests ();
      let (_ : (unit, Agent_core.Error.t) result) =
        walk (function
          | "shared_a.test_model" ->
            Error
              (Agent_core.Error.Api
                 (Agent_core.Retry.NetworkError
                    { message = "reset"; kind = Llm_provider.Http_error.Connection_reset }))
          | "shared_b.test_model" ->
            Error
              (Agent_core.Error.Provider
                 (Llm_provider.Error.Timeout
                    { provider = "shared_b"
                    ; timeout_phase = Some Llm_provider.Http_error.First_token
                    ; detail = "no first token"
                    }))
          | "other.test_model" -> Ok ()
          | other -> Alcotest.failf "unexpected candidate %s" other)
      in
      Alcotest.check attempt_failure "a network failure after sending marks"
        (Some Runtime_candidate_backpressure.Network_transient)
        (failed_attempt_of "shared_a.test_model");
      Alcotest.check attempt_failure "a provider timeout marks"
        (Some Runtime_candidate_backpressure.Provider_timeout)
        (failed_attempt_of "shared_b.test_model");
      Alcotest.(check (list string)) "the recorder calls both again" ids
        (fresh_order test_recorder);
      Alcotest.(check (list string)) "a peer puts both behind"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        (fresh_order peer);
      Alcotest.(check (list string)) "a deferred walk puts both behind"
        [ "other.test_model"; "shared_a.test_model"; "shared_b.test_model" ]
        (backpressure_order ids)))
;;

(* An attempt that yielded before its first token never heard from the
   candidate, so it must not clear evidence that it was down. *)
let test_a_yield_before_the_first_token_clears_no_evidence () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "shared_a.test_model" in
      let runtime = Option.get (Runtime.get_runtime_by_id id) in
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:runtime.candidate_backpressure
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.candidate_backpressure ~retry_after:None;
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused ~scope;
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once ~provider_answered:(fun () -> false) (fun _ -> Ok ()) [id]
      in
      Alcotest.(check bool) "the observed quota survives the yield" true
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
      Alcotest.check attempt_failure "the timeout survives the yield"
        (Some Runtime_candidate_backpressure.Provider_timeout) (failed_attempt_of id);
      Alcotest.(check bool) "the rate limit survives the yield" true
        (match observed_candidate id with
         | Some { Runtime_candidate_backpressure.rate_limit = Some _; failed_attempt = _ } -> true
         | Some { Runtime_candidate_backpressure.rate_limit = None; failed_attempt = _ } | None -> false)))
;;

(* The review of this change found a failed path waiting for a resting one:
   with the failed attempt behind a path told to rest, the next dispatch waited
   for that head's release though the failed path could serve now. *)
let test_a_path_that_only_failed_walks_before_one_told_to_rest () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let resting = "shared_a.test_model" and failed = "other.test_model" in
      Runtime_quota_window.note_observed_exhausted ~source:Runtime_quota_window.Provider_quota_refused
        ~scope:(Option.get (Runtime.quota_scope_of_runtime_id resting));
      Runtime_candidate_backpressure.note_failed_attempt
        ~candidate:(quota_lane_candidate failed)
        ~failure:Runtime_candidate_backpressure.Provider_timeout
        ~recorded_by:test_recorder;
      Alcotest.(check (list string)) "the failed path walks before the resting one"
        [ failed; resting ]
        (backpressure_order [ resting; failed ]);
      let now = Unix.gettimeofday () in
      Alcotest.(check string) "and the next dispatch goes to it now"
        ("dispatch " ^ failed)
        (describe_dispatch ~now
           (Keeper_walk_rest.next_dispatch_after_failure ~spill:Runtime.Own_assignment_only ~now ~route:rate_limited_route
              ~assignment_id:"quota_lane" (Some (quota_lane_suffix [ resting; failed ]))))))
;;

(* 402 still records through the route: the credential's quota window. *)
let test_payment_required_still_exhausts_the_quota_scope () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "other.test_model" in
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ -> Error (Agent_core.Error.Api (Agent_core.Retry.PaymentRequired
              { status = 402; retry_after = None; message = "pay" })))
          [ id ]
      in
      Alcotest.(check bool) "the quota scope is exhausted" true
        (Runtime_quota_window.is_exhausted
           ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
           ~now:(Unix.gettimeofday ()))))
;;

(* A refused credential is kept for the runtime list until a call on the same
   credential is answered. It is not a rest: the scope stays callable. *)
let test_a_refused_credential_is_shown_until_the_scope_answers () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let id = "other.test_model" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id id) in
      let before = Unix.gettimeofday () in
      let (_ : (unit, Agent_core.Error.t) result) =
        walk_once
          (fun _ ->
             Error (Agent_core.Error.Api (Agent_core.Retry.AuthError { message = "invalid x-api-key" })))
          [ id ]
      in
      (match Runtime_credential_refusal.refused_at ~scope with
       | Some at -> Alcotest.(check bool) "noted at the refusal" true (Float.compare at before >= 0)
       | None -> Alcotest.fail "the refused credential left no observation");
      Alcotest.(check bool) "a refused credential rests nothing" false
        (Runtime_quota_window.is_exhausted ~scope ~now:(Unix.gettimeofday ()));
      Runtime_candidate_standing.observe ~candidate:None ~quota_scope:(Some scope)
        (Runtime_candidate_standing.Answered { started_at = None });
      Alcotest.(check (option (float 0.))) "an answer clears it" None
        (Runtime_credential_refusal.refused_at ~scope)))
;;

(* The refusal table is one per process and keyed by credential, so the
   runtime test snapshot carries it: a refusal one case notes is gone when the
   case restores, and one held before the case comes back. *)
let test_the_runtime_test_snapshot_carries_credential_refusals () =
  let scope = Runtime_quota_window.scope_of_key_file "/runtime-snapshot-test-key" in
  let refused () = Runtime_credential_refusal.refused_at ~scope in
  Runtime_credential_refusal.note_answered ~scope;
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Runtime_credential_refusal.note_refused ~scope ~at:1.
    Runtime_credential_refusal.Credential_rejected;
  Runtime_config_commit.For_testing.restore snapshot;
  Alcotest.(check (option (float 0.))) "a refusal noted after the snapshot is gone" None
    (refused ());
  Runtime_credential_refusal.note_refused ~scope ~at:2.
    Runtime_credential_refusal.Credential_rejected;
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Runtime_credential_refusal.note_answered ~scope;
  Runtime_config_commit.For_testing.restore snapshot;
  Alcotest.(check (option (float 0.))) "a refusal held at the snapshot comes back" (Some 2.)
    (refused ());
  Runtime_credential_refusal.note_answered ~scope
;;

(* RFC quotas-says-who-works-what-is-usable-and-when-limits-free §4 Q1 (라):
   a refusal without a reason is told from a scope that refuses every
   request by the smallest request on the same credential, sent before the
   scope's next attempt. *)
module Scope_probe = Masc.Keeper_scope_probe

let with_probe_scope f =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    let scope = Option.get (Runtime.quota_scope_of_runtime_id "other.test_model") in
    let clear () =
      Runtime_quota_window.reset_for_testing ();
      Runtime_credential_refusal.note_answered ~scope
    in
    clear ();
    Fun.protect ~finally:clear (fun () -> f scope))
;;

type probe_attempt =
  | Sent of (unit, Agent_core.Error.t) result
  | Skipped of Agent_core.Error.t

(* [around_attempt] over a counted probe that answers [probe_answers] in
   order and a send that answers [sent]. *)
let run_probe_attempt ~scope ~probe_answers ~sent =
  let probes = ref 0 and sends = ref 0 in
  let answers = ref probe_answers in
  let probe () =
    incr probes;
    match !answers with
    | answer :: rest ->
      answers := rest;
      answer
    | [] -> Alcotest.fail "the attempt asked for more probes than the test gave"
  in
  let result =
    Scope_probe.around_attempt
      ~now:(fun () -> 1_000.) ~result_time:(fun () -> 1_000.)
      ~scope
      ~candidate:(quota_lane_candidate "other.test_model")
      ~waiting_error:(fun ~release_at:_ -> Alcotest.fail "unexpected provider wait")
      ~probe
      ~send:(fun () ->
        incr sends;
        Sent sent)
      ~error_of:(function
        | Sent (Error error) | Skipped error -> Some error
        | Sent (Ok ()) -> None)
      ~skipped:(fun error -> Skipped error)
  in
  result, !probes, !sends
;;

let refusal_kind =
  Alcotest.testable
    (fun fmt -> function
       | Runtime_credential_refusal.Credential_rejected ->
         Format.pp_print_string fmt "credential_rejected"
       | Runtime_credential_refusal.Refused_without_reason ->
         Format.pp_print_string fmt "refused_without_reason"
       | Runtime_credential_refusal.Every_request_refused ->
         Format.pp_print_string fmt "every_request_refused")
    ( = )

let check_note label scope expected =
  Alcotest.(check (option refusal_kind)) label expected
    (Option.map fst (Runtime_credential_refusal.refused ~scope))

let test_a_refusal_without_a_reason_is_told_apart_by_type () =
  Alcotest.(check bool) "an unknown 400 is a refusal without a reason" true
    (Scope_probe.refused_without_reason refused_without_reason_error);
  List.iter
    (fun (label, error) ->
       Alcotest.(check bool) label false (Scope_probe.refused_without_reason error))
    [ ( "a size refusal names its reason"
      , Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "too large"
             ; reason = Agent_core.Retry.Request_body_refused_by_provider { status = 413 }
             }) )
    ; ( "a status no arm names is not a 400"
      , Agent_core.Error.Api
          (Agent_core.Retry.InvalidRequest
             { message = "timeout"; reason = Agent_core.Retry.Unclassified_status { status = 408 } }) )
    ; ( "a refused key is a credential fact"
      , Agent_core.Error.Api (Agent_core.Retry.AuthError { message = "invalid x-api-key" }) )
    ; "a 402 is a payment fact", payment_error
    ]
;;

let test_the_smallest_request_carries_one_sentence_and_the_bindings_bounds () =
  let config =
    { (Llm_provider.Provider_config.make
         ~kind:Llm_provider.Provider_config.Anthropic
         ~model_id:"probe-test" ~base_url:"http://127.0.0.1:1" ())
      with
      system_prompt = Some "a long Keeper prompt"
    ; system_prompt_cache_prefix = Some "a long"
    ; explicit_context_cache_ttl_s = Some 60
    ; cache_session_key = Some "a real turn"
    ; store = Some true
    ; cache_system_prompt = true
    ; cache_extended_ttl = true
    ; prompt_cache_retention = Some Llm_provider.Provider_config.Prompt_cache_24h
    ; max_tokens = Some 32_000
    ; enable_thinking = Some true
    ; response_format = Llm_provider.Types.JsonMode
    ; tool_choice = Some Llm_provider.Types.Auto
    ; output_media = Some Llm_provider.Provider_config.default_image_generation_options
    ; previous_response_id = Some "resp-earlier-turn"
    }
  in
  let sent, messages = Scope_probe.probe_request config in
  Alcotest.(check (option int)) "the binding's output bound" config.max_tokens sent.max_tokens;
  Alcotest.(check (option bool)) "the binding's thinking" config.enable_thinking
    sent.enable_thinking;
  Alcotest.(check (option string)) "no earlier response" None sent.previous_response_id;
  Alcotest.(check (option string)) "no system prompt" None sent.system_prompt;
  Alcotest.(check (option string)) "no prefix" None sent.system_prompt_cache_prefix;
  Alcotest.(check (option int)) "no explicit cache" None sent.explicit_context_cache_ttl_s;
  Alcotest.(check (option string)) "no turn routing key" None sent.cache_session_key;
  Alcotest.(check (option bool)) "do not store the probe" (Some false) sent.store;
  Alcotest.(check bool) "no prefix caching" false sent.cache_system_prompt;
  Alcotest.(check bool) "no cache extension" false sent.cache_extended_ttl;
  Alcotest.(check bool) "no turn retention" true (Option.is_none sent.prompt_cache_retention);
  Alcotest.(check bool) "no output format" true (sent.response_format = Llm_provider.Types.Off);
  Alcotest.(check bool) "no tool choice" true (Option.is_none sent.tool_choice);
  Alcotest.(check bool) "no output media" true (Option.is_none sent.output_media);
  Alcotest.(check string) "the same binding" config.model_id sent.model_id;
  Alcotest.(check int) "one message" 1 (List.length messages)
;;

let test_a_refusal_without_a_reason_is_noted_and_sends_nothing_more () =
  with_probe_scope (fun scope ->
    let result, probes, sends =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "the turn request went once" 1 sends;
    Alcotest.(check int) "no smallest request in the failing attempt" 0 probes;
    Alcotest.(check bool) "the turn's own error is returned" true
      (result = Sent (Error refused_without_reason_error));
    check_note "the scope is noted" scope
      (Some Runtime_credential_refusal.Refused_without_reason);
    Alcotest.(check (option (float 0.))) "a note alone is no account fact" None
      (Runtime_credential_refusal.refused_at ~scope))
;;

let test_a_noted_scope_whose_smallest_request_is_refused_is_not_sent_the_turn () =
  with_probe_scope (fun scope ->
    List.iter
      (fun noted ->
         Runtime_credential_refusal.note_refused ~scope ~at:1. noted;
         let result, probes, sends =
           run_probe_attempt ~scope
             ~probe_answers:[ Scope_probe.Refused_without_reason refused_without_reason_error ]
             ~sent:(Ok ())
         in
         Alcotest.(check int) "the turn request is not sent" 0 sends;
         Alcotest.(check int) "one smallest request" 1 probes;
         Alcotest.(check bool) "the smallest request's refusal is the attempt's" true
           (result = Skipped refused_without_reason_error);
         check_note "the scope refuses every request" scope
           (Some Runtime_credential_refusal.Every_request_refused);
         Alcotest.(check (option (float 0.))) "an account fact, noted now" (Some 1_000.)
           (Runtime_credential_refusal.refused_at ~scope))
      [ Runtime_credential_refusal.Refused_without_reason
      ; Runtime_credential_refusal.Every_request_refused
      ])
;;

let test_an_answered_smallest_request_clears_the_note_and_sends_the_turn () =
  with_probe_scope (fun scope ->
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Every_request_refused;
    let result, probes, sends =
      run_probe_attempt ~scope ~probe_answers:[ Scope_probe.Answered ] ~sent:(Ok ())
    in
    Alcotest.(check int) "the turn request is sent" 1 sends;
    Alcotest.(check int) "one smallest request" 1 probes;
    Alcotest.(check bool) "the turn's answer is returned" true (result = Sent (Ok ()));
    check_note "the answer cleared the note" scope None;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[ Scope_probe.Answered ]
        ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "a cleared scope sends no smallest request" 0 probes;
    check_note "the turn's own refusal is noted again" scope
      (Some Runtime_credential_refusal.Refused_without_reason))
;;

let test_an_inconclusive_smallest_request_sends_the_turn_and_keeps_the_account_fact () =
  with_probe_scope (fun scope ->
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Every_request_refused;
    let (_ : probe_attempt), probes, sends =
      run_probe_attempt ~scope
        ~probe_answers:[ Scope_probe.Inconclusive (retryable_network_error "probe timed out") ]
        ~sent:(Error refused_without_reason_error)
    in
    Alcotest.(check int) "the turn request is sent" 1 sends;
    Alcotest.(check int) "one smallest request" 1 probes;
    check_note "the turn's refusal does not weaken the account fact" scope
      (Some Runtime_credential_refusal.Every_request_refused))
;;

let test_other_outcomes_send_no_smallest_request_and_note_nothing () =
  with_probe_scope (fun scope ->
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Error payment_error)
    in
    Alcotest.(check int) "a failure with a reason sends none" 0 probes;
    check_note "a failure with a reason notes nothing here" scope None;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Ok ())
    in
    Alcotest.(check int) "an answer sends none" 0 probes;
    Runtime_credential_refusal.note_refused ~scope ~at:1.
      Runtime_credential_refusal.Credential_rejected;
    let (_ : probe_attempt), probes, (_ : int) =
      run_probe_attempt ~scope ~probe_answers:[] ~sent:(Ok ())
    in
    Alcotest.(check int) "a refused credential sends none" 0 probes)
;;

(* A hint that names no time -- zero, negative, NaN -- must not be planted as
   a reset: that window is already over, and it replaces the observation the
   scope was carrying, leaving an exhausted account looking available. *)
let test_a_quota_hint_that_names_no_time_is_recorded_as_observed () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    List.iter
      (fun retry_after ->
         reset_quota_lane_rests ();
         let id = "other.test_model" in
         let (_ : (unit, Agent_core.Error.t) result) =
           walk_once
             (fun _ ->
                Error
                  (Agent_core.Error.Provider
                     (Llm_provider.Error.HardQuota
                        { provider = "other"
                        ; refusal = Llm_provider.Retry.Limit_spent
                        ; retry_after
                        ; detail = "out of credit"
                        })))
             [ id ]
         in
         Alcotest.(check bool)
           (match retry_after with
            | None -> "no hint"
            | Some hint -> Printf.sprintf "a hint of %.1f" hint)
           true
           (Runtime_quota_window.is_exhausted
              ~scope:(Option.get (Runtime.quota_scope_of_runtime_id id))
              ~now:(Unix.gettimeofday () +. 1.0)))
      [ None; Some 0.0; Some (-30.0); Some Float.nan ];
    reset_quota_lane_rests ())
;;

let test_a_wait_learned_during_check_leaves_another_account_callable () =
  with_runtime_config runtime_toml_quota_lane (fun () ->
    reset_quota_lane_rests ();
    Fun.protect ~finally:reset_quota_lane_rests (fun () ->
      let first = "shared_a.test_model" and other = "other.test_model" in
      let scope = Option.get (Runtime.quota_scope_of_runtime_id first) in
      let attempted = ref [] in
      let try_candidate runtime_id =
        attempted := runtime_id :: !attempted;
        if String.equal runtime_id first then (
          let release_at = Unix.gettimeofday () +. 60. in
          Runtime_quota_window.note_exhausted ~scope ~source:Payment_refused
            ~resets_at:release_at;
          Error (Keeper_internal_error.core_error_of_masc_internal_error
                   (Provider_paths_waiting { runtime_id; release_at })))
        else Ok ()
      in
      let result = walk_once try_candidate [first; "shared_b.test_model"; other] in
      Alcotest.(check bool) "other account answers" true (Result.is_ok result);
      Alcotest.(check (list string)) "skip the held sibling, try the other account"
        [first; other] (List.rev !attempted)))
;;

let test_the_production_answer_test_reads_provider_turns () =
  let yielded =
    { (completed_run_result ()) with
      stop_reason = Runtime_agent.Yielded_to_durable_stimulus
        { turns_used = 0; provider_turn_ordinal = 17 } }
  in
  Alcotest.(check bool) "actual yield ordinal witnesses an answer even when count is zero" true
    (Keeper_turn_driver.For_testing.run_result_answered yielded);
  Alcotest.(check bool) "restored count does not replace the successful ordinal" true
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with stop_reason = Runtime_agent.Yielded_to_durable_stimulus
           { turns_used = 91; provider_turn_ordinal = 17 } });
  Alcotest.(check bool) "the valid first ordinal zero witnesses a completed response" true
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 } });
  let request : Agent_core.Error.input_required =
    { request_id = "restored-input-only"; participant_name = None
    ; question = "Which repository?"; schema = None; timeout_s = None
    ; created_at = 1_000.0 } in
  Alcotest.(check bool) "a large restored input-required count cannot clear candidate evidence" false
    (Keeper_turn_driver.For_testing.run_result_answered
       { yielded with turns = 91
       ; stop_reason = Runtime_agent.InputRequired { turns_used = 91; request } })
;;

let suites =
  [ ( "refusals and usage reads"
    , [ Alcotest.test_case "failed attempts demote until the candidate answers" `Quick
            test_failed_attempts_demote_until_the_candidate_answers
      ; Alcotest.test_case "a 529 head is demoted and the walk moves on (#38061)" `Quick
            test_a_529_head_is_demoted_and_the_walk_moves_on
      ; Alcotest.test_case
            "an empty completion clears stale unavailability evidence"
            `Quick
            test_an_empty_completion_clears_stale_unavailability_evidence
      ; Alcotest.test_case
            "access refusal rotates this turn and the next turn tries the head"
            `Quick
            test_access_refusal_rotates_this_turn_and_the_next_turn_tries_the_head
      ; Alcotest.test_case "a 403 with a spent window rests until its reset" `Quick
            test_a_403_with_a_spent_window_rests_until_its_reset
      ; Alcotest.test_case
            "a 403 with spent window promotes to HardQuota before report and same-path deferral"
            `Quick
            test_a_403_with_spent_window_promotes_before_report_and_deferral
      ; Alcotest.test_case "a 403 with headroom rests nothing" `Quick
            test_a_403_with_headroom_rests_nothing
      ; Alcotest.test_case "a 403 without usage-read rests nothing" `Quick
            test_a_403_without_usage_read_rests_nothing
      ; Alcotest.test_case "a 429 without a wait and a spent window rests until its reset"
            `Quick
            test_a_429_without_a_wait_and_a_spent_window_rests_until_its_reset
      ; Alcotest.test_case "a 429 without a wait and headroom rests only the floor" `Quick
            test_a_429_without_a_wait_and_headroom_rests_only_the_floor
      ; Alcotest.test_case "the rest that ends last names who set the release" `Quick
            test_the_rest_that_ends_last_names_who_set_the_release
      ; Alcotest.test_case "a 429 that states its wait reads nothing" `Quick
            test_a_429_that_states_its_wait_reads_nothing
      ; Alcotest.test_case "a hard quota without a reset waits for the dated usage window"
            `Quick
            test_a_hard_quota_without_a_reset_waits_for_the_dated_usage_window
      ; Alcotest.test_case "a 429 without a wait before the 1308 still waits for the dated window"
            `Quick
            test_a_429_without_a_wait_before_the_1308_still_waits_for_the_dated_window
      ; Alcotest.test_case "an undated rest from a failed read is dated by the next refusal"
            `Quick
            test_an_undated_rest_from_a_failed_read_is_dated_by_the_next_refusal
      ; Alcotest.test_case "a read that found no reset is not asked again" `Quick
            test_a_read_that_found_no_reset_is_not_asked_again
      ; Alcotest.test_case "a payment refusal reads no usage" `Quick
            test_a_payment_refusal_reads_no_usage
      ; Alcotest.test_case "a turn cancelled during the read still records the refusal"
            `Quick
            test_a_turn_cancelled_during_the_read_still_records_the_refusal
      ; Alcotest.test_case "a usage observer cannot move the response clock" `Quick
            test_usage_observer_preserves_the_response_clock
      ; Alcotest.test_case "the read after a 403 skips and contains its failures" `Quick
            test_the_read_after_a_403_skips_and_contains_its_failures
      ; Alcotest.test_case "the read after a 403 does not refresh a credential" `Quick
            test_the_read_after_a_403_does_not_refresh_a_credential
      ; Alcotest.test_case "only the candidate's own failures are evidence" `Quick
            test_only_the_candidates_own_failures_are_evidence
      ; Alcotest.test_case "a connection that did not open keeps the order" `Quick
            test_a_connection_that_did_not_open_keeps_the_order
      ; Alcotest.test_case "a yield before the first token clears no evidence" `Quick
            test_a_yield_before_the_first_token_clears_no_evidence
      ; Alcotest.test_case "the production answer test reads provider turns" `Quick
            test_the_production_answer_test_reads_provider_turns
      ; Alcotest.test_case "a path that only failed walks before one told to rest" `Quick
            test_a_path_that_only_failed_walks_before_one_told_to_rest
      ; Alcotest.test_case "402 still exhausts the quota scope" `Quick
            test_payment_required_still_exhausts_the_quota_scope
      ; Alcotest.test_case "a refused credential is shown until the scope answers" `Quick
            test_a_refused_credential_is_shown_until_the_scope_answers
      ; Alcotest.test_case "the runtime test snapshot carries credential refusals" `Quick
            test_the_runtime_test_snapshot_carries_credential_refusals
      ; Alcotest.test_case "a refusal without a reason is told apart by type" `Quick
            test_a_refusal_without_a_reason_is_told_apart_by_type
      ; Alcotest.test_case "the smallest request carries one sentence and the binding's bounds" `Quick
            test_the_smallest_request_carries_one_sentence_and_the_bindings_bounds
      ; Alcotest.test_case "a refusal without a reason is noted and sends nothing more" `Quick
            test_a_refusal_without_a_reason_is_noted_and_sends_nothing_more
      ; Alcotest.test_case "a noted scope whose smallest request is refused is not sent the turn" `Quick
            test_a_noted_scope_whose_smallest_request_is_refused_is_not_sent_the_turn
      ; Alcotest.test_case "an answered smallest request clears the note and sends the turn" `Quick
            test_an_answered_smallest_request_clears_the_note_and_sends_the_turn
      ; Alcotest.test_case "an inconclusive smallest request sends the turn and keeps the account fact" `Quick
            test_an_inconclusive_smallest_request_sends_the_turn_and_keeps_the_account_fact
      ; Alcotest.test_case "other outcomes send no smallest request and note nothing" `Quick
            test_other_outcomes_send_no_smallest_request_and_note_nothing
      ; Alcotest.test_case "a quota hint that names no time is recorded as observed" `Quick
            test_a_quota_hint_that_names_no_time_is_recorded_as_observed
      ; Alcotest.test_case "a wait learned during a check leaves another account callable" `Quick
            test_a_wait_learned_during_check_leaves_another_account_callable
      ] )
  ]
