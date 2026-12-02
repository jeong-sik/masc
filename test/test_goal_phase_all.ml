(* Goal_phase.all / Public_action.all are the SSOT for the MCP goal
   schema enums and the workspace_goals validator. Internal [all_actions]
   additionally covers verifier commits. This guards those lists: every entry round-trips
   through of_string, the derived string set has no duplicates, and it matches
   the expected set AND order (so deriving does not silently change the
   advertised enum order). to_string / action_to_string are the exhaustive
   compile-time witnesses; this test guards the [all] / [all_actions] lists. *)

module GP = Goal_phase
open Alcotest

let phase_id = function
  | GP.Executing -> "executing"
  | GP.Verifying -> "verifying"
  | GP.Awaiting_confirmation -> "awaiting_confirmation"
  | GP.Completed -> "completed"
  | GP.Dropped -> "dropped"
  | GP.Paused GP.Resume_executing -> "paused(executing)"
  | GP.Paused GP.Resume_verifying -> "paused(verifying)"
  | GP.Paused GP.Resume_awaiting_confirmation -> "paused(awaiting_confirmation)"
  | GP.Blocked GP.Resume_executing -> "blocked(executing)"
  | GP.Blocked GP.Resume_verifying -> "blocked(verifying)"
  | GP.Blocked GP.Resume_awaiting_confirmation -> "blocked(awaiting_confirmation)"

let test_phase_roundtrip () =
  List.iter
    (fun p ->
      check bool
        (Printf.sprintf "phase %s round-trips" (phase_id p))
        true
        (GP.of_yojson (GP.to_yojson p) = Ok p))
    GP.all

let test_phase_set () =
  let strs = List.map GP.Kind.to_string GP.Kind.all in
  check int "phase count" 7 (List.length GP.Kind.all);
  check int "no duplicate phase strings"
    (List.length strs)
    (List.length (List.sort_uniq String.compare strs));
  check (list string) "phase set and order"
    [ "executing"; "verifying"; "awaiting_confirmation"; "completed"; "dropped"; "paused"; "blocked" ]
    strs

let test_action_roundtrip () =
  List.iter
    (fun a ->
      check bool
        (Printf.sprintf "action %s round-trips" (GP.action_to_string a))
        true
        (GP.action_of_string (GP.action_to_string a) = Some a))
    GP.all_actions

let test_action_set () =
  let strs = List.map GP.action_to_string GP.all_actions in
  check int "action count" 10 (List.length GP.all_actions);
  check int "no duplicate action strings"
    (List.length strs)
    (List.length (List.sort_uniq String.compare strs));
  check (list string) "action set and order"
    [ "request_complete"
    ; "drop"
    ; "reopen"; "pause"; "resume"; "block"; "unblock"
    ; "record_proof_proven"
    ; "confirm_completion"
    ; "record_proof_refuted"
    ]
    strs

let test_public_action_set () =
  let module PA = GP.Public_action in
  let strs = List.map PA.to_string PA.all in
  check int "public action count" 7 (List.length PA.all);
  check int "no duplicate public action strings"
    (List.length strs)
    (List.length (List.sort_uniq String.compare strs));
  check (list string) "public action set and order"
    [ "request_complete"; "drop"; "reopen"; "pause"; "resume"; "block"; "unblock" ]
    strs;
  List.iter
    (fun action ->
      check bool
        (Printf.sprintf "public action %s round-trips" (PA.to_string action))
        true
        (PA.of_string (PA.to_string action) = Some action))
    PA.all;
  check bool "verifier action is not public" true
    (Option.is_none (PA.parse "record_proof_proven"));
  check bool "human confirmation is not public" true
    (Option.is_none (PA.parse "confirm_completion"))

(* The full 11x10 transition matrix in [decide_transition] (every phase
   including all 6 suspension targets x all 10 actions). Exhaustiveness proves
   each pair has an arm, not that the arm gives the right answer. Every pair
   is stated here as a literal, so a matrix edit shows up as a diff in
   expectations rather than as a silently different answer. *)

