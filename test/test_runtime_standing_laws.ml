(* The wired consumers of the extracted runtime standing laws (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free, D4, Layer R).
   [Runtime_candidate_backpressure_state] delegates cell transitions and
   expiry to [Runtime_standing_laws], and [Runtime_candidate_standing.order]
   places candidates by [Runtime_standing_laws.demotion_at] and the extracted stable order.

   A materialized candidate also keeps overlapping provider waits. The tests
   below check the wired cell transitions (including rounding boundaries
   where [noted_at +. retry_after] rounds in IEEE-754 float64), candidate
   ordering against the laws, overlapping provider waits, and last-answer
   retention. *)
open Alcotest

module L = Runtime_standing_laws
module S = Runtime_candidate_backpressure_state
module B = Runtime_candidate_backpressure
module Standing = Runtime_candidate_standing

let lt a b = Float.compare a b < 0

let base = 1_700_000_000.0

let retry_ends ~at retry_after =
  Option.map (( +. ) at) (Keeper_runtime_failure_route.usable_retry_after retry_after)

let same_cell (o : S.candidate_backpressure) (l : (float, string) L.cell) =
  let rate =
    match o.rate_limit, l.c_rate with
    | None, None -> true
    | Some (S.Unknown_scope_rate_limit { noted_at; retry_after }), Some r ->
      Float.equal noted_at r.rl_noted_at
      && Option.equal Float.equal (retry_ends ~at:noted_at retry_after) r.rl_retry_ends
    | Some _, None | None, Some _ -> false
  in
  let failed =
    match o.failed_attempt, l.c_failed with
    | None, None -> true
    | Some (S.Failed_attempt { noted_at; failure; recorded_by }), Some f ->
      Float.equal noted_at f.fa_noted_at
      && failure = f.fa_failure
      && String.equal (S.recorder_keeper_name recorded_by) f.fa_recorded_by
    | Some _, None | None, Some _ -> false
  in
  rate && failed

let floor_sec = 3.0

let rest_sec ~retry_after =
  match retry_after with
  | Some seconds -> Float.max seconds 1.0
  | None -> floor_sec

let test_enumerations () =
  let names = List.map B.attempt_failure_to_wire_name L.all_attempt_failures in
  check (list string) "attempt failure wire names"
    [ "network_transient"; "provider_capacity"; "provider_timeout"; "server_error" ]
    (List.sort String.compare names);
  List.iter2 (fun failure name ->
    check bool name true (B.attempt_failure_of_wire_name name = Some failure))
    L.all_attempt_failures names;
  check bool "unknown failure" true (B.attempt_failure_of_wire_name "other" = None);
  check int "8 causes" 8 (List.length L.all_causes);
  check int "5 states" 5 (List.length L.all_states);
  check int "3 classes" 3 (List.length L.all_demotions);
  check int "2 until owners" 2 (List.length L.all_until_bys)

(* When [noted_at +. retry_after] rounds in IEEE-754 float64, the old
   [now -. noted_at >= retry_after] check disagreed with [L.observe] at
   [now = noted_at +. retry_after]. Wiring [S.observe] to [L.observe] makes
   both drop the rate limit at the exact same instant. *)
let test_rounding_boundary_matches_laws () =
  let noted_at = base in
  let wait = 0.1 in
  let ends = noted_at +. wait in
  check bool "fixture exercises a rounding sum where ends -. noted_at < wait" true
    (Float.compare (ends -. noted_at) wait < 0);
  let state = S.note_rate_limit ~noted_at ~retry_after:(Some wait) S.empty in
  let laws = L.note_rate_limit lt noted_at (Some ends) L.empty_cell in
  let before = Float.pred ends in
  check bool "before ends: both retain" true
    (same_cell (S.observe ~now:before state) (L.observe lt before laws));
  check bool "at ends: both drop" true
    (same_cell (S.observe ~now:ends state) (L.observe lt ends laws));
  check bool "at ends: state rate_limit is None" true
    (Option.is_none (S.observe ~now:ends state).S.rate_limit);
  check bool "no-op observe preserves physical identity" true
    (S.observe ~now:before state == state)

