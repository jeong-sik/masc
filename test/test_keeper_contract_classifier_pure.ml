(** Pure-function unit tests for [Keeper_contract_classifier].

    Covers the actionable-signal label mapper and
    [classify_actionable_signal] precedence (unclaimed_tasks >
    completion_authority_rejection > board_activity). *)

open Masc
module KCC = Keeper_contract_classifier

(* Helper to build a [world_observation] with named fields. *)
let make_obs ?(rejections = 0) ?(cancellations = 0) ~tasks ~board ()
  : KCC.world_observation =
  {
    unclaimed_task_count = tasks;
    board_activity_count = board;
    completion_authority_rejection_count = rejections;
    task_cancellation_count = cancellations;
  }

let signal_testable : KCC.actionable_signal Alcotest.testable =
  Alcotest.testable
    (fun fmt s -> Format.fprintf fmt "%s" (KCC.actionable_signal_label s))
    ( = )

let check_signal label expected actual =
  Alcotest.check signal_testable label expected actual

(* ── classify_actionable_signal: precedence ───────────────────────────── *)

let test_classify_unclaimed_wins_over_board () =
  let o = make_obs ~tasks:1 ~board:5 () in
  check_signal "tasks beat board" KCC.Has_unclaimed_tasks
    (KCC.classify_actionable_signal o)

let test_classify_board_signal () =
  let o = make_obs ~tasks:0 ~board:1 () in
  check_signal "board signal" KCC.Has_board_activity
    (KCC.classify_actionable_signal o)

let test_classify_completion_authority_rejection () =
  let o = make_obs ~tasks:0 ~board:1 ~rejections:1 () in
  check_signal
    "completion authority rejection is separate from board"
    KCC.Has_completion_authority_rejection
    (KCC.classify_actionable_signal o)

let test_classify_none () =
  let o = make_obs ~tasks:0 ~board:0 () in
  check_signal "no signal" KCC.No_actionable_signal
    (KCC.classify_actionable_signal o)

(* ── runner ──────────────────────────────────────────────────────────── *)

(* A turn woken only by a cancellation of a Task this Keeper authored had no
   count of its own, and cancellations are deliberately excluded from Board
   activity because no Board post backs them. The receipt therefore recorded
   "no_actionable_signal" for a turn that ran precisely because of one. *)
let test_classify_cancellation_alone_is_actionable () =
  check_signal "cancellation alone" KCC.Has_task_cancellation
    (KCC.classify_actionable_signal
       (make_obs ~tasks:0 ~board:0 ~cancellations:1 ()))

let test_classify_cancellation_outranks_board () =
  check_signal "cancellation > board" KCC.Has_task_cancellation
    (KCC.classify_actionable_signal
       (make_obs ~tasks:0 ~board:3 ~cancellations:1 ()))

let test_classify_rejection_outranks_cancellation () =
  check_signal "rejection > cancellation" KCC.Has_completion_authority_rejection
    (KCC.classify_actionable_signal
       (make_obs ~tasks:0 ~board:0 ~rejections:1 ~cancellations:1 ()))

let () =
  Alcotest.run "Keeper_contract_classifier_pure"
    [
      ( "classify_actionable_signal precedence",
        [
          Alcotest.test_case "tasks > board" `Quick
            test_classify_unclaimed_wins_over_board;
          Alcotest.test_case "board signal" `Quick test_classify_board_signal;
          Alcotest.test_case "completion authority rejection" `Quick
            test_classify_completion_authority_rejection;
          Alcotest.test_case "cancellation alone is actionable" `Quick
            test_classify_cancellation_alone_is_actionable;
          Alcotest.test_case "cancellation > board" `Quick
            test_classify_cancellation_outranks_board;
          Alcotest.test_case "rejection > cancellation" `Quick
            test_classify_rejection_outranks_cancellation;
          Alcotest.test_case "no signal" `Quick test_classify_none;
        ] );
    ]
