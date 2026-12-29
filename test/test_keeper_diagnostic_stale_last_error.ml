(** Regression: keeper diagnostics must not manufacture [last_error] from the
    display-oriented proactive reason after the dead workspace-agent projection
    is removed. Keeper health is derived from keeper-owned runtime evidence. *)

open Masc

let now_ts = 1_781_100_000.0

let member key json =
  match json with
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let meta_with_persisted_reason ~last_turn_ts =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String "stalekeeper"
        ; "trace_id", `String "trace-stalekeeper"
        ; "last_proactive_outcome", `String "error"
        ; ( "last_proactive_reason"
          , `String "unified:error:Tool retry budget exhausted after 2/2 retries" )
        ; "last_proactive_ts", `Float (now_ts -. 300.0)
        ; "last_turn_ts", `Float last_turn_ts
        ; "total_turns", `Int 5
        ; "proactive_count_total", `Int 5
        ])
  with
  | Ok meta -> meta
  | Error error -> Alcotest.failf "meta_of_json_fixture failed: %s" error
;;

let reading ?(failure = Keeper_registry.No_failure_observed) phase =
  Some { Keeper_registry.Lifecycle_reading.phase; failure }
;;

let diagnostic ?failure ~phase ~last_turn_ts () =
  Keeper_status_runtime.keeper_diagnostic_json
    ~meta:(meta_with_persisted_reason ~last_turn_ts)
    ~lifecycle:(reading ?failure phase)
    ~reply:Reply_not_read
    ~now_ts
;;

let test_proactive_reason_is_not_reclassified_as_error () =
  let row =
    diagnostic ~phase:Keeper_state_machine.Running ~last_turn_ts:(now_ts -. 120.0) ()
  in
  Alcotest.(check bool)
    "display reason is not an error authority"
    true
    (member "last_error" row = Some `Null)
;;

let test_running_keeper_uses_keeper_health_evidence () =
  let row =
    diagnostic ~phase:Keeper_state_machine.Running ~last_turn_ts:(now_ts -. 120.0) ()
  in
  Alcotest.(check bool)
    "running keeper is healthy"
    true
    (member "health_state" row = Some (`String "healthy"))
;;

let test_stopped_keeper_is_offline () =
  let row =
    diagnostic ~phase:Keeper_state_machine.Stopped ~last_turn_ts:(now_ts -. 120.0) ()
  in
  Alcotest.(check bool)
    "stopped keeper is offline"
    true
    (member "health_state" row = Some (`String "offline"))
;;

(* Health is computed from the phase and the failure observation together,
   so a Running phase with an observation reads failing. *)
let test_health_follows_the_failure_observation () =
  let health ?failure phase =
    member "health_state"
      (diagnostic ?failure ~phase ~last_turn_ts:(now_ts -. 120.0) ())
  in
  let failing = Keeper_registry.Failure_observed { since = Some (now_ts -. 60.0) } in
  Alcotest.(check bool)
    "running with a failure observation is failing"
    true
    (health ~failure:failing Keeper_state_machine.Running = Some (`String "failing"));
  Alcotest.(check bool)
    "a stopped phase wins over a failure observation"
    true
    (health ~failure:failing Keeper_state_machine.Stopped = Some (`String "offline"))
;;


let test_startup_ends_after_the_staleness_threshold () =
  let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc [
      "name", `String "startup-policy"; "trace_id", `String "startup-policy-trace";
      "activation_mode", `String "autonomous"; "created_at", `String "1970-01-01T00:01:40Z";
      "total_turns", `Int 0; "proactive_count_total", `Int 0]) with
    | Ok meta -> meta | Error detail -> Alcotest.fail detail in
  let read now_ts = Keeper_status_runtime.keeper_diagnostic_json
      ~meta ~lifecycle:(reading Keeper_state_machine.Running) ~reply:Reply_not_read ~now_ts in
  let last = read 220.0 and after = read (Float.next_after 220.0 infinity) in
  Alcotest.(check bool) "the threshold itself is still startup" true
    (member "quiet_reason" last = Some (`String "startup"));
  Alcotest.(check bool) "the next instant is a Keeper that never started" true
    (member "quiet_reason" after = Some (`String "never_started"));
  Alcotest.(check bool) "health does not read the clock" true
    (member "health_state" last = member "health_state" after)
;;

let () =
  Alcotest.run
    "keeper_diagnostic_stale_last_error"
    [ ( "keeper-owned diagnostic evidence"
      , [ Alcotest.test_case "startup ends after the staleness threshold" `Quick
            test_startup_ends_after_the_staleness_threshold
        ; Alcotest.test_case
            "health follows the failure observation"
            `Quick
            test_health_follows_the_failure_observation
        ; Alcotest.test_case
            "proactive reason is not reclassified as error"
            `Quick
            test_proactive_reason_is_not_reclassified_as_error
        ; Alcotest.test_case
            "running keeper uses keeper health evidence"
            `Quick
            test_running_keeper_uses_keeper_health_evidence
        ; Alcotest.test_case
            "stopped keeper is offline"
            `Quick
            test_stopped_keeper_is_offline
        ] )
    ]
;;