let test_order_observes_each_occurrence_once () =
  let first = B.create_candidate ~binding:B.Official_client_binding in
  let second = B.create_candidate ~binding:B.Official_client_binding in
  let rows = [ "a", first; "b", second; "a", first; "again", second ] in
  let reads = ref [] in
  let record side (id, _) = reads := (side, id) :: !reads in
  let ordered =
    Standing.order ~now:base
      ~policy:(Standing.Keeper_walk { start = Standing.Every_mark_demotes; rest_sec })
      ~quota_scope_of:(fun row -> record "scope" row; None)
      ~candidate_backpressure_of:(fun row -> record "cell" row; Some (snd row))
      rows
  in
  check (list string) "occurrences keep their order" (List.map fst rows) (List.map fst ordered);
  check (list (pair string string)) "one observation per occurrence, in order"
    (List.concat_map (fun (id, _) -> [ "scope", id; "cell", id ]) rows)
    (List.rev !reads)
;;

let test_wired_order_follows_demotion_classes () =
  let mk () = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let healthy = mk () in
  let failed_by_a = mk () in
  let failed_by_b = mk () in
  let rate_limited = mk () in
  let quota_limited = mk () in
  let quota_scope = Runtime_quota_window.scope_of_credential ~provider_id:"standing-laws-quota" None in
  let keeper_a = S.keeper_recorder ~keeper_name:"a" in
  let keeper_b = S.keeper_recorder ~keeper_name:"b" in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    B.note_failed_attempt ~candidate:failed_by_a ~failure:S.Provider_timeout ~recorded_by:keeper_a;
    B.note_failed_attempt ~candidate:failed_by_b ~failure:S.Server_error ~recorded_by:keeper_b;
    B.note_rate_limit_at ~candidate:rate_limited ~noted_at:base ~retry_after:(Some 30.);
    Runtime_quota_window.note_exhausted ~scope:quota_scope
      ~source:Runtime_quota_window.Provider_quota_refused ~resets_at:(base +. 60.);
    let candidates =
      [ "quota", quota_limited, Some quota_scope
      ; "rate", rate_limited, None
      ; "failed_a", failed_by_a, None
      ; "failed_b", failed_by_b, None
      ; "healthy", healthy, None
      ]
    in
    let order ~now start =
      Standing.order ~now ~policy:(Standing.Keeper_walk { start; rest_sec })
        ~quota_scope_of:(fun (_, _, scope) -> scope)
        ~candidate_backpressure_of:(fun (_, cand, _) -> Some cand)
        candidates
      |> List.map (fun (id, _, _) -> id)
    in
    check (list string) "Every_mark_demotes places Not_demoted, Failed_without_rest, Told_to_rest"
      [ "healthy"; "failed_a"; "failed_b"; "quota"; "rate" ]
      (order ~now:(base +. 10.) Standing.Every_mark_demotes);
    check (list string) "Fresh_walk_by a keeps own failed mark undemoted, demotes peer and rests"
      [ "failed_a"; "healthy"; "failed_b"; "quota"; "rate" ]
      (order ~now:(base +. 10.) (Standing.Fresh_walk_by keeper_a));
    check (list string) "after rate limit ends, rate returns to Not_demoted while quota still rests"
      [ "rate"; "healthy"; "failed_a"; "failed_b"; "quota" ]
      (order ~now:(base +. 30.) Standing.Every_mark_demotes);
    check (list string) "after quota reset passes, quota returns to Not_demoted in declared order"
      [ "quota"; "rate"; "healthy"; "failed_a"; "failed_b" ]
      (order ~now:(base +. 60.) Standing.Every_mark_demotes))

