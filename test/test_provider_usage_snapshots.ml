open Alcotest

module Usage = Runtime_provider_usage_window

let decode decoder json =
  match decoder (Yojson.Safe.from_string json) with
  | Ok report -> report
  | Error detail -> fail (Usage.decode_error_to_string detail)

let scope name = Runtime_quota_window.scope_of_credential ~provider_id:name None

let test_cap_removed_and_empty_report () =
  let scope = scope "snapshot_credit_lifecycle" in
  let cap = decode Usage.decode_openrouter_key
      {|{"data":{"limit":20,"limit_remaining":0}}|} in
  Usage.record ~scope ~observed_at:100. cap;
  let uncapped = decode Usage.decode_openrouter_key
      {|{"data":{"limit":null,"usage":21.5}}|} in
  Usage.record ~scope ~observed_at:101. uncapped;
  (match Usage.state ~scope with
   | Reported ({ window = { utilization = Usd { used; limit = None }; _ }; _ }, []) ->
       check (float 0.0001) "the removed cap leaves only uncapped USD use" 21.5 used
   | _ -> fail "old credit limit survived its removal");
  Usage.record ~scope ~observed_at:102.
    (decode Usage.decode_openrouter_key {|{"data":{"limit":null}}|});
  Usage.record ~scope ~observed_at:100.5 cap;
  match Usage.state ~scope with
  | Reported_no_windows { observed_at; source = Openrouter_key_read } ->
      check (float 0.) "empty report is retained and stale cap cannot return" 102. observed_at
  | _ -> fail "a removed cap returned or the empty report was lost"

let test_disabled_antigravity_bucket () =
  let scope = scope "snapshot_antigravity_lifecycle" in
  let report disabled = decode Usage.decode_antigravity_usage (Printf.sprintf
      {|{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"week","window":"weekly","remaining_fraction":0},{"id":"short","window":"5h","remaining_fraction":0,"disabled":%b}]}]}}}|}
      disabled) in
  Usage.record ~scope ~observed_at:100. (report false);
  Usage.record ~scope ~observed_at:101. (report true);
  match Usage.state ~scope with
  | Reported ({ window = { limit_id = Some "week"; _ }; _ }, []) -> ()
  | _ -> fail "disabled Antigravity bucket is still displayed"

(* 2026-01-01 00:00 UTC, the day the resets below are on. *)
let antigravity_day = 1_767_225_600.