let outcome_label = function
  | Ok (GP.Move_to phase) -> "move_to:" ^ phase_id phase
  | Ok (GP.Already phase) -> "already:" ^ phase_id phase
  | Error _ -> "invalid"

let full_matrix =
  [
    (* Executing *)
    (GP.Executing, GP.Request_complete, "move_to:verifying");
    (GP.Executing, GP.Drop, "move_to:dropped");
    (GP.Executing, GP.Reopen, "already:executing");
    (GP.Executing, GP.Pause, "move_to:paused(executing)");
    (GP.Executing, GP.Resume, "already:executing");
    (GP.Executing, GP.Block, "move_to:blocked(executing)");
    (GP.Executing, GP.Unblock, "already:executing");
    (GP.Executing, GP.Record_proof_proven, "invalid");
    (GP.Executing, GP.Confirm_completion, "invalid");
    (GP.Executing, GP.Record_proof_refuted, "invalid");
    (* Verifying *)
    (GP.Verifying, GP.Request_complete, "already:verifying");
    (GP.Verifying, GP.Drop, "move_to:dropped");
    (GP.Verifying, GP.Reopen, "move_to:executing");
    (GP.Verifying, GP.Pause, "move_to:paused(verifying)");
    (GP.Verifying, GP.Resume, "already:verifying");
    (GP.Verifying, GP.Block, "move_to:blocked(verifying)");
    (GP.Verifying, GP.Unblock, "already:verifying");
    (GP.Verifying, GP.Record_proof_proven, "move_to:awaiting_confirmation");
    (GP.Verifying, GP.Confirm_completion, "invalid");
    (GP.Verifying, GP.Record_proof_refuted, "move_to:executing");
    (* Awaiting_confirmation *)
    (GP.Awaiting_confirmation, GP.Request_complete, "already:awaiting_confirmation");
    (GP.Awaiting_confirmation, GP.Drop, "move_to:dropped");
    (GP.Awaiting_confirmation, GP.Reopen, "move_to:executing");
    (GP.Awaiting_confirmation, GP.Pause, "move_to:paused(awaiting_confirmation)");
    (GP.Awaiting_confirmation, GP.Resume, "already:awaiting_confirmation");
    (GP.Awaiting_confirmation, GP.Block, "move_to:blocked(awaiting_confirmation)");
    (GP.Awaiting_confirmation, GP.Unblock, "already:awaiting_confirmation");
    (GP.Awaiting_confirmation, GP.Record_proof_proven, "invalid");
    (GP.Awaiting_confirmation, GP.Confirm_completion, "move_to:completed");
    (GP.Awaiting_confirmation, GP.Record_proof_refuted, "invalid");
    (* Completed *)
    (GP.Completed, GP.Request_complete, "already:completed");
    (GP.Completed, GP.Drop, "move_to:dropped");
    (GP.Completed, GP.Reopen, "move_to:executing");
    (GP.Completed, GP.Pause, "invalid");
    (GP.Completed, GP.Resume, "invalid");
    (GP.Completed, GP.Block, "invalid");
    (GP.Completed, GP.Unblock, "invalid");
    (GP.Completed, GP.Record_proof_proven, "invalid");
    (GP.Completed, GP.Confirm_completion, "already:completed");
    (GP.Completed, GP.Record_proof_refuted, "invalid");
    (* Dropped *)
    (GP.Dropped, GP.Request_complete, "invalid");
    (GP.Dropped, GP.Drop, "already:dropped");
    (GP.Dropped, GP.Reopen, "move_to:executing");
    (GP.Dropped, GP.Pause, "invalid");
    (GP.Dropped, GP.Resume, "invalid");
    (GP.Dropped, GP.Block, "invalid");
    (GP.Dropped, GP.Unblock, "invalid");
    (GP.Dropped, GP.Record_proof_proven, "invalid");
    (GP.Dropped, GP.Confirm_completion, "invalid");
    (GP.Dropped, GP.Record_proof_refuted, "invalid");
    (* Paused Resume_executing *)
    (GP.Paused GP.Resume_executing, GP.Request_complete, "invalid");
    (GP.Paused GP.Resume_executing, GP.Drop, "move_to:dropped");
    (GP.Paused GP.Resume_executing, GP.Reopen, "move_to:executing");
    (GP.Paused GP.Resume_executing, GP.Pause, "already:paused(executing)");
    (GP.Paused GP.Resume_executing, GP.Resume, "move_to:executing");
    (GP.Paused GP.Resume_executing, GP.Block, "move_to:blocked(executing)");
    (GP.Paused GP.Resume_executing, GP.Unblock, "invalid");
    (GP.Paused GP.Resume_executing, GP.Record_proof_proven, "invalid");
    (GP.Paused GP.Resume_executing, GP.Confirm_completion, "invalid");
    (GP.Paused GP.Resume_executing, GP.Record_proof_refuted, "invalid");
    (* Paused Resume_verifying *)
    (GP.Paused GP.Resume_verifying, GP.Request_complete, "invalid");
    (GP.Paused GP.Resume_verifying, GP.Drop, "move_to:dropped");
    (GP.Paused GP.Resume_verifying, GP.Reopen, "move_to:executing");
    (GP.Paused GP.Resume_verifying, GP.Pause, "already:paused(verifying)");
    (GP.Paused GP.Resume_verifying, GP.Resume, "move_to:verifying");
    (GP.Paused GP.Resume_verifying, GP.Block, "move_to:blocked(verifying)");
    (GP.Paused GP.Resume_verifying, GP.Unblock, "invalid");
    (GP.Paused GP.Resume_verifying, GP.Record_proof_proven, "invalid");
    (GP.Paused GP.Resume_verifying, GP.Confirm_completion, "invalid");
    (GP.Paused GP.Resume_verifying, GP.Record_proof_refuted, "invalid");
    (* Paused Resume_awaiting_confirmation *)
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Request_complete, "invalid");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Drop, "move_to:dropped");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Reopen, "move_to:executing");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Pause, "already:paused(awaiting_confirmation)");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Resume, "move_to:awaiting_confirmation");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Block, "move_to:blocked(awaiting_confirmation)");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Unblock, "invalid");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Record_proof_proven, "invalid");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Confirm_completion, "invalid");
    (GP.Paused GP.Resume_awaiting_confirmation, GP.Record_proof_refuted, "invalid");
    (* Blocked Resume_executing *)
    (GP.Blocked GP.Resume_executing, GP.Request_complete, "invalid");
    (GP.Blocked GP.Resume_executing, GP.Drop, "move_to:dropped");
    (GP.Blocked GP.Resume_executing, GP.Reopen, "move_to:executing");
    (GP.Blocked GP.Resume_executing, GP.Pause, "move_to:paused(executing)");
    (GP.Blocked GP.Resume_executing, GP.Resume, "invalid");
    (GP.Blocked GP.Resume_executing, GP.Block, "already:blocked(executing)");
    (GP.Blocked GP.Resume_executing, GP.Unblock, "move_to:executing");
    (GP.Blocked GP.Resume_executing, GP.Record_proof_proven, "invalid");
    (GP.Blocked GP.Resume_executing, GP.Confirm_completion, "invalid");
    (GP.Blocked GP.Resume_executing, GP.Record_proof_refuted, "invalid");
    (* Blocked Resume_verifying *)
    (GP.Blocked GP.Resume_verifying, GP.Request_complete, "invalid");
    (GP.Blocked GP.Resume_verifying, GP.Drop, "move_to:dropped");
    (GP.Blocked GP.Resume_verifying, GP.Reopen, "move_to:executing");
    (GP.Blocked GP.Resume_verifying, GP.Pause, "move_to:paused(verifying)");
    (GP.Blocked GP.Resume_verifying, GP.Resume, "invalid");
    (GP.Blocked GP.Resume_verifying, GP.Block, "already:blocked(verifying)");
    (GP.Blocked GP.Resume_verifying, GP.Unblock, "move_to:verifying");
    (GP.Blocked GP.Resume_verifying, GP.Record_proof_proven, "invalid");
    (GP.Blocked GP.Resume_verifying, GP.Confirm_completion, "invalid");
    (GP.Blocked GP.Resume_verifying, GP.Record_proof_refuted, "invalid");
    (* Blocked Resume_awaiting_confirmation *)
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Request_complete, "invalid");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Drop, "move_to:dropped");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Reopen, "move_to:executing");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Pause, "move_to:paused(awaiting_confirmation)");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Resume, "invalid");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Block, "already:blocked(awaiting_confirmation)");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Unblock, "move_to:awaiting_confirmation");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Record_proof_proven, "invalid");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Confirm_completion, "invalid");
    (GP.Blocked GP.Resume_awaiting_confirmation, GP.Record_proof_refuted, "invalid");
  ]

