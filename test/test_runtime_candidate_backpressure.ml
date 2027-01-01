(** Unit tests for Runtime_candidate_backpressure — a candidate's observed
    backpressure. The pure state functions take their clock as an argument;
    nothing here reads the process clock. *)

module State = Runtime_candidate_backpressure_state

let keeper_a = State.keeper_recorder ~keeper_name:"keeper-a"
let keeper_b = State.keeper_recorder ~keeper_name:"keeper-b"

let rate_limit_after ~now state = (State.observe ~now state).State.rate_limit

let test_rate_limit_hint_expires_exactly () =
  let noted = State.note_rate_limit ~noted_at:10. ~retry_after:(Some 5.) State.empty in
  Alcotest.(check bool) "before provider reset retains observation" true
    (Option.is_some (rate_limit_after ~now:14.999 noted));
  Alcotest.(check bool) "at provider reset drops observation" true
    (Option.is_none (rate_limit_after ~now:15. noted))
;;

let test_rate_limit_without_hint_has_no_synthetic_expiry () =
  let noted = State.note_rate_limit ~noted_at:10. ~retry_after:None State.empty in
  match rate_limit_after ~now:1_000_000. noted with
  | Some (State.Unknown_scope_rate_limit { retry_after = None; noted_at }) ->
      Alcotest.(check (float 0.)) "original observation retained" 10. noted_at
  | Some (State.Unknown_scope_rate_limit _) | None ->
      Alcotest.fail "no-hint rate limit acquired an invented deadline"
;;

let test_rate_limit_invalid_hints_do_not_create_deadlines () =
  List.iter (fun seconds ->
    let noted = State.note_rate_limit ~noted_at:10. ~retry_after:(Some seconds) State.empty in
    match rate_limit_after ~now:1000. noted with
    | Some (State.Unknown_scope_rate_limit { retry_after = None; _ }) -> ()
    | Some (State.Unknown_scope_rate_limit _) | None ->
        Alcotest.fail "invalid provider delay became usable")
    [Float.nan; Float.infinity; Float.neg_infinity; -1.; 0.]
;;

let test_rate_limit_delayed_observation_keeps_newer_hint () =
  let newer = State.note_rate_limit ~noted_at:20. ~retry_after:(Some 3.) State.empty in
  let delayed = State.note_rate_limit ~noted_at:10. ~retry_after:None newer in
  Alcotest.(check bool) "old response cannot replace newer expiry" true
    (Option.is_none (rate_limit_after ~now:23. delayed))
;;

(* A failed attempt names no time, so no clock ends it. *)
let test_failed_attempt_has_no_expiry () =
  let noted =
    State.note_failed_attempt ~noted_at:10. ~failure:State.Provider_timeout
      ~recorded_by:keeper_a State.empty
  in
  match (State.observe ~now:1e12 noted).State.failed_attempt with
  | Some (State.Failed_attempt { noted_at; failure = State.Provider_timeout; recorded_by = _ }) ->
      Alcotest.(check (float 0.)) "original observation retained" 10. noted_at
  | Some (State.Failed_attempt { failure = State.Server_error | State.Provider_capacity | State.Network_transient; _ })
  | None ->
      Alcotest.fail "a failed attempt was ended or rewritten by the clock"
;;

let test_failed_attempt_delayed_observation_keeps_newer () =
  let newer =
    State.note_failed_attempt ~noted_at:20. ~failure:State.Network_transient
      ~recorded_by:keeper_a State.empty
  in
  let delayed =
    State.note_failed_attempt ~noted_at:10. ~failure:State.Server_error
      ~recorded_by:keeper_b newer
  in
  match delayed.State.failed_attempt with
  | Some (State.Failed_attempt { noted_at; failure = State.Network_transient; recorded_by }) ->
      Alcotest.(check (float 0.)) "newer observation kept" 20. noted_at;
      Alcotest.(check bool) "an older failure does not take over the recorder" true
        (State.same_recorder recorded_by keeper_a)
  | Some (State.Failed_attempt { failure = State.Server_error | State.Provider_capacity | State.Provider_timeout; _ })
  | None ->
      Alcotest.fail "an older failure replaced a newer one"