let test_overlapping_wait_classification () =
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let healthy = B.create_candidate ~binding:(B.Http_binding_unavailable "healthy") in
  let note at retry_after = B.note_rate_limit_at ~candidate ~noted_at:at ~retry_after in
  note 10. (Some 300.);
  note 11. (Some 2.);
  (* Classify each still-binding refusal with the extracted cell transition.
     The dispatcher and standing must both see the older wait at t=14. *)
  let held = L.note_rate_limit lt 10. (retry_ends ~at:10. (Some 300.)) L.empty_cell in
  let walks =
    [ "every mark demotes", Standing.Every_mark_demotes
    ; "fresh walk by a", Standing.Fresh_walk_by (S.keeper_recorder ~keeper_name:"a")
    ]
  in
  List.iter (fun now ->
    let evidence, _ = B.standing_evidence ~now ~candidate in
    let expected = L.observe lt now held in
    check bool "projected provider evidence" true (same_cell evidence expected);
    let expected_order =
      if Float.compare now 310. < 0 then [ "healthy"; "limited" ] else [ "limited"; "healthy" ]
    in
    List.iter (fun (name, start) ->
      let actual_order =
        Standing.order ~now ~policy:(Standing.Keeper_walk { start; rest_sec })
          ~quota_scope_of:(fun _ -> None)
          ~candidate_backpressure_of:(fun (_, cand) -> Some cand)
          [ "limited", candidate; "healthy", healthy ]
        |> List.map fst
      in
      check (list string) name expected_order actual_order)
      walks)
    [12.; 14.; 309.; 310.]
;;

(* Compare the compacted frontier with retaining every refusal. This
   oracle neither sorts nor prunes. It observes candidates only after the
   last sampled time and includes equal stamps and equal deadlines. *)
let test_wait_projection_after_publication () =
  let samples = [10., 300.; 10., 2.; 11., 2.; 11., 299.; 12., 40.; 13., 4.] in
  let run entries start =
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "frontier") in
    let note (noted_at, seconds) =
      B.note_rate_limit_at ~candidate ~noted_at ~retry_after:(Some seconds) in
    let a, b, c = entries in
    note a; note b;
    B.note_candidate_success ~candidate ~started_at:start;
    note c;
    List.iter (fun now ->
      let expected = List.fold_left (fun best (at, seconds) ->
          let deadline = at +. seconds in
          if at < start || now >= deadline then best
          else Some (Option.fold ~none:deadline ~some:(Float.max deadline) best))
          None [a; b; c] in
      let observed, _ = B.standing_evidence ~now ~candidate in
      let actual = match observed.rate_limit with
        | Some (B.Unknown_scope_rate_limit { noted_at; retry_after = Some seconds }) ->
          Some (noted_at +. seconds)
        | None | Some (B.Unknown_scope_rate_limit { retry_after = None; _ }) -> None in
      check (option (float 0.)) "latest binding deadline" expected actual)
      [14.; 17.; 52.; 309.; 310.]
  in
  List.iter (fun a -> List.iter (fun b -> List.iter (fun c ->
      List.iter (run (a, b, c)) [9.; 10.; 11.; 12.; 13.; 14.])
      samples) samples) samples

let test_undated_and_provider_wait () =
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"mixed" None in
  let check_case seconds floor at expected =
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "mixed") in
    B.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:(Some seconds);
    B.note_rate_limit_at ~candidate ~noted_at:11. ~retry_after:None;
    let rest_sec ~retry_after = Option.value retry_after ~default:floor in
    let reading = Runtime_standing.read_scope ~now:at ~credential:Runtime_standing.Usable ~scope in
    let row, _ = Runtime_standing.runtime ~now:at ~rest_sec reading candidate in
    let wire (t, owner) = t, (match owner with L.By_provider -> "provider" | L.By_masc -> "masc") in
    let check_end = check (option (pair (float 0.) string)) in
    check_end "later release and owner" expected (Option.map wire row.st_until);
    check_end "account reports the same wait" expected
      (Option.bind (Runtime_standing.account ~now:at reading [row])
         (fun s -> Option.map wire s.L.st_until));
    let wake = if at < 10. +. seconds then Some (10. +. seconds) else Option.map fst expected in
    check (option (float 0.)) "wake when a visible field expires" wake
      (Runtime_standing.next_change ~now:at ~rest_sec ~scope candidate);
    let split = Standing.split_exact ~now:at ~quota_scope_of:(fun _ -> None)
        ~candidate_backpressure_of:(fun _ -> Some candidate) ["path"] in
    check (list (pair string (float 0.))) "provider hold has its own deadline"
      (if at < 10. +. seconds then ["path", 10. +. seconds] else []) split.held
  in
  check_case 10. 60. 12. (Some (71., "masc"));
  check_case 10. 60. 20. (Some (71., "masc"));
  check_case 10. 60. 71. None;
  check_case 61. 60. 12. (Some (71., "provider"));
  check_case 62. 60. 12. (Some (72., "provider"))