let test_matrix_is_total () =
  check int "every phase/action pair is stated once (11x10)"
    (List.length GP.all * List.length GP.all_actions)
    (List.length full_matrix);
  let keys =
    List.map
      (fun (p, a, _) -> phase_id p ^ "/" ^ GP.action_to_string a)
      full_matrix
  in
  check int "no duplicate pair" (List.length keys)
    (List.length (List.sort_uniq String.compare keys))

let test_matrix_outcomes () =
  List.iter
    (fun (phase, action, expected) ->
      check string
        (Printf.sprintf "%s + %s" (phase_id phase)
           (GP.action_to_string action))
        expected
        (outcome_label (GP.decide_transition ~phase ~action)))
    full_matrix

(* An [Already] never names a phase other than the one asked about: that is what
   lets the tool answer from the goal it already read instead of writing. *)
let test_already_is_the_current_phase () =
  List.iter
    (fun phase ->
      List.iter
        (fun action ->
          match GP.decide_transition ~phase ~action with
          | Ok (GP.Already reported) ->
            check string
              (Printf.sprintf "%s + %s reports its own phase"
                 (phase_id phase) (GP.action_to_string action))
              (phase_id phase) (phase_id reported)
          | Ok (GP.Move_to _) | Error _ -> ())
        GP.all_actions)
    GP.all

