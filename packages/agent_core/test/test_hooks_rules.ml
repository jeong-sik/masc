open Agent_core_test_deps
open Agent_core_base
open Types
open Hooks

let rules =
  [ (* ── Hook exception safety regression tests ─────────────────── *)
    holds "invoke_validated: Sys.Break remains reserved" (fun () ->
      let event = BeforeTurn { turn = 0; messages = [] } in
      match invoke_validated (Some (fun _ -> raise Sys.Break)) event with
      | exception Sys.Break -> true
      | (exception _)
      | Continue
      | AdjustParams _
      | ElicitInput _
      | ElicitToolApproval _
      | Nudge _
      | HookFailed _
      | Block _ -> false)
  (* ── Block variant regression tests ────────────────────────── *)
  ; holds "Block: classify_decision tags as K_Block" (fun () ->
      classify_decision (Block "forbidden") = K_Block)
  ; holds "Block: decision_kind_to_string" (fun () ->
      decision_kind_to_string K_Block = "Block")
  ; holds "Block: legal only at pre_tool_use" (fun () ->
      List.mem K_Block (legal_decisions_for_stage Pre_tool_use)
      && (not (List.mem K_Block (legal_decisions_for_stage Before_turn)))
      && (not (List.mem K_Block (legal_decisions_for_stage After_turn)))
      && not (List.mem K_Block (legal_decisions_for_stage Post_tool_use)))
  ; holds "Block: validate_decision accepts at pre_tool_use" (fun () ->
      validate_decision ~stage:Pre_tool_use (Block "nope") = Ok (Block "nope"))
  ; holds "Block: validate_decision rejects at after_turn" (fun () ->
      match validate_decision ~stage:After_turn (Block "nope") with
      | Error msg -> String.length msg > 0
      | Ok _ -> false)
  ]
;;

let suites = [ "hooks", rules ]