let test_path_release_and_changes () =
  let module Q = Runtime_quota_window in
  let rest_sec = Standing.rate_limit_rest_sec in
  let floor = rest_sec ~retry_after:None in
  let make id =
    Q.scope_of_credential ~provider_id:id None, B.create_candidate ~binding:B.Official_client_binding
  in
  let scope, candidate = make "scope-tie" in
  let ends = base +. floor in
  B.note_rate_limit_at ~noted_at:base ~candidate ~retry_after:None;
  Q.note_exhausted ~scope ~resets_at:ends ~source:Q.Provider_quota_refused;
  let release = Standing.path_release ~now:base ~scope ~candidate in
  let reading = Runtime_standing.read_scope ~now:base ~credential:Runtime_standing.Usable ~scope in
  let row, _ = Runtime_standing.runtime ~now:base ~rest_sec reading candidate in
  check bool "provider scope wins equal local floor" true (release = Some (ends, L.By_provider));
  check bool "Quotas agrees" true (release = row.st_until);
  check bool "tie ends exactly" true (Standing.path_release ~now:ends ~scope ~candidate = None);
  let scope, candidate = make "local-scope-tie" in
  let cap = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  Q.note_observed_exhausted_at ~scope ~now:base ~source:Q.Payment_refused;
  B.note_rate_limit_at ~noted_at:base ~candidate ~retry_after:(Some cap);
  let release = Standing.path_release ~now:base ~scope ~candidate in
  let reading = Runtime_standing.read_scope ~now:base ~credential:Runtime_standing.Usable ~scope in
  let row, _ = Runtime_standing.runtime ~now:base ~rest_sec reading candidate in
  check bool "local quota wins equal provider rate" true
    (release = Some (base +. cap, L.By_masc) && release = row.st_until);
  let overlapping id seconds =
    let scope, candidate = make id in
    B.note_rate_limit_at ~candidate ~noted_at:base ~retry_after:(Some seconds);
    B.note_rate_limit_at ~candidate ~noted_at:base ~retry_after:None;
    let provider = base +. seconds in
    let early, late = Float.min provider ends, Float.max provider ends in
    let owner = if provider < ends then L.By_masc else L.By_provider in
    let change now = Standing.next_path_change ~now ~scope ~candidate in
    let release now = Standing.path_release ~now ~scope ~candidate in
    check (option (float 0.)) "first expiry" (Some early) (change base);
    check bool "last expiry sets the owner" true (release base = Some (late, owner));
    check (option (float 0.)) "later expiry" (Some late) (change early);
    check bool "still held" true (release early = Some (late, owner));
    check bool "fully released" true (release late = None && change late = None)
  in
  overlapping "shorter" 0.1;
  overlapping "longer" (floor +. 1.)

