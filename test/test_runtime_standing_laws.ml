(* The wired consumers of the extracted runtime standing laws (RFC
   quotas-says-who-works-what-is-usable-and-when-limits-free, D4, Layer R).
   [Runtime_candidate_backpressure_state] delegates cell transitions and
   expiry to [Runtime_standing_laws], and [Runtime_candidate_standing.order]
   places candidates by [Runtime_standing_laws.demotion_at].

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

let same_failure (s : S.attempt_failure) (l : L.attempt_failure) =
  match s, l with
  | S.Server_error, L.Server_error
  | S.Provider_capacity, L.Provider_capacity
  | S.Network_transient, L.Network_transient
  | S.Provider_timeout, L.Provider_timeout -> true
  | S.Server_error, (L.Provider_capacity | L.Network_transient | L.Provider_timeout)
  | S.Provider_capacity, (L.Server_error | L.Network_transient | L.Provider_timeout)
  | S.Network_transient, (L.Server_error | L.Provider_capacity | L.Provider_timeout)
  | S.Provider_timeout, (L.Server_error | L.Provider_capacity | L.Network_transient) -> false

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
      && same_failure failure f.fa_failure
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
  check int "4 attempt failures" 4 (List.length L.all_attempt_failures);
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

let test_wired_order_follows_demotion_classes () =
  let mk () = B.create_candidate ~binding:(B.Http_binding_unavailable "fixture") in
  let healthy = mk () in
  let failed_by_a = mk () in
  let failed_by_b = mk () in
  let rate_limited = mk () in
  let quota_limited = mk () in
  let quota_scope = Runtime_quota_window.scope_of_provider_row ~provider_id:"standing-laws-quota" in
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
  let scope = Runtime_quota_window.scope_of_provider_row ~provider_id:"mixed" in
  let check_case seconds floor at expected =
    let candidate = B.create_candidate ~binding:(B.Http_binding_unavailable "mixed") in
    B.note_rate_limit_at ~candidate ~noted_at:10. ~retry_after:(Some seconds);
    B.note_rate_limit_at ~candidate ~noted_at:11. ~retry_after:None;
    let rest_sec ~retry_after = Option.value retry_after ~default:floor in
    let reading = Runtime_standing.read_scope ~now:at ~key_missing:false ~scope in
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
  let scope = Runtime_quota_window.scope_of_provider_row ~provider_id:"race" in
  let keeper = S.keeper_recorder ~keeper_name:"owner" in
  let peer = S.keeper_recorder ~keeper_name:"peer" in
  let other = B.create_candidate ~binding:(B.Http_binding_unavailable "standby") in
  let now = base +. 60. in
  let reading = Runtime_standing.read_scope ~now ~key_missing:false ~scope in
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
        ; test_case "wired order follows demotion classes" `Quick
            test_wired_order_follows_demotion_classes
        ; test_case "overlapping waits expose the same standing and walk class" `Quick
            test_overlapping_wait_classification
        ; test_case "provider waits match all retained observations" `Quick
            test_wait_projection_after_publication
        ; test_case "mixed provider wait and local floor" `Quick test_undated_and_provider_wait
        ; test_case "ignore unusable observation times" `Quick test_bad_stamp_cannot_block
        ; test_case "a delayed failure cannot undo the clearing boundary"
            `Quick test_publish_after_answer
        ; test_case "the last answer is kept" `Quick test_the_last_answer_is_kept
        ] )
    ]