;;

(* The Keeper that saw the candidate fail last is
   the recorder, because its next cycle is the one that tries it again. *)
let test_a_newer_failure_names_its_own_recorder () =
  let first =
    State.note_failed_attempt ~noted_at:10. ~failure:State.Provider_timeout
      ~recorded_by:keeper_a State.empty
  in
  let renewed =
    State.note_failed_attempt ~noted_at:20. ~failure:State.Server_error
      ~recorded_by:keeper_b first
  in
  match renewed.State.failed_attempt with
  | Some (State.Failed_attempt { noted_at; recorded_by; failure = _ }) ->
      Alcotest.(check (float 0.)) "the newer failure is held" 20. noted_at;
      Alcotest.(check bool) "it names the Keeper that saw it" true
        (State.same_recorder recorded_by keeper_b);
      Alcotest.(check bool) "not the earlier one" false
        (State.same_recorder recorded_by keeper_a)
  | None -> Alcotest.fail "the newer failure was dropped"
;;

(* The two observations answer different questions, so neither erases the
   other: a timeout noted after a hinted 429 must not take away the provider's
   time, and that time running out must not take away the timeout. *)
let test_a_rate_limit_and_a_failed_attempt_are_held_independently () =
  let both =
    State.empty
    |> State.note_rate_limit ~noted_at:10. ~retry_after:(Some 5.)
    |> State.note_failed_attempt ~noted_at:12. ~failure:State.Server_error ~recorded_by:keeper_a
  in
  Alcotest.(check bool) "the later failure keeps the hinted rate limit" true
    (Option.is_some (rate_limit_after ~now:14. both));
  let after_hint = State.observe ~now:15. both in
  Alcotest.(check bool) "the hint ends the rate limit" true
    (Option.is_none after_hint.State.rate_limit);
  Alcotest.(check bool) "the failed attempt outlives the hint" true
    (Option.is_some after_hint.State.failed_attempt);
  Alcotest.(check bool) "a cell with a failed attempt is not empty" false
    (State.is_empty after_hint)
;;

let with_overlapping_limits f =
  let module B = Runtime_candidate_backpressure in
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let note noted_at retry_after = B.note_rate_limit_at ~candidate ~noted_at ~retry_after in
  let check_rate label now expected =
    let pressure, _ = B.standing_evidence ~now ~candidate in
    let rate = function
      | None -> None
      | Some (B.Unknown_scope_rate_limit { noted_at; retry_after }) -> Some (noted_at, retry_after)
    in
    let from_walk = Option.bind (B.candidate_backpressure ~now ~candidate)
        (fun pressure -> rate pressure.B.rate_limit) in
    let check = Alcotest.(check (option (pair (float 0.) (option (float 0.))))) in
    check (label ^ " in standing") expected (rate pressure.rate_limit);
    check (label ^ " in walk") expected from_walk
  in
  f note check_rate (fun started_at -> B.note_candidate_success ~candidate ~started_at)
;;

let test_later_refusal_preserves_provider_wait () =
  with_overlapping_limits @@ fun note check_rate answer ->
  note 10. (Some 300.);
  note 11. (Some 2.);
  note 12. None;
  note 13. (Some 0.);
  check_rate "original deadline survives shorter and missing hints" 309. (Some (10., Some 300.));
  check_rate "fresh undated refusal remains at expiry" 310. (Some (13., None));
  answer 311.;
  check_rate "later success clears the refusal" 312. None
;;