(* The Task FSM answers the same shape with the status unchanged. This pins the
   agreement so the two domains cannot drift apart again unnoticed. *)
let test_agrees_with_task_fsm_on_restating_a_terminal_state () =
  check string "completed + request_complete" "already:completed"
    (outcome_label
       (GP.decide_transition ~phase:GP.Completed ~action:GP.Request_complete));
  check string "dropped + drop" "already:dropped"
    (outcome_label (GP.decide_transition ~phase:GP.Dropped ~action:GP.Drop));
  (* Not on the diagonal: completion is not the phase a dropped goal is in, so
     this stays a real request for a state change and is refused. *)
  check string "dropped + request_complete stays invalid" "invalid"
    (outcome_label
       (GP.decide_transition ~phase:GP.Dropped ~action:GP.Request_complete))

(* What [moves_goal] lights, per phase, over public actions. Stated
   as literals rather than recomputed from the matrix: the TUI goal detail lit
   every key on every phase. A verifying goal lights drop and reopen: the
   operator can leave it when the verifier never answers, and request_complete
   there only restates the pending request. *)
let test_moves_goal_per_phase () =
  let module PA = GP.Public_action in
  let lit phase =
    PA.all
    |> List.filter (fun action -> GP.moves_goal ~phase ~action:(PA.to_action action))
    |> List.map PA.to_string
  in
  check (list string) "executing" [ "request_complete"; "drop"; "pause"; "block" ] (lit GP.Executing);
  check (list string) "verifying" [ "drop"; "reopen"; "pause"; "block" ] (lit GP.Verifying);
  check (list string) "awaiting_confirmation" [ "drop"; "reopen"; "pause"; "block" ]
    (lit GP.Awaiting_confirmation);
  check (list string) "completed" [ "drop"; "reopen" ] (lit GP.Completed);
  check (list string) "dropped" [ "reopen" ] (lit GP.Dropped);
  check (list string) "paused(verifying)" [ "drop"; "reopen"; "resume"; "block" ]
    (lit (GP.Paused GP.Resume_verifying));
  check (list string) "blocked(verifying)" [ "drop"; "reopen"; "pause"; "unblock" ]
    (lit (GP.Blocked GP.Resume_verifying))