let antigravity_bucket id window remaining reset =
  `Assoc
    [ "id", `String id; "window", `String window; "remaining_fraction", `Float remaining
    ; "reset_time", `String ("2026-01-01T" ^ reset ^ ":00:00Z") ]
;;

let antigravity_report groups =
  let groups = List.map (fun rows -> `Assoc [ "buckets", `List rows ]) groups in
  let data = `Assoc [ "groups", `List groups ] in
  let command = `Assoc [ "name", `String "usage"; "data", data ] in
  match Usage.decode_antigravity_usage
    (`Assoc [ "status", `String "SUCCESS"; "num_turns", `Int 0; "command", command ]) with
  | Ok r -> r
  | Error err -> fail (Usage.decode_error_to_string err)
;;

(* The answer lists its groups and nothing says how many there should be. One
   that leaves out the group spent before finds room for the account, and that
   group still waits for the reset it was given. *)
let test_a_left_out_group_keeps_its_reset () =
  let module Quota = Runtime_quota_window in
  let at hours = antigravity_day +. (hours *. 3600.) in
  let gemini remaining = [ antigravity_bucket "gemini-weekly" "weekly" remaining "04" ] in
  let both = antigravity_report [ gemini 0.; [ antigravity_bucket "3p-weekly" "weekly" 0. "06" ] ] in
  let gemini_only = antigravity_report [ gemini 0.5 ] in
  let third_party scope now =
    Runtime_provider_usage_limits.pool_reset ~now ~usage:(Usage.state ~scope)
      Runtime_schema.Antigravity_pool.Third_party in
  Quota.reset_for_testing ();
  Fun.protect ~finally:Quota.reset_for_testing @@ fun () ->
  let live = scope "left-out-group" in
  let read hours report =
    Usage.record_read ~scope:live ~asked_at:(at hours) ~observed_at:(at hours) report in
  read 0. both;
  check (option (float 0.)) "both groups spent rest the account" (Some (at 4.))
    (Quota.active_until ~scope:live ~now:(at 0.));
  read 1. gemini_only;
  check (option (float 0.)) "the listed group has room for the account" None
    (Quota.active_until ~scope:live ~now:(at 1.));
  check (option (float 0.)) "the group left out keeps its reset" (Some (at 6.))
    (third_party live (at 1.));
  check bool "and is read again" true (Usage.waits_for_room ~scope:live ~now:(at 1.));
  let restored = scope "left-out-group-replayed" in
  Usage.restore ~scope:restored ~now:(at 2.) [ at 0., both; at 1., gemini_only ];
  check (option (float 0.)) "a restart rests the account no longer than before" None
    (Quota.active_until ~scope:restored ~now:(at 2.));
  check (option (float 0.)) "a restart keeps the reset of the group" (Some (at 6.))
    (third_party restored (at 2.));
  read 2. (antigravity_report [ gemini 0.5; [ `Assoc [ "disabled", `Bool true ] ] ]);
  check (option (float 0.)) "a limit that is turned off waits for nothing" None
    (third_party live (at 2.))
;;

let test_antigravity_model_groups () =
  let module Quota = Runtime_quota_window in
  (* The opaque bucket ids sort across groups. *)
  let observed_at = antigravity_day in
  let hour = observed_at +. 3600. in
  let bucket = antigravity_bucket and report = antigravity_report in
  let weekly = bucket "x" "weekly" 0. "06" in
  let available = bucket "a" "weekly" 0.5 "04" in
  let short = bucket "z" "5h" 0. "01" in
  let check_until label expected groups =
    let scope = scope label in
    Usage.record ~scope ~observed_at (report groups);
    check bool label (Option.is_some expected) (Quota.is_exhausted ~scope ~now:observed_at);
    check (option (float 0.)) label expected (Quota.active_until ~scope ~now:observed_at)
  in
  Quota.reset_for_testing ();
  Fun.protect ~finally:Quota.reset_for_testing (fun () ->
    let blocked = [ [ weekly ]; [ available; short ] ] in
    check_until "one refusal per group" (Some hour) blocked;
    check_until "the first group to clear all its limits reopens the account"
      (Some (observed_at +. 4. *. 3600.))
      [ [ short; weekly ]; [ bucket "a" "weekly" 0. "04" ] ];
    check_until "one usable group" None [ [ weekly; short ]; [ available ] ];
    check_until "a disabled group cannot establish refusal" None
      [ [ weekly ]; [ `Assoc [ "disabled", `Bool true ] ] ];
    let undated = `Assoc
      [ "id", `String "u"; "window", `String "5h"; "remaining_fraction", `Float 0. ]
    in
    let missing_reset = report [ [ weekly ]; [ available; undated ] ] in
    let live = scope "groups-unknown-reset" and restored = scope "groups-unknown-replay" in
    Usage.record ~scope:live ~observed_at missing_reset;
    (match Quota.rest ~scope:live ~now:observed_at with
     | Some (Observed_until _) -> ()
     | None | Some (Reset_stated _) -> fail "one unknown reset leaves only an observation");
    Usage.restore ~scope:restored ~now:observed_at [ observed_at, missing_reset ];
    check bool "restart does not renew a missing reset" false
      (Quota.is_exhausted ~scope:restored ~now:observed_at);
    (* Old rows cannot supply a missing group. Indices from two reports
       that disagree on the number of groups cannot be combined either. *)
    let replay_mixed label model_group =
      let scope = scope label in
      let r = report [ [ weekly ]; [ short ] ] in
      let windows = match r.windows with
        | [ left; right ] -> [ left; { right with model_group } ]
        | _ -> fail "expected two model groups"
      in
      Usage.restore ~scope ~now:observed_at [ observed_at, { r with windows } ];
      check bool label false (Quota.is_exhausted ~scope ~now:observed_at)
    in
    replay_mixed "grouped and ungrouped" None;
    (match Usage.Model_group.of_position ~index:1 ~count:3 with
     | Some group -> replay_mixed "inconsistent group totals" (Some group)
     | None -> fail "invalid fixture group");
    let replay label now =
      let scope = scope label in
      Usage.restore ~scope ~now [ observed_at, report blocked ];
      Quota.rest ~scope ~now
    in
    check bool "restored until the first usable group" true
      (replay "groups-before-reset" (observed_at +. 1.) = Some (Quota.Reset_stated hour));
    check bool "the short limit has reset" true
      (Option.is_none (replay "groups-after-reset" hour)))

