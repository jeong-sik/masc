module Hooks = Agent_core.Hooks
module Invocation = Agent_core.Tool_contract.Invocation

let finished ~writer ~tool_name invocation =
  Keeper_turn_preview.note_tool_finished ~writer ~now:(Time_compat.now ())
    ~tool_use_id:(Some (Invocation.tool_use_id invocation)) ~tool_name
;;

let pre_tool_use ~writer hook event =
  let decision = hook event in
  (match decision, event with
   | Hooks.Block _, Hooks.PreToolUse { invocation; tool_name; _ } ->
     finished ~writer ~tool_name invocation
   | ( Hooks.Block _
     , ( Hooks.BeforeTurn _ | Hooks.BeforeTurnParams _ | Hooks.AfterTurn _
       | Hooks.AfterRestoredTurn _ | Hooks.PostToolUse _ | Hooks.PostToolUseFailure _
       | Hooks.OnStop _ | Hooks.OnError _ | Hooks.OnToolError _ ) )
   | ( ( Hooks.Continue | Hooks.AdjustParams _ | Hooks.ElicitInput _
       | Hooks.ElicitToolApproval _ | Hooks.Nudge _ | Hooks.HookFailed _ )
     , _ ) -> ());
  decision
;;

let tool_approval ~writer ~reach approve (request : Hooks.tool_approval_request) =
  let invocation = request.invocation in
  let tool_name = request.tool_name in
  let decision = approve request in
  (match decision with
   | Hooks.Approved ->
     Keeper_turn_preview.note_tool_started ~writer ~now:(Time_compat.now ())
       ~tool_use_id:(Some (Invocation.tool_use_id invocation)) ~tool_name
       ~cohort:(Some (Invocation.schedule invocation)) ~reach:(reach tool_name)
   | Hooks.Denied | Hooks.Timed_out -> finished ~writer ~tool_name invocation);
  decision
;;