let test_consistent_evidence () =
  let module Q = Runtime_quota_window in
  let module R = Runtime_credential_refusal in
  let scope = Q.scope_of_credential ~provider_id:"one-observation" None in
  let candidate = B.create_candidate ~binding:B.Official_client_binding in
  let recorded_by = B.keeper_recorder ~keeper_name:"one-observation" in
  B.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:(Some 5.);
  B.note_rate_limit_at ~candidate ~noted_at:11. ~retry_after:None;
  B.note_failed_attempt_at ~candidate ~noted_at:11. ~failure:B.Provider_timeout ~recorded_by;
  let answer = ref true in
  let rest_sec ~retry_after =
    if !answer then begin
      answer := false;
      B.note_candidate_success_at ~candidate ~started_at:12. ~answered_at:13.
    end;
    Option.value retry_after ~default:10.
  in
  let read = Runtime_standing.reader ~now:13. ~rest_sec in
  let prior = read ~scope ~credential:Runtime_standing.Usable candidate in
  check bool "the answer arrived during the read" false !answer;
  check bool "one row still has the original failure and no later answer" true
    (Option.is_some prior.failed_attempt && Option.is_none prior.last_answered);
  check bool "provider time and later floor come from that observation" true
    (prior.rate_limit = Some (B.Unknown_scope_rate_limit { noted_at = 10.; retry_after = Some 5. })
     && prior.standing.st_until = Some (21., L.By_masc));
  let next = Runtime_standing.reader ~now:13. ~rest_sec ~scope ~credential:Runtime_standing.Usable candidate in
  check bool "next response sees clearing and answer together" true
    (next.standing.st_state = L.Verified && next.failed_attempt = None && next.rate_limit = None
     && next.last_answered = Some { B.started_at = Some 12.; at = 13. });
  Q.note_observed_exhausted_at ~now:14. ~scope ~source:Q.Payment_refused;
  R.note_refused ~scope ~at:14. R.Credential_rejected;
  let read = Runtime_standing.reader ~now:15. ~rest_sec in
  let first = read ~scope ~credential:Runtime_standing.Usable candidate in
  Q.note_succeeded_at ~scope ~answered_at:15.;
  R.note_answered_at ~scope ~answered_at:15.;
  let sibling = B.create_candidate ~binding:B.Official_client_binding in
  let second = read ~scope ~credential:Runtime_standing.No_key sibling in
  check bool "shared quota evidence" true
    (Option.is_some first.quota_rest && first.quota_rest = second.quota_rest);
  check bool "per-runtime key state, and no call dates a missing key" true
    (first.standing.st_cause = Some L.Cause_credential && first.account_fact_noted_at = Some 14.
     && second.standing.st_cause = Some L.Cause_key_missing && second.account_fact_noted_at = None);
  R.note_refused ~scope ~at:16. R.Every_request_refused;
  let current = Runtime_standing.reader ~now:16. ~rest_sec ~scope ~credential:Runtime_standing.Usable sibling in
  check bool "a new response sees a refused request without claiming a credential failure" true
    (current.quota_rest = None && current.account_fact_noted_at = Some 16.
     && current.standing.st_cause = Some L.Cause_request)

(* An account can hold several facts, each noted at its own time. The date
   shown beside a cause is that cause's own, so a later fact of another kind
   does not make an older one read as new. *)
let test_a_blocked_account_is_dated_by_the_cause_it_names () =
  let module Q = Runtime_quota_window in
  let module R = Runtime_credential_refusal in
  let scope = Q.scope_of_credential ~provider_id:"dated-fact" None in
  let refuse source now () = Q.note_observed_exhausted_at ~now ~scope ~source in
  let read_spent now () = Q.note_read_without_reset_at ~now ~scope in
  let refused refusal at () = R.note_refused ~scope ~at refusal in
  List.iter
    (fun (label, notes, cause, noted_at) ->
       Q.reset_for_testing ();
       R.note_answered ~scope;
       List.iter (fun note -> note ()) notes;
       let reading = Runtime_standing.read_scope ~now:20. ~credential:Runtime_standing.Usable ~scope in
       let unseen = { L.st_state = L.Unverified; st_cause = None; st_until = None } in
       let standing = Runtime_standing.account ~now:20. reading [ unseen ] in
       check bool (label ^ ": cause") true
         (Option.bind standing (fun standing -> standing.L.st_cause) = cause);
       check (option (float 0.)) (label ^ ": date") noted_at
         (Runtime_standing.account_fact_noted_at reading))
    [ "nothing noted", [], None, None
    ; "a payment refusal", [ refuse Q.Payment_refused 14. ], Some L.Cause_payment, Some 14.
    ; ( "a payment refusal, then a spent usage read"
      , [ refuse Q.Payment_refused 14.; read_spent 15. ]
      , Some L.Cause_payment
      , Some 14. )
    ; ( "a quota refusal, then a spent usage read"
      , [ refuse Q.Provider_quota_refused 14.; read_spent 15. ]
      , Some L.Cause_window
      , Some 15. )
    ; ( "a spent usage read, then a quota refusal"
      , [ read_spent 14.; refuse Q.Provider_quota_refused 15. ]
      , Some L.Cause_window
      , Some 15. )
    ; ( "a refused credential, then a payment refusal"
      , [ refused R.Credential_rejected 14.; refuse Q.Payment_refused 15. ]
      , Some L.Cause_credential
      , Some 14. )
    ; ( "a refused smallest request"
      , [ refused R.Every_request_refused 14. ]
      , Some L.Cause_request
      , Some 14. )
    ; ( "a request refused without a reason"
      , [ refused R.Refused_without_reason 14. ]
      , None
      , None )
    ]