let test_each_wait_keeps_its_start_boundary () =
  with_overlapping_limits @@ fun note check_rate answer ->
  note 10. (Some 300.);
  note 20. (Some 100.);
  note 30. (Some 10.);
  note 31. None;
  answer 20.;
  check_rate "only the oldest wait predates this success" 32. (Some (20., Some 100.));
  answer 21.;
  check_rate "third refusal still binds" 33. (Some (30., Some 10.));
  check_rate "its deadline is not extended" 40. (Some (31., None));
  answer 41.;
  note 19. (Some 300.);
  check_rate "delayed publication cannot undo the answer" 42. None
;;

let test_provider_wait_order () =
  with_overlapping_limits @@ fun note check_rate _ ->
  note 20. (Some 30.);
  note 10. (Some 60.);
  check_rate "delayed longer wait" 21. (Some (10., Some 60.));
  note 22. (Some 70.);
  note 22. (Some 20.);
  check_rate "equal observation times keep the later deadline" 23. (Some (22., Some 70.));
  check_rate "newer longer wait expires exactly" 92. None
;;

let test_late_answers_keep_the_clearing_boundary () =
  let module B = Runtime_candidate_backpressure in
  List.iter (fun late_start ->
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
    B.note_candidate_success ~candidate ~started_at:30.;
    (match late_start with
     | None -> B.note_unstarted_answer ~candidate
     | Some started_at -> B.note_candidate_success ~candidate ~started_at);
    B.note_rate_limit_at ~candidate ~noted_at:20. ~retry_after:(Some 300.);
    Alcotest.(check bool) "an earlier refusal stays cleared" true
      (Option.is_none (B.candidate_backpressure ~now:40. ~candidate));
    B.note_rate_limit_at ~candidate ~noted_at:30. ~retry_after:(Some 300.);
    Alcotest.(check bool) "a simultaneous refusal remains" true
      (Option.is_some (B.candidate_backpressure ~now:40. ~candidate)))
    [ Some 5.; None; Some Float.infinity; Some Float.neg_infinity; Some Float.nan ]
;;

let test_unknown_starts_keep_the_candidates_evidence () =
  let module B = Runtime_candidate_backpressure in
  List.iter (fun started_at ->
    let candidate = B.create_candidate ~binding:B.Official_client_binding in
    let noted_at = 10. and answered_at = 12. in
    B.note_rate_limit_at ~candidate ~noted_at ~retry_after:(Some 30.);
    B.note_failed_attempt_at ~candidate ~noted_at ~failure:B.Provider_timeout ~recorded_by:keeper_a;
    B.note_candidate_success_at ~candidate ~started_at ~answered_at;
    let pressure, answer = B.standing_evidence ~candidate ~now:answered_at in
    Alcotest.(check bool) "the answer is kept without claiming a start" true
      (match answer with
       | Some { started_at = None; at } -> Float.equal at answered_at
       | Some { started_at = Some _; _ } | None -> false);
    Alcotest.(check bool) "the failed attempt remains" true
      (Option.is_some pressure.failed_attempt);
    Alcotest.(check bool) "the provider wait remains" true (Option.is_some pressure.rate_limit);
    let held () = Option.is_some (B.candidate_backpressure ~candidate ~now:answered_at) in
    B.note_candidate_success_at ~candidate ~started_at:noted_at ~answered_at;
    Alcotest.(check bool) "the same start leaves the refusal in place" true (held ());
    let next = Float.succ noted_at in
    B.note_candidate_success_at ~candidate ~started_at:next ~answered_at;
    Alcotest.(check bool) "the first later start clears both" false (held ());
    B.note_rate_limit_at ~candidate ~noted_at:next ~retry_after:None;
    Alcotest.(check bool) "a refusal at the new start still counts" true (held ()))
    [ Float.infinity; Float.neg_infinity; Float.nan ]
;;