let test_sparse_codex_update () =
  let scope = scope "snapshot_codex_sparse" in
  let report json = decode Usage.decode_codex_rate_limits_updated json in
  Usage.record ~scope ~observed_at:100.
    (report {|{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300},"secondary":{"usedPercent":20,"windowDurationMins":10080}}}|});
  Usage.record ~scope ~observed_at:101.
    (report {|{"rateLimits":{"primary":null,"secondary":{"usedPercent":21,"windowDurationMins":10080}}}|});
  match Usage.state ~scope with
  | Reported ({ window = { kind = Five_hour; utilization = Percent 100; _ }; _ },
      [{ window = { kind = Seven_day; utilization = Percent 21; _ }; _ }]) -> ()
  | _ -> fail "sparse update erased an unstated window"

let test_mixed_sources_publish_only_accepted_windows () =
  let scope = scope "snapshot_mixed_source_acceptance" in
  let window id percent : Usage.window =
    { limit_id = Some id; model_group = None; kind = Five_hour; role = Gates_model_calls
    ; utilization = Percent percent; resets_at = None }
  in
  let report source windows : Usage.report = { source; windows } in
  let omitted = window "omitted" 10 in
  let held = window "shared" 80 in
  let foreign = window "foreign" 20 in
  Usage.record ~scope ~observed_at:100.
    (report Zai_quota_limit_read [omitted; window "shared" 10]);
  Usage.record ~scope ~observed_at:200.
    (report Codex_account_rate_limits_updated [held; foreign]);
  let observed = ref [] in
  Fun.protect
    ~finally:(fun () -> Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ()))
    (fun () ->
      Usage.set_record_observer (fun ~scope ~observed_at accepted ->
        (* These reads acquire the public store lock again: the sink must run
           after publication and outside the recording critical section. *)
        observed :=
          (observed_at, accepted, Usage.state ~scope, Usage.recorded_scopes ()) :: !observed);
      let first = window "new-b" 30 and second = window "new-a" 40 in
      Usage.record ~scope ~observed_at:150.
        (report Zai_quota_limit_read
           [window "shared" 99; first; second; window "new-b" 99]);
      let expected : Usage.scope_state =
        Reported
          ({ window = foreign; source = Codex_account_rate_limits_updated; observed_at = 200. },
           [ { window = second; source = Zai_quota_limit_read; observed_at = 150. }
           ; { window = first; source = Zai_quota_limit_read; observed_at = 150. }
           ; { window = held; source = Codex_account_rate_limits_updated; observed_at = 200. }
           ])
      in
      (match !observed with
       | [(150., accepted, snapshot, scopes)] ->
         check bool "sink keeps accepted input order and the first duplicate" true
           (accepted = report Zai_quota_limit_read [first; second]);
         check bool "sink reads the already-published mixed-source state" true
           (snapshot = expected && List.mem scope scopes)
       | _ -> fail "accepted mixed-source report was not observed exactly once");
      Usage.record ~scope ~observed_at:140. (report Zai_quota_limit_read [omitted]);
      Usage.record ~scope ~observed_at:150. (report Zai_quota_limit_read [window "new-a" 99]);
      Usage.record ~scope ~observed_at:150.
        (report Claude_code_rate_limit_event [window "new-b" 99]);
      check int "stale source and equal-time window reports never reach the sink" 1
        (List.length !observed);
      check bool "own omission stays retired and newer other-source windows survive" true
        (Usage.state ~scope = expected))

let test_empty_reports_distinguish_unseen_and_reported_scopes () =
  let sparse_scope = scope "snapshot_empty_sparse_scope" in
  let complete_scope = scope "snapshot_empty_complete_scope" in
  let observed = ref [] in
  Fun.protect
    ~finally:(fun () -> Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ()))
    (fun () ->
      Usage.set_record_observer (fun ~scope ~observed_at report ->
        observed := (scope, observed_at, report) :: !observed);
      Usage.record ~scope:sparse_scope ~observed_at:100.
        { source = Codex_account_rate_limits_updated; windows = [] };
      check bool "empty sparse update is still unreported" true
        (Usage.state ~scope:sparse_scope = Not_reported_since_start);
      check bool "empty sparse update does not register a scope" false
        (List.mem sparse_scope (Usage.recorded_scopes ()));
      check int "empty sparse update has no durable observation" 0 (List.length !observed);
      let empty : Usage.report = { source = Openrouter_key_read; windows = [] } in
      Usage.record ~scope:complete_scope ~observed_at:101. empty;
      check bool "empty complete report registers the scope" true
        (List.mem complete_scope (Usage.recorded_scopes ()));
      check bool "empty complete report keeps its observation time" true
        (Usage.state ~scope:complete_scope =
           Reported_no_windows { source = Openrouter_key_read; observed_at = 101. });
      check bool "empty complete report reaches the observer" true
        (!observed = [complete_scope, 101., empty]))