let test_offers_public_action_per_phase () =
  let module PA = GP.Public_action in
  let offered phase =
    PA.all
    |> List.filter (fun action -> GP.offers_public_action ~phase ~action)
    |> List.map PA.to_string
  in
  check (list string) "executing" [ "request_complete"; "drop"; "pause"; "block" ]
    (offered GP.Executing);
  (* Verifying additionally offers request_complete for explicit retry/reconcile. *)
  check (list string) "verifying" [ "request_complete"; "drop"; "reopen"; "pause"; "block" ]
    (offered GP.Verifying);
  check (list string) "awaiting_confirmation" [ "drop"; "reopen"; "pause"; "block" ]
    (offered GP.Awaiting_confirmation);
  check (list string) "completed" [ "drop"; "reopen" ] (offered GP.Completed);
  check (list string) "dropped" [ "reopen" ] (offered GP.Dropped);
  List.iter
    (fun r ->
      check (list string) ("paused " ^ phase_id (GP.Paused r))
        [ "drop"; "reopen"; "resume"; "block" ] (offered (GP.Paused r));
      check (list string) ("blocked " ^ phase_id (GP.Blocked r))
        [ "drop"; "reopen"; "pause"; "unblock" ] (offered (GP.Blocked r)))
    [ GP.Resume_executing; GP.Resume_verifying; GP.Resume_awaiting_confirmation ]

let test_criterion_changed_all_phases () =
  let expected =
    [
      (GP.Executing, GP.Executing);
      (GP.Verifying, GP.Executing);
      (GP.Awaiting_confirmation, GP.Executing);
      (GP.Completed, GP.Executing);
      (GP.Dropped, GP.Dropped);
      (GP.Paused GP.Resume_executing, GP.Paused GP.Resume_executing);
      (GP.Paused GP.Resume_verifying, GP.Paused GP.Resume_executing);
      (GP.Paused GP.Resume_awaiting_confirmation, GP.Paused GP.Resume_executing);
      (GP.Blocked GP.Resume_executing, GP.Blocked GP.Resume_executing);
      (GP.Blocked GP.Resume_verifying, GP.Blocked GP.Resume_executing);
      (GP.Blocked GP.Resume_awaiting_confirmation, GP.Blocked GP.Resume_executing);
    ]
  in
  check int "covers every phase" (List.length GP.all) (List.length expected);
  List.iter
    (fun (phase, exp) ->
      check string (phase_id phase) (phase_id exp) (phase_id (GP.criterion_changed phase)))
    expected

let () =
  run "goal_phase_all"
    [
      ( "phase",
        [
          test_case "round-trip" `Quick test_phase_roundtrip;
          test_case "set and order" `Quick test_phase_set;
          test_case "criterion_changed invalidates proof while preserving suspension" `Quick
            test_criterion_changed_all_phases;
        ] );
      ( "action",
        [
          test_case "round-trip" `Quick test_action_roundtrip;
          test_case "set and order" `Quick test_action_set;
          test_case "public set excludes verifier commits" `Quick
            test_public_action_set;
        ] );
      ( "transition matrix",
        [
          test_case "full 11x10 matrix every pair stated once" `Quick test_matrix_is_total;
          test_case "outcomes across all 110 pairs" `Quick test_matrix_outcomes;
          test_case "already reports the current phase" `Quick
            test_already_is_the_current_phase;
          test_case "agrees with the Task FSM on restating a terminal state"
            `Quick test_agrees_with_task_fsm_on_restating_a_terminal_state;
          test_case "moves_goal lights only the keys that move" `Quick
            test_moves_goal_per_phase;
          test_case "offers_public_action covers all 11 phases" `Quick
            test_offers_public_action_per_phase;
        ] );
    ]
