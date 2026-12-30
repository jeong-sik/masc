open Masc_tui_core
open Result.Syntax
open Json_decode_fields
open Wire_common

type expectation =
  | Phase of Wire_goals.goal_phase
  | Verification of { revision : string; previous : string option }

type request = {
  goal_id : string;
  action : Wire_goals.goal_action;
  note : string option;
  expectation : expectation;
  expected_workspace : Wire_common.expected_workspace;
}

let for_goal ~(goal : Wire_goals.goal) ~action ~expected_workspace =
  let request expectation =
    Ok { goal_id = goal.id; action; note = None; expectation; expected_workspace }
  in
  match action with
  | Wire_goals.Drop -> Error (Say.make ~ko:"목표 중단 사유를 입력하세요." ~en:"Give a reason for dropping the goal.")
  | Request_complete ->
      let* previous = match goal.proof with
        | Proof_idle -> Ok None
        | Proof_observed { request_id; _ } -> Ok (Some request_id)
        | Proof_unreadable _ -> Error (Say.make
            ~ko:"검증 기록을 다시 읽은 뒤 요청하세요." ~en:"Reload the verification ledger before requesting proof.")
      in
      (match goal.criterion_revision with
       | Some revision when goal.phase = Wire_goals.Executing && String.trim revision <> "" ->
           request (Verification { revision; previous })
       | Some _ | None ->
           Error (Say.make ~ko:"목표의 단계와 성공 기준을 다시 읽어 주세요."
                    ~en:"Reload the goal phase and criterion before requesting proof."))
  | Pause | Resume | Block | Unblock | Reopen ->
      (match Goal_phase.decide_transition ~phase:goal.phase ~action:(Goal_phase.Public_action.to_action action) with
       | Ok (Goal_phase.Move_to target | Already target) -> request (Phase target)
       | Error detail -> Error (Say.literal detail))

let drop ~goal_id ~note ~expected_workspace =
  let reason = String.trim note in
  if String.equal reason "" then Error "A reason is required to drop a goal."
  else Ok { goal_id; action = Wire_goals.Drop; note = Some reason;
            expectation = Phase Dropped; expected_workspace }

let encode request =
  let verification =
    match request.expectation with
    | Phase _ -> []
    | Verification { revision; previous } ->
        ["expected_verification", `Assoc
           (["phase", `String (Goal_phase.to_string Executing);
             "criterion_revision", `String revision]
            @ Option.to_list (Option.map (fun id -> "request_id", `String id) previous))]
  in
  `Assoc
    (["goal_id", `String request.goal_id;
      "action", `String (Goal_phase.Public_action.to_string request.action)]
     @ Option.to_list (Option.map (fun note -> "note", `String note) request.note)
     @ verification
     @ ["expected_workspace", encode_expected_workspace request.expected_workspace])

type change =
  | Phase_changed of Wire_goals.goal_phase
  | Already_in_phase of Wire_goals.goal_phase
  | Verification_requested of string

type delivery = Delivered | Deferred
type receipt = { change : change; delivery : delivery }

let decode_delivery data =
  let* delivery = required_object_field data "effect_delivery" in
  let* status = required_string_field delivery "status" in
  match status with
  | "delivered" when not (has_field delivery "durable_retry" || has_field delivery "detail") -> Ok Delivered
  | "deferred" ->
      let* retry = required_bool_field delivery "durable_retry" in
      let* _ = required_nonblank_string delivery "detail" in
      if retry then Ok Deferred else Error "Goal outbox retry is not recorded"
  | _ -> Error "Goal outbox delivery is not confirmed"

let decode_verification data ~goal_id ~revision =
  let* verification = required_object_field data "verification" in
  let* () = require_string_value verification "goal_id" goal_id in
  let* completion = required_object_field verification "completion" in
  let* () = require_string_value completion "state" "proof_pending" in
  let* criterion = required_object_field completion "criterion" in
  let* () = require_string_value criterion "revision" revision in
  let* request_id = required_nonblank_string completion "request_id" in
  let* () = require_string_value completion "request_id" request_id in
  Ok (Verification_requested request_id)

let decode request json =
  let* result = completed_tool_result ~tool_name:"masc_goal_transition" json in
  let* data = required_object_field result "data" in
  let* () = require_string_value data "status" "ok" in
  let* () = require_string_value data "goal_id" request.goal_id in
  let* () = require_string_value data "action" (Goal_phase.Public_action.to_string request.action) in
  let* goal = required_object_field data "goal" in
  let* () = require_string_value goal "id" request.goal_id in
  let* actual = Goal_phase.of_fields goal in
  let* () =
    if not (has_field data "phase") then Ok ()
    else
      let* phase = required_member data "phase" in
      let* phase = Goal_phase.of_yojson phase in
      if phase = actual then Ok () else Error "Goal receipt contains two different phases"
  in
  let* change =
    match request.expectation with
    | Verification { revision; _ } ->
        if actual <> Goal_phase.Verifying || has_field data "noop" then
          Error "Goal did not enter verification"
        else decode_verification data ~goal_id:request.goal_id ~revision
    | Phase target ->
        let* noop = required_bool_field data "noop" in
        if actual <> target then Error "Goal did not reach the requested phase"
        else if noop then Ok (Already_in_phase target)
        else
          let* () = match request.note with
            | None -> Ok ()
            | Some note -> require_string_value goal "last_review_note" note
          in
          Ok (Phase_changed target)
  in
  let* delivery = decode_delivery data in
  Ok { change; delivery }
