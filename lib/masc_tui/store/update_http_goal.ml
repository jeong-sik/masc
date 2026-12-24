open Masc_tui_core
open Masc_tui_protocol

let goal_confirmation ~goal_id
    (result : (Wire_goals.goal_confirmation_proof, Msg.http_error) result) (m : Model.t) =
  (
  (* The confirmation modal fires this GET on open; when the reply lands
     on the still-open modal for the same goal, fill the server-issued
     proof fields so the operator confirms with Enter instead of typing
     them. Never clobber something the operator already typed, and never
     patch a modal that moved on to another goal. *)
  let modal_matches (modal : Model.inline_modal_state) =
    Nav.equal_inline_action_kind modal.kind Nav.Goal_confirmation_proof
    && String.equal
         (String.trim (Modal_form.modal_field_raw_value ~key:"confirm_goal_id" modal))
         (String.trim goal_id)
  in
  match result with
  | Ok proof -> (
      (* Fail closed if the proof payload names another goal than the
         one the modal was opened and the request was issued for. *)
      if not (String.equal (String.trim proof.goal_id) (String.trim goal_id))
      then (m, [])
      else
        match m.inline_modal with
        | Some modal when modal_matches modal -> (
          let fill field_key value_opt (f : Model.modal_form_field) =
            match value_opt with
            | Some v when not (String.equal (String.trim v) "") ->
                if
                  String.equal
                    (String.trim
                       (Modal_form.modal_field_raw_value ~key:field_key modal))
                    ""
                then { f with value = String.trim v }
                else f
            | _ -> f
          in
          let fields =
            List.map
              (fun (f : Model.modal_form_field) ->
                match f.key with
                | "confirm_criterion_revision" ->
                    fill f.key (Some proof.criterion_revision) f
                | "confirm_request_id" -> fill f.key proof.request_id f
                | "confirm_verification_run_id" ->
                    fill f.key proof.verification_run_id f
                | "confirm_operator_id" ->
                    fill f.key (Some proof.inspection_operator_id) f
                | _ -> f)
              modal.fields
          in
          let error =
            match proof.state with
            | Wire_goals.Proof_proven | Wire_goals.Human_confirmed -> None
            | ( Wire_goals.Proof_pending
              | Wire_goals.Proof_no_record
              | Wire_goals.Proof_state_other _ ) as state ->
                Some
                  (Printf.sprintf
                     "서버 검증 상태가 %s 입니다. 수동 입력으로 확인하세요."
                     (Wire_goals.goal_confirmation_proof_state_to_string state))
          in
          let modal = { modal with fields; error } in
          ({ m with inline_modal = Some modal }, []))
      | _ -> (m, []))
  | Error err -> (
      match m.inline_modal with
      | Some modal when modal_matches modal ->
          let error =
            Some
              (Printf.sprintf
                 "완료 증명 자동 조회 실패: %s (직접 입력할 수 있습니다)"
                 (Msg.http_error_detail err))
          in
          let modal = { modal with error } in
          ({ m with inline_modal = Some modal }, [])
      | _ -> (m, [])))