let test_split_reads_once () =
  let c = B.create_candidate ~binding:(B.Http_binding_unavailable "snapshot") in
  let observed = ref 0 and scoped = ref 0 in
  let read () =
    Standing.split_exact ~now:12.
      ~quota_scope_of:(fun _ -> incr scoped; None)
      ~candidate_backpressure_of:(fun _ -> incr observed; Some c)
      ["candidate"] in
  B.note_rate_limit_at ~candidate:c ~noted_at:11. ~retry_after:None;
  let split = read () in
  check (list string) "a local floor remains callable" ["candidate"] split.resting;
  check int "one account observation for both decisions" 1 !scoped;
  check int "one candidate observation for both decisions" 1 !observed;
  B.note_rate_limit_at ~candidate:c ~noted_at:11. ~retry_after:(Some 20.);
  let split = read () in
  check (list (pair string (float 0.))) "new provider evidence holds the next walk"
    ["candidate", 31.] split.held

let test_read_cannot_reopen_an_older_floor () =
  List.iter (fun read ->
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "expiry") in
    let note noted_at retry_after = B.note_rate_limit_at ~candidate ~noted_at ~retry_after in
    let rate now = fst (B.standing_evidence ~candidate ~now) |> fun b -> b.rate_limit in
    note 11. (Some 1.);
    if read then (
      check bool "no provider wait at expiry" true (Option.is_none (rate 12.));
      check bool "asking about the expiry does not end the wait before it" true
        (Option.is_some (rate 11.)));
    note 10. None;
    check bool "a delayed undated refusal cannot reopen the old floor" true
      (Option.is_none (rate 13.));
    note 10. (Some 30.);
    check bool "an older binding deadline is still respected" true
      (match rate 13. with
       | Some (B.Unknown_scope_rate_limit { noted_at = 10.; retry_after = Some 30. }) -> true
       | _ -> false);
    note 11. None;
    check bool "equal-stamp undated evidence can set its own floor" true
      (match rate 40. with
       | Some (B.Unknown_scope_rate_limit { noted_at = 11.; retry_after = None }) -> true
       | _ -> false))
    [false; true]
;;

let test_bad_stamp_cannot_block () =
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "invalid") in
  let recorded_by = S.keeper_recorder ~keeper_name:"recorder" in
  List.iter (fun noted_at ->
    B.note_failed_attempt_at ~candidate ~noted_at ~failure:S.Server_error ~recorded_by;
    B.note_rate_limit_at ~candidate ~noted_at ~retry_after:(Some 30.);
    check bool "no permanent mark" true
      (Option.is_none (B.candidate_backpressure ~now:base ~candidate)))
    [Float.infinity; Float.neg_infinity; Float.nan]