let test_rate_and_undated_floor_coexist () =
  let module B = Runtime_candidate_backpressure in
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let rates now = B.rate_limits ~now ~candidate
      |> List.map (fun (B.Unknown_scope_rate_limit { noted_at; retry_after }) -> noted_at, retry_after) in
  let check = Alcotest.(check (list (pair (float 0.) (option (float 0.))))) in
  B.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:(Some 10.);
  B.note_rate_limit_at ~candidate ~noted_at:11. ~retry_after:None;
  check "the Keeper sees both rest sources" [10., Some 10.; 11., None] (rates 12.);
  check "only the local floor remains" [11., None] (rates 20.);
  B.note_candidate_success_at ~candidate ~started_at:20. ~answered_at:21.;
  B.note_rate_limit_at ~candidate ~noted_at:22. ~retry_after:(Some 1.);
  check "a later refusal still holds" [22., Some 1.] (rates 22.);
  B.For_testing.reset ~candidate;
  let pressure, answer = B.standing_evidence ~candidate ~now:22. in
  Alcotest.(check bool) "the next fixture starts empty" true
    (Option.is_none pressure.rate_limit && Option.is_none answer);
  B.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:None;
  check "the next fixture can reuse earlier times" [10., None] (rates 10.)
;;

(* Two efforts of one model on one account, and a third that takes their place. *)
let test_a_new_candidate_keeps_what_its_model_was_told () =
  let module B = Runtime_candidate_backpressure in
  let cell () = B.create_candidate ~binding:B.Official_client_binding in
  let low = cell () and high = cell () and medium = cell () in
  B.note_rate_limit_at ~candidate:low ~noted_at:10. ~retry_after:(Some 300.);
  B.note_candidate_success_at ~candidate:high ~started_at:20. ~answered_at:21.;
  B.note_rate_limit_at ~candidate:high ~noted_at:30. ~retry_after:(Some 100.);
  B.note_failed_attempt_at ~candidate:high ~noted_at:31. ~failure:B.Server_error
    ~recorded_by:keeper_a;
  B.carry_rest ~from:[ low; high ] medium;
  let pressure, answered = B.standing_evidence ~now:40. ~candidate:medium in
  let rate =
    Option.map
      (fun (B.Unknown_scope_rate_limit { noted_at; retry_after }) -> (noted_at, retry_after))
      pressure.B.rate_limit
  in
  Alcotest.(check (option (pair (float 0.) (option (float 0.)))))
    "the wait that no later answer cleared" (Some (30., Some 100.)) rate;
  Alcotest.(check (option (float 0.))) "the last answer" (Some 21.)
    (Option.map (fun (answer : B.answered) -> answer.at) answered);
  Alcotest.(check bool) "and no failed attempt" true (Option.is_none pressure.B.failed_attempt);
  (* A save carries twice, and a call that the old candidate began can be answered in between. *)
  B.note_candidate_success_at ~candidate:high ~started_at:35. ~answered_at:36.;
  B.carry_rest ~from:[ low; high ] medium;
  Alcotest.(check bool) "nor a wait that was answered since" true
    (Option.is_none (B.candidate_backpressure ~now:40. ~candidate:medium))
;;

let test_late_answer_preserves_newer_retry_after () =
  let module Backpressure = Runtime_candidate_backpressure in
  let candidate =
    Backpressure.create_candidate ~binding:(Backpressure.Http_binding_unavailable "fixture")
  in
  let started_at = Backpressure.mark_attempt_started () in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 60.);
  Backpressure.note_candidate_success ~candidate ~started_at;
  let observed = Backpressure.candidate_backpressure ~now:started_at ~candidate in
  (match observed with
   | Some { rate_limit = Some (Backpressure.Unknown_scope_rate_limit { noted_at; retry_after }); _ } ->
     Alcotest.(check (option (float 0.))) "the concurrent hint remains" (Some 60.) retry_after;
     Backpressure.note_candidate_success ~candidate ~started_at:noted_at;
     Alcotest.(check bool) "an equal start cannot prove it came after the refusal" true
       (Option.is_some (Backpressure.candidate_backpressure ~now:started_at ~candidate));
     Backpressure.note_candidate_success ~candidate ~started_at:(noted_at +. 1.);
     Alcotest.(check bool) "a later attempt can clear the hint" true
       (Option.is_none (Backpressure.candidate_backpressure ~now:started_at ~candidate))
   | Some { rate_limit = None; _ } | None ->
     Alcotest.fail "the older answer erased the provider's Retry-After")
