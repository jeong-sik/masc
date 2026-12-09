open Alcotest

let test_rank_contract () =
  check int "blocked" 3 Health_status.(rank (of_string "blocked"));
  check int "error" 3 Health_status.(rank (of_string "error"));
  check int "timeout" 3 Health_status.(rank (of_string "timeout"));
  check int "degraded" 2 Health_status.(rank (of_string "degraded"));
  check int "stale" 2 Health_status.(rank (of_string "stale"));
  check int "warning" 2 Health_status.(rank (of_string "warning"));
  check int "unavailable" 2 Health_status.(rank (of_string "unavailable"));
  check int "unknown" 2 Health_status.(rank (of_string "unknown"));
  check int "warming" 1 Health_status.(rank (of_string "warming"));
  check int "snapshot_not_ready" 1 Health_status.(rank (of_string "snapshot_not_ready"));
  check int "ok" 0 Health_status.(rank (of_string "ok"))

let test_max_string_canonicalizes_through_ssot () =
  check string "stronger right" "timeout" (Health_status.max_string "warning" "timeout");
  check string "tie keeps left canonical" "blocked" (Health_status.max_string "blocked" "error");
  (* An undeclared word is not the explicit "unknown": it is preserved
     verbatim as [Unrecognized] at the worst rank, so a future grade reads
     as itself and outranks ok instead of folding to "unknown". *)
  check string "unrecognized word beats ok and keeps its spelling" "new_status"
    (Health_status.max_string "ok" "new_status");
  check string "explicit unknown stays unknown" "unknown"
    (Health_status.max_string "ok" "unknown");
  check int "unrecognized ranks with the worst rung" 3
    (Health_status.rank (Health_status.of_string "brand_new_word"))

(* Every status word the producers in #27560 emit. `of_string_opt` answering
   [None] means that module speaks a vocabulary this type never declared, so
   the value lands on [Unknown] and its severity is whatever [Unknown] ranks —
   not what the producer meant. Adding a producer word without deciding where
   it belongs breaks this list. *)
let producer_vocabulary =
  [ (* channel_gate_metrics.health_of_counts now returns Health_status.t, so
       these words come back out of to_string rather than being spelled by
       hand. They stay listed because the wire still carries them and a reader
       decoding an older payload must land where the producer meant. *)
    "idle", Some Health_status.Idle
  ; "healthy", Some Health_status.Ok
  ; "failing", Some Health_status.Error
  ; "degraded", Some Health_status.Degraded
    (* keeper_reaction_ledger: the fleet summary reader turns an
       unrecognized word into unavailable, so this one is decided. *)
  ; "empty", Some Health_status.Ok
    (* server_dashboard_http_runtime_info, likewise typed now. *)
  ; "reachable", Some Health_status.Ok
  ; "no_http_runtimes", Some Health_status.Idle
  ; "unreachable", Some Health_status.Unavailable
    (* schedule_runner_status *)
  ; "stale", Some Health_status.Stale
  ]
;;

(* [Idle] and [Ok] both rank 0, so neither reads as trouble, but they are not
   the same fact: [Ok] says work happened and succeeded, [Idle] says none
   arrived. Collapsing them would let a dead channel read as a working one. *)
let test_idle_is_not_ok () =
  check bool "idle and ok are distinct" false
    (Health_status.equal Health_status.Idle Health_status.Ok);
  check int "idle is not at risk" 0 (Health_status.rank Health_status.Idle);
  check bool "idle needs no operator" false
    (Health_status.requires_operator_action Health_status.Idle)
;;

let test_producer_vocabulary_membership () =
  List.iter
    (fun (raw, expected) ->
      Alcotest.(check bool)
        (Printf.sprintf "%s recognized" raw)
        (Option.is_some expected)
        (Option.is_some (Health_status.of_string_opt raw)))
    producer_vocabulary
;;

let test_failing_outranks_degraded () =
  (* The producer ladder puts `failing` (no successes, or >=50%% errors) above
     `degraded`. Before `failing` was declared here both ranked 2. *)
  Alcotest.(check bool)
    "failing is more severe than degraded"
    true
    (Health_status.rank (Health_status.of_string "failing")
     > Health_status.rank (Health_status.of_string "degraded"))
;;

let test_initializing_is_not_at_risk () =
  (* server_dashboard_http_core and operator_digest both emit "initializing"
     as workspace_health. Undeclared, it fell to Unknown, which ranks 2 — the
     same rung as Degraded — so a booting workspace ranked as a troubled one
     (#27560). *)
  Alcotest.(check bool)
    "a booting workspace is not at risk"
    false
    (Health_status.rank (Health_status.of_string "initializing") >= 2);
  Alcotest.(check bool)
    "initializing and warming are the same rung"
    true
    (Health_status.of_string "initializing" = Health_status.of_string "warming")
;;

(* Keeper_reaction_ledger keeps "read it and found nothing" ([Summary_empty])
   apart from "could not reach it" ([Summary_unavailable]). The fleet health
   reader in server_routes_http_runtime_health_fleet folds an unrecognized
   status into source_unavailable, which drives both storage_status and
   work_status to "unavailable", so an undeclared "empty" erased the producer's
   own distinction and a quiet fleet read as unreachable (#27560). *)
let test_empty_ledger_is_not_unreachable () =
  Alcotest.(check bool)
    "an empty ledger is not at risk"
    false
    (Health_status.rank (Health_status.of_string "empty") >= 2);
  Alcotest.(check bool)
    "empty and unavailable stay different statuses"
    false
    (Health_status.equal
       (Health_status.of_string "empty")
       (Health_status.of_string "unavailable"))
;;

let test_unknown_word_is_distinguishable () =
  Alcotest.(check bool)
    "an undeclared word is not an explicit unknown"
    true
    (Health_status.of_string_opt "no_such_health_word" = None
     && Health_status.of_string_opt "unknown" = Some Health_status.Unknown)
;;

let () =
  run "Health_status"
    [
      ( "rank",
        [
          test_case "rank contract" `Quick test_rank_contract;
          test_case "an empty ledger is not unreachable" `Quick
            test_empty_ledger_is_not_unreachable;
          test_case "max string" `Quick test_max_string_canonicalizes_through_ssot;
        ] );
      ( "producer vocabulary",
        [
          test_case "membership is declared" `Quick test_producer_vocabulary_membership;
          test_case "failing outranks degraded" `Quick test_failing_outranks_degraded;
          test_case "initializing is not at risk" `Quick
            test_initializing_is_not_at_risk;
          test_case "undeclared word is distinguishable" `Quick
            test_unknown_word_is_distinguishable;
          test_case "idle is not ok" `Quick test_idle_is_not_ok;
        ] );
    ]
