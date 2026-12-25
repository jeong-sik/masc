open Masc_tui_core
open Masc_tui_protocol

let approved = function
  | None -> Say.make ~ko:"승인" ~en:"approved"
  | Some Keeper_approval_lifecycle.Auto_judge ->
      Say.make ~ko:"자동 심판이 승인" ~en:"approved by the auto judge"
  | Some Keeper_approval_lifecycle.Human_operator ->
      Say.make ~ko:"사람이 승인" ~en:"approved by a person"
  | Some Keeper_approval_lifecycle.Always_allowed ->
      Say.make ~ko:"허용 규칙이 승인" ~en:"approved by a standing rule"

let rejected = function
  | None -> Say.make ~ko:"거절" ~en:"rejected"
  | Some Keeper_approval_lifecycle.Auto_judge ->
      Say.make ~ko:"자동 심판이 거절" ~en:"rejected by the auto judge"
  | Some Keeper_approval_lifecycle.Human_operator ->
      Say.make ~ko:"사람이 거절" ~en:"rejected by a person"
  | Some Keeper_approval_lifecycle.Always_allowed ->
      Say.make ~ko:"허용 규칙이 거절" ~en:"rejected by a standing rule"

let said (step : Wire_chat_history.approval_step) =
  match step.phase with
  | Keeper_approval_lifecycle.Approval_requested ->
      Say.make ~ko:"승인 요청" ~en:"approval requested"
  | Keeper_approval_lifecycle.Approval_resolved_approved -> approved step.decided_by
  | Keeper_approval_lifecycle.Approval_resolved_rejected -> rejected step.decided_by
  | Keeper_approval_lifecycle.Approval_replay_applied ->
      Say.make ~ko:"승인된 작업 실행" ~en:"approved call ran"
  | Keeper_approval_lifecycle.Approval_replay_applied_with_warning ->
      Say.make ~ko:"승인된 작업 실행, 경고 있음" ~en:"approved call ran with a warning"
  | Keeper_approval_lifecycle.Approval_replay_failed ->
      Say.make ~ko:"승인된 작업 실패" ~en:"approved call failed"
  | Keeper_approval_lifecycle.Approval_replay_indeterminate ->
      Say.make ~ko:"승인된 작업의 결과를 알 수 없음" ~en:"approved call has an unknown result"
  | Keeper_approval_lifecycle.Approval_continuation_recorded ->
      Say.make ~ko:"승인 처리 끝" ~en:"approval settled"
  | Keeper_approval_lifecycle.Approval_continuation_failed ->
      Say.make ~ko:"승인 결과를 받은 턴이 실패" ~en:"the turn that took the approval failed"

let line (step : Wire_chat_history.approval_step) =
  let what_it_does =
    match step.phase with
    | Keeper_approval_lifecycle.Approval_requested -> step.call_summary
    | Keeper_approval_lifecycle.Approval_resolved_approved
    | Keeper_approval_lifecycle.Approval_resolved_rejected
    | Keeper_approval_lifecycle.Approval_replay_applied
    | Keeper_approval_lifecycle.Approval_replay_applied_with_warning
    | Keeper_approval_lifecycle.Approval_replay_failed
    | Keeper_approval_lifecycle.Approval_replay_indeterminate
    | Keeper_approval_lifecycle.Approval_continuation_recorded
    | Keeper_approval_lifecycle.Approval_continuation_failed -> None
  in
  (* A tool's name and a command line come from outside the terminal. *)
  let shown text = Chat_secrets.scrub_secrets_in_text text |> Text_util.sanitize_single_line in
  let tool =
    match step.held_tool with
    | Some _ as held -> held
    | None -> step.tool_name
  in
  let named =
    List.filter_map Fun.id [ tool; what_it_does ]
    |> List.map (fun text -> Say.literal (shown text))
  in
  Say.concat ~sep:" · " (said step :: named)