;;

(* The cell on a materialized candidate: each observation is held until its
   hint elapses or a success clears it; a success clears both. *)
let test_a_candidate_cell_holds_the_observation_until_success () =
  let candidate =
    Runtime_candidate_backpressure.create_candidate
      ~binding:(Runtime_candidate_backpressure.Http_binding_unavailable "fixture")
  in
  Alcotest.(check bool) "fresh cell observes nothing" true
    (Option.is_none
       (Runtime_candidate_backpressure.candidate_backpressure ~now:0. ~candidate));
  Runtime_candidate_backpressure.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:None;
  Alcotest.(check bool) "a no-hint rate limit is held" true
    (Option.is_some
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate));
  Runtime_candidate_backpressure.note_candidate_success_at ~candidate ~started_at:11. ~answered_at:12.;
  Alcotest.(check bool) "a success clears it" true
    (Option.is_none
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate));
  Runtime_candidate_backpressure.note_failed_attempt_at ~candidate ~noted_at:13.
    ~failure:Runtime_candidate_backpressure.Provider_timeout ~recorded_by:keeper_a;
  Runtime_candidate_backpressure.note_rate_limit_at ~candidate ~noted_at:14. ~retry_after:(Some 1.);
  Alcotest.(check bool) "a timeout is held after the rate-limit hint elapses" true
    (Option.is_some
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate));
  Runtime_candidate_backpressure.note_candidate_success_at ~candidate ~started_at:16. ~answered_at:17.;
  Alcotest.(check bool) "a success clears both" true
    (Option.is_none
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate))
;;

(* A 429 carrying [Retry-After: 0] names no wait, the same as a 429 with no
   hint: the cell holds it until the candidate answers, and the walk reads it
   for the throttle floor, not for a zero-second wait. *)
let test_a_zero_second_hint_holds_the_rate_limit_until_success () =
  let candidate =
    Runtime_candidate_backpressure.create_candidate
      ~binding:(Runtime_candidate_backpressure.Http_binding_unavailable "fixture")
  in
  Runtime_candidate_backpressure.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:(Some 0.);
  Alcotest.(check bool) "a zero-second hint is held like an unstated one" true
    (Option.is_some
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate));
  Runtime_candidate_backpressure.note_candidate_success_at ~candidate ~started_at:11. ~answered_at:12.;
  Alcotest.(check bool) "a success clears it" true
    (Option.is_none
       (Runtime_candidate_backpressure.candidate_backpressure ~now:1e12 ~candidate))
;;

(* Issue #58306: a raw HTTP 429 carrying a structured account-quota /
   budget-exhausted envelope (e.g. Mistral billing_api_budget_exhausted)
   must record account-scoped [Runtime_quota_window] exhaustion rather than
   candidate-only rate-limit backpressure, so siblings sharing the account
   also skip the exhausted account immediately. *)
