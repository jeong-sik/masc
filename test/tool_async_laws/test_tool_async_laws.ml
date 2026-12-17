open Alcotest
open Tool_async_laws

let phase_name = function
  | Prepared -> "prepared"
  | Create_requested -> "create_requested"
  | Created _ -> "created"
  | Start_requested _ -> "start_requested"
  | Running _ -> "running"
  | Exited _ -> "exited"
  | Cancelled_before_start _ -> "cancelled_before_start"
  | Cancelled_unconfirmed_launch -> "cancelled_unconfirmed_launch"
;;

let output_name = function
  | No_outputs -> "none"
  | Complete_outputs -> "complete"
  | Unavailable_outputs -> "unavailable"
;;

let phases =
  [ Prepared
  ; Create_requested
  ; Created "job"
  ; Start_requested "job"
  ; Running "job"
  ; Exited ("job", 0)
  ; Cancelled_before_start (Some "job")
  ; Cancelled_before_start None
  ; Cancelled_unconfirmed_launch
  ]
;;

let outputs = [ No_outputs; Complete_outputs; Unavailable_outputs ]

let test_readiness_truth_table () =
  List.iter
    (fun phase ->
       List.iter
         (fun output ->
            let expected =
              match phase, output with
              | Exited _, (Complete_outputs | Unavailable_outputs) -> true
              | Running _, Unavailable_outputs -> true
              | (Cancelled_before_start _ | Cancelled_unconfirmed_launch), No_outputs -> true
              | Prepared, _ | Create_requested, _ | Created _, _ | Start_requested _, _ -> false
              | Running _, (No_outputs | Complete_outputs) -> false
              | Exited _, No_outputs -> false
              | (Cancelled_before_start _ | Cancelled_unconfirmed_launch),
                (Complete_outputs | Unavailable_outputs) -> false
            in
            check bool (phase_name phase ^ "/" ^ output_name output) expected
              (result_ready phase output))
         outputs)
    phases
;;

let test_launch_and_terminal_decisions () =
  check bool "fresh Prepared launches" true (decide_start Prepared false = Launch_prepared);
  check bool "cancelled Prepared reconciles" true (decide_start Prepared true = Reconcile_existing);
  List.iter
    (fun phase -> check bool (phase_name phase ^ " never launches") true
        (decide_start phase false = Reconcile_existing))
    [ Exited ("job", 0); Cancelled_before_start (Some "job"); Cancelled_before_start None
    ; Cancelled_unconfirmed_launch ]
;;

let test_phase_equality_and_transitions () =
  check bool "exact Exited self transition" true
    (phase_transition String.equal Int.equal (Exited ("job", 0)) (Exited ("job", 0)));
  check bool "different exit code is not self transition" false
    (phase_transition String.equal Int.equal (Exited ("job", 0)) (Exited ("job", 1)));
  check bool "same handle starts" true
    (phase_transition String.equal Int.equal (Created "job") (Start_requested "job"));
  check bool "different handle cannot start" false
    (phase_transition String.equal Int.equal (Created "job") (Start_requested "other"));
  check bool "running exit preserves handle" true
    (phase_transition String.equal Int.equal (Running "job") (Exited ("job", 7)));
  check bool "terminal cannot return to running" false
    (phase_transition String.equal Int.equal (Exited ("job", 0)) (Running "job"));
  check bool "unconfirmed launch can be cancelled" true
    (phase_transition String.equal Int.equal (Start_requested "job") Cancelled_unconfirmed_launch)
;;

let () =
  run "Tool_async_laws"
    [ "extracted-laws",
      [ test_case "readiness_truth_table" `Quick test_readiness_truth_table
      ; test_case "launch_and_terminal_decisions" `Quick test_launch_and_terminal_decisions
      ; test_case "phase_equality_and_transitions" `Quick test_phase_equality_and_transitions
      ]
    ]
