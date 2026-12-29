(** test_keeper_typed_labels — label uniqueness for the keeper-side ADTs
    landed by the bloodflow restoration plan.

    Step 15 (partial): catches the silent regression where two
    constructors of the same ADT collapse to the same string label. A
    label collision would cause Otel_metric_store dimensions to merge across
    distinct semantic states, hiding the very signal these ADTs were
    introduced to make legible.

    Coverage:
    - [Keeper_turn_fsm.cancel_reason] (4 variants, Step 4a)
    - [Keeper_turn_fsm.failure_reason] (6 variants, Step 4a)
    - [Keeper_turn_fsm.turn_state]     (10 variants, Step 4a)
    - [Keeper_contract_classifier.actionable_signal] (4 variants, Step 6a)
    - [Keeper_profile_load_failure_site.t] typed metric labels
*)

open Masc

(* ── Helpers ─────────────────────────────────────────────────── *)

(** Returns the duplicate labels in a list, or [] if all unique. *)
let duplicates labels =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun s ->
      let dup = Hashtbl.mem seen s in
      Hashtbl.replace seen s ();
      dup)
    labels

(* ── Keeper_turn_fsm.cancel_reason ───────────────────────────── *)

let all_cancel_reasons : Keeper_turn_fsm.cancel_reason list =
  [
    Cancelled_supervisor_stop;
    Cancelled_external;
    Cancelled_provider_timeout;
    Cancelled_input_required;
  ]

let test_cancel_reason_labels_unique () =
  let labels =
    List.map Keeper_turn_fsm.cancel_reason_label all_cancel_reasons
  in
  Alcotest.(check (list string))
    "no duplicate cancel_reason labels" [] (duplicates labels)

(* ── Keeper_turn_fsm.failure_reason ──────────────────────────── *)

let all_failure_reasons : Keeper_turn_fsm.failure_reason list =
  [
    Failure_runtime_unavailable { base = "x"; resolved = None };
    Failure_provider_error { kind = "k"; detail = "d" };
    Failure_receipt_lost { primary_error = "e"; fallback_path = None };
    Failure_runtime_error "msg";
    Failure_unexpected_exception { exn = "exn"; backtrace = None };
  ]

let test_failure_reason_labels_unique () =
  let labels =
    List.map Keeper_turn_fsm.failure_reason_label all_failure_reasons
  in
  Alcotest.(check (list string))
    "no duplicate failure_reason labels" [] (duplicates labels)

(* ── Keeper_turn_fsm.turn_state ──────────────────────────────── *)

let all_turn_states : Keeper_turn_fsm.any_state list =
  [
    Keeper_turn_fsm.Any Idle;
    Keeper_turn_fsm.Any Phase_gating;
    Keeper_turn_fsm.Any Runtime_routing;
    Keeper_turn_fsm.Any Awaiting_provider;
    Keeper_turn_fsm.Any Streaming;
    Keeper_turn_fsm.Any Awaiting_tool_result;
    Keeper_turn_fsm.Any Completing;
    Keeper_turn_fsm.Any Done;
    Keeper_turn_fsm.Any (Failed (Failure_runtime_error "x"));
    Keeper_turn_fsm.Any (Cancelled Cancelled_supervisor_stop);
  ]

let test_turn_state_labels_unique () =
  let labels =
    List.map
      (fun (Keeper_turn_fsm.Any s) -> Keeper_turn_fsm.turn_state_label s)
      all_turn_states
  in
  Alcotest.(check (list string))
    "no duplicate turn_state labels" [] (duplicates labels)

(* ── Keeper_contract_classifier.actionable_signal ────────────── *)

let all_actionable_signals
    : Keeper_contract_classifier.actionable_signal list =
  [
    Has_unclaimed_tasks;
    Has_completion_authority_rejection;
    Has_board_activity;
    No_actionable_signal;
  ]

let test_actionable_signal_labels_unique () =
  let labels =
    List.map Keeper_contract_classifier.actionable_signal_label
      all_actionable_signals
  in
  Alcotest.(check (list string))
    "no duplicate actionable_signal labels" [] (duplicates labels)

(* ── Keeper_profile_load_failure_site.t ──────────────────────── *)

let all_profile_load_failure_sites : Keeper_profile_load_failure_site.t list =
  [
    Toml_discovery_error;
    Materializable_check;
  ]

let test_profile_load_failure_site_labels_unique () =
  let labels =
    List.map Keeper_profile_load_failure_site.to_label
      all_profile_load_failure_sites
  in
  Alcotest.(check (list string))
    "no duplicate profile load failure site labels"
    []
    (duplicates labels)

(* ── Test runner ─────────────────────────────────────────────── *)

let () =
  Alcotest.run "keeper_typed_labels"
    [
      ( "cancel_reason",
        [
          Alcotest.test_case "labels unique" `Quick
            test_cancel_reason_labels_unique;
        ] );
      ( "failure_reason",
        [
          Alcotest.test_case "labels unique" `Quick
            test_failure_reason_labels_unique;
        ] );
      ( "turn_state",
        [
          Alcotest.test_case "labels unique" `Quick
            test_turn_state_labels_unique;
        ] );
      ( "actionable_signal",
        [
          Alcotest.test_case "labels unique" `Quick
            test_actionable_signal_labels_unique;
        ] );
      ( "profile_load_failure_site",
        [
          Alcotest.test_case "labels unique" `Quick
            test_profile_load_failure_site_labels_unique;
        ] );
    ]