let test_observe_http_error_promotes_429_budget_exhausted_to_hard_quota () =
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    let candidate =
      Runtime_candidate_backpressure.create_candidate
        ~binding:(Runtime_candidate_backpressure.Http_binding_unavailable "mistral-fixture")
    in
    let quota_scope =
      Runtime_quota_window.scope_of_credential ~provider_id:"mistral" None
    in
    let now = Unix.gettimeofday () in
    let err =
      Llm_provider.Http_error.HttpError
        { code = 429
        ; body =
            Llm_provider.Http_error.Received
              {|{"object":"error","type":"billing_api_budget_exhausted","code":"2303","message":"API budget exhausted"}|}
        ; retry_after_header = None
        }
    in
    Runtime_candidate_standing.observe_http_error ~now ~candidate ~quota_scope err;
    Alcotest.(check bool) "account quota window is marked exhausted" true
      (Runtime_quota_window.is_exhausted ~scope:quota_scope ~now);
    Alcotest.(check bool) "candidate cell was not downgraded to a soft rate limit" true
      (Option.is_none
         (Runtime_candidate_backpressure.candidate_backpressure ~now ~candidate));
    let dated_err =
      Llm_provider.Http_error.HttpError
        { code = 429
        ; body =
            Llm_provider.Http_error.Received
              {|{"object":"error","type":"billing_api_budget_exhausted","code":"2303","message":"API budget exhausted"}|}
        ; retry_after_header = Some 300.0
        }
    in
    Runtime_candidate_standing.observe_http_error ~now ~candidate ~quota_scope dated_err;
    Alcotest.(check (option (float 0.01))) "dated 429 account quota records stated reset"
      (Some (now +. 300.0))
      (Runtime_quota_window.active_until ~scope:quota_scope ~now))
;;

let test_http_quota_observations_distinguish_payment () =
  let module Window = Runtime_quota_window in
  let candidate =
    Runtime_candidate_backpressure.create_candidate
      ~binding:(Runtime_candidate_backpressure.Http_binding_unavailable "quota-fixture")
  in
  let scope = Window.scope_of_credential ~provider_id:"quota-fixture" None in
  let check code expected retry_after_header =
    Window.reset_for_testing ();
    let now = Unix.gettimeofday () in
    let body = Llm_provider.Http_error.Received {|{"error":{"code":"key_limit_exceeded"}}|} in
    Runtime_candidate_standing.observe_http_error ~now ~candidate ~quota_scope:scope
      (Llm_provider.Http_error.HttpError { code; body; retry_after_header });
    match Window.spent ~scope ~now with
    | Some { cause = Window.Refused source; rest } ->
      Alcotest.(check bool) "quota source" true (source = expected);
      (match rest, retry_after_header with
       | Window.Observed_until _, None -> ()
       | Window.Reset_stated at, Some delay ->
         Alcotest.(check (float 0.001)) "provider release" (now +. delay) at
       | Window.Observed_until _, Some _ | Window.Reset_stated _, None ->
         Alcotest.fail "changed a stated wait into an observation or vice versa")
    | Some { cause = Window.Usage_read; _ } | None -> Alcotest.fail "missing HTTP refusal"
  in
  Fun.protect ~finally:Window.reset_for_testing (fun () ->
    List.iter (fun wait ->
      check 402 Window.Payment_refused wait;
      List.iter (fun code -> check code Window.Provider_quota_refused wait) [400; 403; 422])
      [None; Some 60.])
;;