let test_publish_after_answer () =
  let scope = Runtime_quota_window.scope_of_credential ~provider_id:"race" None in
  let keeper = S.keeper_recorder ~keeper_name:"owner" in
  let peer = S.keeper_recorder ~keeper_name:"peer" in
  let other = B.create_candidate ~binding:(B.Http_binding_unavailable "standby") in
  let now = base +. 60. in
  let reading = Runtime_standing.read_scope ~now ~credential:Runtime_standing.Usable ~scope in
  let order candidate =
    Standing.order ~now ~policy:(Standing.Keeper_walk { start = Standing.Fresh_walk_by peer; rest_sec })
      ~quota_scope_of:(fun _ -> None)
      ~candidate_backpressure_of:(fun (_, value) -> Some value)
      ["primary", candidate; "standby", other] |> List.map fst in
  let primary = ["primary"; "standby"] and standby = ["standby"; "primary"] in
  let check_one delay latest fail_at =
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "primary") in
    let submit () =
      B.note_failed_attempt_at ~noted_at:fail_at ~candidate
        ~failure:S.Provider_timeout ~recorded_by:keeper in
    if not delay then submit ();
    B.note_candidate_success ~candidate ~started_at:(base +. 30.);
    (match latest with
     | None -> B.note_unstarted_answer ~candidate
     | Some started_at -> B.note_candidate_success ~candidate ~started_at);
    if delay then submit ();
    let fresh = fail_at >= base +. 30. in
    check (list string) "next peer walk" (if fresh then standby else primary) (order candidate);
    let row, answer = Runtime_standing.runtime ~now ~rest_sec reading candidate in
    check bool "answer still observed" true (Option.is_some answer);
    check bool "same observation on the runtime screen" true
      (row.st_state = if fresh then L.Blocked else L.Verified);
    let account = Runtime_standing.account ~now reading [row] in
    check bool "same account classification" true
      (Option.map (fun s -> s.L.st_state) account = Some row.st_state)
  in
  List.iter (fun late ->
    List.iter (fun failure ->
      check_one false late failure; check_one true late failure)
      [base +. 20.; base +. 30.; base +. 40.])
    [None; Some (base +. 5.)]

let test_result_clock_across_publications () =
  let module Q = Runtime_quota_window in
  let module R = Runtime_credential_refusal in
  let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "result") in
  let scope = Q.scope_of_credential ~provider_id:"result" None in
  let publish now = Standing.observe_at ~now ~candidate:(Some candidate) ~quota_scope:(Some scope) in
  let last () =
    let _, answered = B.standing_evidence ~candidate ~now:35. in
    Option.map (fun (a : B.answered) -> a.at) answered in
  let refusal at = publish at (Standing.Credential_refused { noted_at = at }) in
  let hard at = publish at (Standing.Hard_quota { source = Q.Payment_refused; resets_at = None }) in
  hard 30.; refusal 30.;
  let until = Q.rest ~scope ~now:30. in
  check bool "a refusal rests this account" true (Option.is_some until);
  hard 5.; refusal 5.;
  publish 20. (Standing.Answered { started_at = Some 10. });
  publish 15. (Standing.Answered { started_at = None });
  check (option (float 0.)) "newer credential refusal remains" (Some 30.) (R.refused_at ~scope);
  check bool "the observed rest is unchanged" true (Q.rest ~scope ~now:30. = until);
  check (option (float 0.)) "a late unstarted answer is older" (Some 20.) (last ());
  publish 35. (Standing.Answered { started_at = None });
  check bool "new answer retires an observed rest" true (Option.is_none (Q.rest ~scope ~now:35.));
  check bool "new answer retires an older refusal" true (Option.is_none (R.refused_at ~scope));
  let sibling = Q.scope_of_credential ~provider_id:"result" None in
  publish 32. (Standing.Answered { started_at = Some 31. });
  R.note_refused ~scope:sibling ~at:34. R.Credential_rejected;
  Q.note_observed_exhausted_at ~scope:sibling ~now:34. ~source:Q.Payment_refused;
  check bool "a delayed refusal on the same account cannot reappear" true
    (Option.is_none (R.refused_at ~scope));
  check bool "a delayed undated refusal cannot reappear" true
    (Option.is_none (Q.rest ~scope ~now:35.));
  hard 35.; refusal 35.;
  check bool "the account answer wins an exact tie" true
    (Option.is_none (Q.rest ~scope ~now:35.) && Option.is_none (R.refused_at ~scope));
  check (option (float 0.)) "older answer cannot become the last answer" (Some 35.) (last ());
  let limit now =
    Standing.observe_http_error ~now ~candidate ~quota_scope:scope
      (Llm_provider.Http_client.HttpError
         { code = 429; body = Llm_provider.Http_client.Received "{}"; retry_after_header = Some 90. })
  in
  limit 29.;
  check bool "a delayed HTTP refusal cannot reinstate the hold" true
    (Option.is_none (B.candidate_backpressure ~now:35. ~candidate));
  limit 31.;
  check (option (float 0.)) "a same-start refusal uses the original clock" (Some 121.)
    (Standing.stated_until ~now:35. ~quota_scope_of:(fun () -> Some scope)
       ~candidate_backpressure_of:(fun () -> Some candidate) ())