let test_quota_rest_uses_accepted_source_snapshot () =
  let scope = scope "snapshot_accepted_quota_source" in
  let window id : Usage.window =
    { limit_id = Some id; model_group = None; kind = Five_hour; role = Gates_model_calls
    ; utilization = Percent 100; resets_at = None }
  in
  let foreign = window "foreign" and own = window "own" in
  let report source windows : Usage.report = { source; windows } in
  let observed = ref [] in
  Runtime_quota_window.reset_for_testing ();
  Fun.protect
    ~finally:(fun () ->
      Usage.set_record_observer (fun ~scope:_ ~observed_at:_ _ -> ());
      Runtime_quota_window.reset_for_testing ())
    (fun () ->
      Usage.record ~scope ~observed_at:200.
        (report Codex_account_rate_limits_updated [foreign]);
      Usage.set_record_observer (fun ~scope ~observed_at accepted ->
        observed :=
          (accepted.windows, Runtime_quota_window.is_exhausted ~scope ~now:observed_at,
           Usage.state ~scope) :: !observed);
      Usage.record ~scope ~observed_at:100.
        (report Zai_quota_limit_read [foreign]);
      check bool "a newer foreign window cannot rest the accepted source" false
        (Runtime_quota_window.is_exhausted ~scope ~now:100.);
      Usage.record ~scope ~observed_at:101.
        (report Zai_quota_limit_read [own]);
      check bool "an accepted own window rests the scope" true
        (Runtime_quota_window.is_exhausted ~scope ~now:101.);
      Runtime_quota_window.note_succeeded ~scope;
      Usage.record ~scope ~observed_at:100. (report Zai_quota_limit_read [own]);
      Usage.record ~scope ~observed_at:101. (report Zai_quota_limit_read [own]);
      check bool "rejected old and equal reports do not restore cleared rest" false
        (Runtime_quota_window.is_exhausted ~scope ~now:101.);
      Usage.record ~scope ~observed_at:102. (report Zai_quota_limit_read []);
      let foreign_state : Usage.scope_state =
        Reported ({ window = foreign; source = Codex_account_rate_limits_updated;
                    observed_at = 200. }, [])
      in
      match List.rev !observed with
      | [([], false, first); ([held], true, _); ([], false, last)] ->
        check bool "the sink sees rest after acceptance and before notification" true
          (held = own);
        check bool "empty acceptance and revocation retain only the foreign window" true
          (first = foreign_state && last = foreign_state)
      | _ -> fail "quota rest, accepted reports and observed snapshots diverged")

let test_retraction_before_older_acceptance_converges () =
  let in_order = scope "snapshot_retraction_in_order" in
  let out_of_order = scope "snapshot_retraction_out_of_order" in
  let cap = decode Usage.decode_openrouter_key
      {|{"data":{"limit":20,"limit_remaining":5}}|} in
  let retracted = decode Usage.decode_openrouter_key
      {|{"data":{"limit":null}}|} in
  Usage.record ~scope:in_order ~observed_at:100. cap;
  Usage.record ~scope:in_order ~observed_at:200. retracted;
  Usage.record ~scope:out_of_order ~observed_at:200. retracted;
  Usage.record ~scope:out_of_order ~observed_at:100. cap;
  let expected : Usage.scope_state =
    Reported_no_windows { source = Openrouter_key_read; observed_at = 200. }
  in
  check bool "in-order and out-of-order retraction converge on the same state" true
    (Usage.state ~scope:in_order = expected
     && Usage.state ~scope:out_of_order = expected)

let () =
  run "provider usage snapshots"
    [ "account lifecycle",
      [ test_case "removed credit cap and empty report" `Quick test_cap_removed_and_empty_report
      ; test_case "disabled Antigravity bucket" `Quick test_disabled_antigravity_bucket
      ; test_case "Antigravity group limits and reset" `Quick test_antigravity_model_groups
      ; test_case "a group left out of an answer keeps its reset" `Quick
          test_a_left_out_group_keeps_its_reset
      ; test_case "sparse Codex update" `Quick test_sparse_codex_update
      ; test_case "mixed sources publish accepted windows before observing" `Quick
          test_mixed_sources_publish_only_accepted_windows
      ; test_case "empty reports distinguish unseen and reported scopes" `Quick
          test_empty_reports_distinguish_unseen_and_reported_scopes
      ; test_case "quota rest uses the accepted source snapshot" `Quick
          test_quota_rest_uses_accepted_source_snapshot
      ; test_case "retraction arriving before older acceptance converges" `Quick
          test_retraction_before_older_acceptance_converges ] ]
