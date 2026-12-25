(* A patch's tool cable takes a call from the Gate mode (RFC
   a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)

open Alcotest
module Gate = Masc.Keeper_gate
module Refusal = Masc.Keeper_gate_refusal
module Laws = Tool_cable_laws

let taken : Gate.taken_call =
  { patch_id = "a-patch"; cable_id = "a-cable"; judge_id = "a-judge"; call_id = "a-call" }
;;

let failure_class =
  testable Tool_result.pp_tool_failure_class (fun a b -> a = b)
;;

(* A Keeper whose call is stopped has only this text to go on. It says who
   stopped the call and why. A template that is missing or names another
   variable would leave the bare answer in its place. *)
let test_a_stopped_call_says_who_and_why () =
  List.iter
    (fun (label, stop, facts, class_) ->
      let refusal : Gate.refusal = { taken; stop } in
      let message = Refusal.message refusal in
      let bare = Yojson.Safe.to_string (Gate.decision_to_yojson (Gate.Refused refusal)) in
      check bool (label ^ ": it is a sentence, not the bare answer") false
        (String.equal message bare);
      List.iter
        (fun fact ->
          check bool
            (label ^ ": it says " ^ fact)
            true
            (String_util.contains_substring message fact))
        ("a-patch" :: facts);
      check bool (label ^ ": no variable is left open") false
        (String_util.contains_substring message "{{");
      check failure_class label class_ (Refusal.failure_class refusal);
      let execution = Refusal.to_execution refusal in
      check bool (label ^ ": the effect did not begin") true
        (execution.failure_effect_disposition = Tool_result.Proven_pre_effect
         && execution.disposition = Tool_result.Failed class_))
    [ ( "a closed cable"
      , Laws.Stop_closed Patchbay_passage.Gate_shut
      , [ "a-cable"; Patchbay_passage.not_delivered_to_string Patchbay_passage.Gate_shut ]
      , Tool_result.Workflow_rejection )
    ; ( "a judge that stops it"
      , Laws.Stop_judged (Patch_walk_laws.Secret, "the third line holds a token")
      , [ "a-judge"
        ; Patch_walk_names.block_reason_name Patch_walk_laws.Secret
        ; "the third line holds a token"
        ]
      , Tool_result.Workflow_rejection )
    ; ( "a judge without a model"
      , Laws.Stop_unjudged Patchbay_judges.Nobody_to_ask
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a judge whose models rest"
      , Laws.Stop_unjudged Patchbay_judges.Every_model_resting
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a judge that gives no verdict"
      , Laws.Stop_unjudged Patchbay_judges.No_verdict
      , [ "a-judge" ]
      , Tool_result.Dependency_unavailable )
    ; ( "a cable that changed"
      , Laws.Stop_path_changed
      , [ "a-cable" ]
      , Tool_result.Dependency_unavailable )
    ; ( "patches that could not be read again"
      , Laws.Stop_path_unread
      , [ "a-cable" ]
      , Tool_result.Dependency_unavailable )
    ]
;;

let () =
  run
    "Keeper Gate cable"
    [ ( "a stopped call"
      , [ test_case "says who stopped it and why" `Quick test_a_stopped_call_says_who_and_why ] )
    ]
;;
