(** Precondition and snapshot invariant tests for
    [test_keeper_state_machine].

    This module is compiled into the [test_keeper_state_machine] executable;
    the test runner remains in [test_keeper_state_machine.ml]. *)

open Alcotest

module SM = Keeper_state_machine
module IC = Masc.Keeper_invariant_check

(** Healthy running conditions. *)
let running_conditions : SM.conditions =
  { SM.default_conditions with fiber_alive = true }
;;

(* ── Event precondition coverage ───────────────────────── *)

(* [check_event_precondition] used to end in [| _ -> Ok ()], so an event
   added to the variant inherited "no precondition" without anyone
   deciding that. It now enumerates, and a new constructor breaks that
   match.

   This [event_tag] match is exhaustive for the same reason: it makes a new
   constructor break this file too, so [all_events] below cannot quietly
   fall behind the type it is supposed to cover. *)
let event_tag : SM.event -> string = function
  | SM.Operator_pause -> "operator_pause"
  | SM.Operator_resume -> "operator_resume"
  | SM.Stop_requested -> "stop_requested"
  | SM.Drain_complete -> "drain_complete"
  | SM.Fiber_started -> "fiber_started"
  | SM.Fiber_terminated _ -> "fiber_terminated"
  | SM.Supervisor_restart_attempt _ -> "supervisor_restart_attempt"
  | SM.Operator_clear_requested _ -> "operator_clear_requested"
;;

let all_events : SM.event list =
  [ SM.Operator_pause
  ; SM.Operator_resume
  ; SM.Stop_requested
  ; SM.Drain_complete
  ; SM.Fiber_started
  ; SM.Fiber_terminated
      { outcome = "ok" }
  ; SM.Supervisor_restart_attempt { attempt = 1 }
  ; SM.Operator_clear_requested { preserve_system = true; reason = "probe" }
  ]
;;

(* A coverage list shorter than the variant would silently test less. *)
let test_event_witnesses_cover_the_variant () =
  check int "one witness per event constructor" 8 (List.length all_events);
  check int "witness tags are distinct" 8
    (List.length (List.sort_uniq String.compare (List.map event_tag all_events)))
;;

let precondition_reason ~conditions event =
  match SM.apply_event ~current_phase:SM.Running ~conditions ~event ~now:1000.0 with
  | Error (SM.Precondition_violation { reason; _ }) -> Some reason
  | Error _ | Ok _ -> None
;;

(* From healthy Running conditions no event has an unmet precondition. The
   two events that carry one are gated on buffer-op flags, which are false
   here. *)
let test_no_precondition_fires_from_healthy_running () =
  List.iter
    (fun event ->
      match precondition_reason ~conditions:running_conditions event with
      | None -> ()
      | Some reason ->
        failf "%s hit a precondition from healthy Running: %s" (event_tag event) reason)
    all_events
;;

let test_pre_operator_clear_no_extra_precondition () =
  let c = running_conditions in
  let clear_event =
    SM.Operator_clear_requested
      { preserve_system = false; reason = "operator escape-hatch" }
  in
  match
    SM.apply_event ~current_phase:SM.Running ~conditions:c ~event:clear_event ~now:0.0
  with
  | Ok _ -> ()
  | Error (SM.Precondition_violation { event; _ }) ->
    Alcotest.fail
      ("Operator_clear_requested escape-hatch contract violated — \
        precondition layer rejected with event=" ^ event)
  | Error _ ->
    (* Matrix or terminal errors are out of scope for this test. *)
    ()
;;

let assert_snapshot_clean phase conditions =
  match IC.check_snapshot_invariants ~phase ~conditions with
  | [] -> ()
  | vs ->
    let names = List.map (fun (v : IC.violation) -> v.property) vs in
    Alcotest.fail
      ("expected no violations, got: " ^ String.concat ", " names)
;;

let assert_snapshot_fails ~property phase conditions =
  let vs = IC.check_snapshot_invariants ~phase ~conditions in
  check
    bool
    ("snapshot reports " ^ property)
    true
    (List.exists (fun (v : IC.violation) -> v.property = property) vs)
;;

let test_snapshot_running_ok () =
  assert_snapshot_clean SM.Running running_conditions
;;

let test_snapshot_running_requires_fiber () =
  (* fiber_alive=false but recorded phase=Running — but derive_phase would
     not actually produce Running, so DerivePhaseAgreement *also* fires.
     We just confirm RunningRequiresFiber is among reported violations. *)
  let c = { running_conditions with fiber_alive = false } in
  assert_snapshot_fails ~property:"RunningRequiresFiber" SM.Running c
;;

let test_snapshot_stopped_requires_drain () =
  let c = { running_conditions with stop_requested = false; drain_complete = false } in
  assert_snapshot_fails ~property:"StoppedRequiresDrain" SM.Stopped c
;;


let test_snapshot_derive_disagreement () =
  let c = SM.default_conditions in
  (* derive_phase = Crashed; manually claim Running. *)
  assert_snapshot_fails ~property:"DerivePhaseAgreement" SM.Running c
;;