let test_scope_lifetime () =
  let module Q = Runtime_quota_window in
  let module R = Runtime_credential_refusal in
  let materialize () = Q.scope_of_key_file "/fixtures/two-rows" in
  let sibling = materialize () in
  let answer () =
    let scope = materialize () in
    R.note_answered_at ~scope ~answered_at:40.;
    Q.note_succeeded_at ~scope ~answered_at:40.
  in
  answer ();
  Gc.full_major ();
  let scope = sibling in
  let note now =
    R.note_refused ~scope ~at:now R.Credential_rejected;
    Q.note_observed_exhausted_at ~scope ~now ~source:Q.Payment_refused
  in
  note 39.;
  check bool "a live sibling retains both boundaries" true
    (Option.is_none (R.refused ~scope) && Option.is_none (Q.rest ~scope ~now:40.));
  let saved = R.For_testing.snapshot () in
  R.note_answered_at ~scope ~answered_at:60.;
  R.For_testing.restore saved;
  note 41.;
  check (option (float 0.)) "restoring the clock admits the next refusal"
    (Some 41.) (R.refused_at ~scope);
  check bool "a genuinely newer refusal rests the scope" true
    (Option.is_some (Q.rest ~scope ~now:41.));
  Q.note_exhausted ~scope ~source:Q.Payment_refused ~resets_at:100.;
  Q.note_succeeded_at ~scope ~answered_at:50.;
  check (option (float 0.)) "a provider reset survives the answer"
    (Some 100.) (Q.active_until ~scope ~now:51.);
  R.note_answered ~scope;
  ignore (Q.rest ~scope ~now:100.)

let test_the_last_answer_is_kept () =
  let cell =
    L.empty_cell
    |> L.note_answered lt (Some 0.0) 1.0
    |> L.note_answered lt None 2.0
  in
  match cell.L.c_success with
  | Some { L.an_started_at = None; an_at } -> check (float 0.0) "latest answer" 2.0 an_at
  | Some { L.an_started_at = Some _; an_at = _ } | None ->
    fail "the latest answer is the unstarted one"

let () =
  run "runtime_standing_laws"
    [ ( "laws"
      , [ test_case "enumerations" `Quick test_enumerations
        ; test_case "rounding boundary matches laws" `Quick test_rounding_boundary_matches_laws
        ; test_case "one observation per candidate occurrence" `Quick
            test_order_observes_each_occurrence_once
        ; test_case "wired order follows demotion classes" `Quick
            test_wired_order_follows_demotion_classes
        ; test_case "overlapping waits expose the same standing and walk class" `Quick
            test_overlapping_wait_classification
        ; test_case "provider waits match all retained observations" `Quick
            test_wait_projection_after_publication
        ; test_case "mixed provider wait and local floor" `Quick test_undated_and_provider_wait
        ; test_case "path release and intermediate expiries" `Quick test_path_release_and_changes
        ; test_case "one response uses consistent candidate and scope evidence" `Quick
            test_consistent_evidence
        ; test_case "a blocked account is dated by the cause it names" `Quick
            test_a_blocked_account_is_dated_by_the_cause_it_names
        ; test_case "one read per exact candidate" `Quick test_split_reads_once
        ; test_case "a read cannot revive delayed rate evidence" `Quick test_read_cannot_reopen_an_older_floor
        ; test_case "ignore unusable observation times" `Quick test_bad_stamp_cannot_block
        ; test_case "a delayed failure cannot undo the clearing boundary"
            `Quick test_publish_after_answer
        ; test_case "a delayed outcome keeps the original clock" `Quick test_result_clock_across_publications
        ; test_case "an active sibling keeps the shared clock" `Quick test_scope_lifetime
        ; test_case "the last answer is kept" `Quick test_the_last_answer_is_kept
        ] )
    ]