let test_credit_balance_exhausted_and_anthropic_prose_400 () =
  let module Window = Runtime_quota_window in
  let candidate =
    Runtime_candidate_backpressure.create_candidate
      ~binding:(Runtime_candidate_backpressure.Http_binding_unavailable "credit-fixture")
  in
  let scope = Window.scope_of_credential ~provider_id:"credit-fixture" None in
  let openai_body =
    Llm_provider.Http_error.Received
      {|{"error":{"type":"insufficient_quota","code":"credit_balance_exhausted","message":"Credit balance exhausted"}}|}
  in
  let anthropic_prose_400 =
    Llm_provider.Http_error.Received
      {|{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits."}}|}
  in
  Fun.protect ~finally:Window.reset_for_testing (fun () ->
    List.iter (fun code ->
      Window.reset_for_testing ();
      let now = Unix.gettimeofday () in
      Runtime_candidate_standing.observe_http_error ~now ~candidate ~quota_scope:scope
        (Llm_provider.Http_error.HttpError
           { code; body = openai_body; retry_after_header = None });
      match Window.spent ~scope ~now with
      | Some { cause = Window.Refused Window.Provider_quota_refused; rest = Window.Observed_until _ } ->
        ()
      | Some { cause = Window.Refused Window.Payment_refused | Window.Usage_read; _ }
      | Some { cause = Window.Refused Window.Provider_quota_refused; rest = Window.Reset_stated _ }
      | None ->
        Alcotest.failf "HTTP %d credit_balance_exhausted must record Provider_quota_refused" code)
      [ 400; 403; 422; 429 ];
    Window.reset_for_testing ();
    let now = Unix.gettimeofday () in
    Runtime_candidate_standing.observe_http_error ~now ~candidate ~quota_scope:scope
      (Llm_provider.Http_error.HttpError
         { code = 400; body = anthropic_prose_400; retry_after_header = None });
    Alcotest.(check bool) "Anthropic prose-only 400 does not exhaust quota window" false
      (Window.is_exhausted ~scope ~now);
    Alcotest.(check bool) "Anthropic prose-only 400 records no spent quota" true
      (Option.is_none (Window.spent ~scope ~now)))
;;

let () =
  Alcotest.run "runtime_candidate_backpressure"
    [ ( "candidate backpressure"
      , [ Alcotest.test_case "hint expires at provider boundary" `Quick
            test_rate_limit_hint_expires_exactly
        ; Alcotest.test_case "no synthetic expiry" `Quick
            test_rate_limit_without_hint_has_no_synthetic_expiry
        ; Alcotest.test_case "invalid hints remain unknown" `Quick
            test_rate_limit_invalid_hints_do_not_create_deadlines
        ; Alcotest.test_case "delayed observation retains newer hint" `Quick
            test_rate_limit_delayed_observation_keeps_newer_hint
        ; Alcotest.test_case "a failed attempt has no expiry" `Quick
            test_failed_attempt_has_no_expiry
        ; Alcotest.test_case "a delayed failed attempt keeps the newer one" `Quick
            test_failed_attempt_delayed_observation_keeps_newer
        ; Alcotest.test_case "a newer failure names its own recorder" `Quick
            test_a_newer_failure_names_its_own_recorder
        ; Alcotest.test_case "rate limit and failed attempt are independent" `Quick
            test_a_rate_limit_and_a_failed_attempt_are_held_independently
        ; Alcotest.test_case "late answer preserves newer Retry-After" `Quick
            test_late_answer_preserves_newer_retry_after
        ; Alcotest.test_case "later refusal preserves provider wait" `Quick
            test_later_refusal_preserves_provider_wait
        ; Alcotest.test_case "each wait keeps its start boundary" `Quick
            test_each_wait_keeps_its_start_boundary
        ; Alcotest.test_case "provider waits are ordered by end time" `Quick
            test_provider_wait_order
        ; Alcotest.test_case "late answers keep the clearing boundary" `Quick
            test_late_answers_keep_the_clearing_boundary
        ; Alcotest.test_case "unknown starts preserve candidate evidence" `Quick
            test_unknown_starts_keep_the_candidates_evidence
        ; Alcotest.test_case "provider deadline and local floor coexist" `Quick
            test_rate_and_undated_floor_coexist
        ; Alcotest.test_case "a new candidate keeps what its model was told" `Quick
            test_a_new_candidate_keeps_what_its_model_was_told
        ; Alcotest.test_case "a candidate cell holds the observation until success" `Quick
            test_a_candidate_cell_holds_the_observation_until_success
        ; Alcotest.test_case "a zero-second hint holds until success" `Quick
            test_a_zero_second_hint_holds_the_rate_limit_until_success
        ; Alcotest.test_case "HTTP 429 budget-exhausted promotes to account hard quota (#58306)" `Quick
            test_observe_http_error_promotes_429_budget_exhausted_to_hard_quota
        ; Alcotest.test_case "only HTTP 402 records a payment refusal" `Quick
            test_http_quota_observations_distinguish_payment
        ; Alcotest.test_case "credit_balance_exhausted marks quota across 400/403/422/429 while Anthropic prose-only 400 does not" `Quick
            test_credit_balance_exhausted_and_anthropic_prose_400
        ] )
    ]
;;
