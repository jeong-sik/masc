open Masc_tui_core
open Masc_tui_protocol
open Wire_keeper_lifecycle

let matches ~keeper ~op ~modal_submission_id (modal : Model.inline_modal_state) =
  let is = Nav.equal_inline_action_kind modal.kind in
  let lifecycle () =
    is (Nav.Keeper_lifecycle_form { keeper })
    && String.equal (action_name op)
         (Modal_form.modal_field_value ~key:"lifecycle_action" modal
          |> String.trim |> String.lowercase_ascii)
  in
  modal.submitting && Option.equal Int.equal modal_submission_id (Some modal.submission_id)
  && match op with
     | Keeper_shutdown ->
         is (Nav.Keeper_control_confirm { keeper; action = Nav.Keeper_act_shutdown }) || lifecycle ()
     | Keeper_reset ->
         is (Nav.Keeper_control_confirm { keeper; action = Nav.Keeper_act_reset }) || lifecycle ()
     | Keeper_clear _ -> is (Nav.Keeper_clear_form keeper)
     | Keeper_boot | Keeper_pause | Keeper_resume _ -> lifecycle ()
     | Keeper_up | Keeper_wakeup -> false

let settle_form matches result (m : Model.t) =
  match m.inline_modal with
  | Some modal when matches modal ->
      (match result with
       | Error detail ->
           { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
       | Ok () ->
           let nav =
             match m.nav.overlay with
             | Some (Nav.Inline_action visible) when Nav.equal_inline_action_kind visible modal.kind ->
                 { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
             | Some (Nav.Inline_action _ | Nav.Palette | Nav.Account | Nav.Settings _
                    | Nav.Incidents | Nav.Queue_context _ | Nav.Ask_answer | Nav.Help
                    | Nav.System_gate _)
             | None -> m.nav
           in
           { m with nav; inline_modal = None })
  | Some _ | None -> m

let settle_resume ~keeper ~op ~req_seq m =
  match op with
  | Keeper_resume { operator_operation_id } ->
      Resume_ops.clear_resume_op_id ~keeper ~operator_operation_id m
  | Keeper_boot | Keeper_shutdown | Keeper_wakeup | Keeper_pause | Keeper_reset
  | Keeper_up | Keeper_clear _ ->
      Resume_ops.clear_resume_op_ids_for_keeper ~keeper ~before_seq:req_seq m

let action = function
  | Keeper_boot -> Say.make ~ko:"부팅" ~en:"Boot"
  | Keeper_up -> Say.make ~ko:"시작" ~en:"Start"
  | Keeper_wakeup -> Say.make ~ko:"깨우기" ~en:"Wake"
  | Keeper_pause -> Say.make ~ko:"일시정지" ~en:"Pause"
  | Keeper_resume _ -> Say.make ~ko:"재개" ~en:"Resume"
  | Keeper_shutdown -> Say.make ~ko:"종료" ~en:"Shutdown"
  | Keeper_reset -> Say.make ~ko:"초기화" ~en:"Reset"
  | Keeper_clear _ -> Say.make ~ko:"대화 비우기" ~en:"Clear conversation"

let safe value = Chat_secrets.scrub_secrets_in_text value |> Text_util.sanitize_single_line

let apply ~now ~keeper ~op ~req_seq ~modal_submission_id result (m : Model.t) =
  let settle = settle_form (matches ~keeper ~op ~modal_submission_id) in
  let source = Health.Source_keeper keeper in
  let context = Say.concat ~sep:" · " [Say.literal keeper; action op] in
  let label ko en = Say.concat ~sep:" · " [context; Say.make ~ko ~en] in
  let refresh ?(cmds = []) ?(refresh_context = false) next =
    next, cmds @ View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper ~refresh_context next
  in
  let stale_context (next : Model.t) =
    { next with keeper_context =
        Keeper_context_store.mark_keeper_context_stale ~keeper next.keeper_context }
  in
  let committed ?(refresh_context = false) ?detail level notice =
    let next =
      m |> settle_resume ~keeper ~op ~req_seq |> settle (Ok ())
        |> Model.with_toast ~now ~level notice
    in
    let next = match detail with
      | None -> next
      | Some raw -> Model.with_incident ~source ~summary:notice ~detail:(safe raw)
                      ~status:Health.Resolved next
    in
    let next = if refresh_context then stale_context next else next in
    refresh ~refresh_context next
  in
  let phase_notice phase =
    let phase = Keeper_state_machine_phase.phase_to_string phase in
    label ("저장됨 · 실행 상태 " ^ phase) ("Saved · runtime " ^ phase)
  in
  match result with
  | Error err ->
      (* An up failure without a configuration receipt may have written
         files. A later read must settle the ambiguity. *)
      let outcome =
        match err with
        | Msg.Http_error { status = 400; _ } ->
            (* Older servers reported a partial clear as a 400 too. A
               proven refusal was already decoded before reaching here. *)
            (match op with
             | Keeper_up | Keeper_clear _ -> Msg.Write_unknown
             | Keeper_reset | Keeper_shutdown | Keeper_boot
             | Keeper_wakeup | Keeper_pause | Keeper_resume _ -> Msg.write_outcome err)
        | Msg.Http_error _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ | Msg.Transport _ ->
            Msg.write_outcome err
      in
      let level, notice, detail =
        match outcome with
        | Msg.Write_refused ->
            Model.Toast_error, Say.concat ~sep:" · " [context; Msg.http_error_summary err],
            Msg.http_error_detail err
        | Msg.Write_unknown ->
            let notice = label "결과 미확인 · 다시 요청하기 전에 상태를 확인하세요"
                "Unconfirmed · check the state before resubmitting" in
            Model.Toast_warning, notice, Say.resolve m.lang notice
      in
      let refresh_context =
        match op with
        | Keeper_clear _ -> outcome = Msg.Write_unknown
        | Keeper_up | Keeper_reset | Keeper_shutdown | Keeper_boot
        | Keeper_wakeup | Keeper_pause | Keeper_resume _ -> false
      in
      (* A second Enter must not repeat a clear whose effects are unknown. *)
      let next = if refresh_context then stale_context (settle (Ok ()) m) else settle (Error detail) m in
      let next, cmds = Update_incident.record_http_incident ~now ~source ~context err next in
      (match err with
       | Msg.Workspace_mismatch _ -> next, cmds
       | Msg.Http_error { status = (401 | 403 | 429); _ } ->
           Model.with_toast ~now ~level notice next, cmds
       | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
           refresh ~refresh_context ~cmds (Model.with_toast ~now ~level notice next))
  | Ok (Rejected raw) ->
      let detail = safe raw in
      let notice = Say.concat ~sep:" · " [context; Say.literal detail] in
      m |> settle (Error detail)
        |> Model.with_incident ~source ~summary:context ~detail ~status:Health.Resolved
        |> Model.with_toast ~now ~level:Model.Toast_error notice |> refresh
  | Ok Clear_history_unconfirmed ->
      let notice =
        label "공식 클라이언트 세션 삭제됨 · 대화 기록 삭제 여부를 확인하세요"
          "Client session cleared. Check whether the conversation history was cleared."
      in
      m |> settle (Ok ()) |> stale_context
        |> Model.with_toast ~now ~level:Model.Toast_warning notice |> refresh ~refresh_context:true
  | Ok Clear_session_record_unreadable ->
      committed ~refresh_context:true Model.Toast_warning
        (label "메시지 삭제됨 · 세션 기록 손상. 재시도로 복구되지 않습니다. 백업을 복원한 뒤 다시 비우세요."
           "Messages cleared. Retrying cannot repair the session record. Restore a backup, then clear again.")
  | Ok Clear_pause_not_saved ->
      committed ~refresh_context:true Model.Toast_warning
        (label "메시지 삭제됨 · 일시 정지 상태를 저장하지 못했습니다. 실행 상태를 확인하세요."
           "Messages cleared. Failed to save the pause. Check the Keeper's current state.")
  | Ok Clear_followup_failed ->
      committed ~refresh_context:true Model.Toast_warning
        (label "메시지 삭제됨 · 후속 처리 실패. 대화 기록을 확인하세요"
           "Messages cleared. Follow-up failed. Check conversation history.")
  | Ok Unreadable_checkpoint_removed ->
      committed ~refresh_context:true Model.Toast_warning
        (label "읽을 수 없는 체크포인트를 삭제했습니다. 보존 내용을 확인하세요"
           "Unreadable checkpoint removed. Check the retained context.")
  | Ok (Projection_failed detail) ->
      (* The server owns trace-guarded recovery. A second boot here could
         override a later pause or affect the Keeper's next incarnation. *)
      committed ~detail ~refresh_context:true Model.Toast_warning
        (label "설정 저장됨 · 실행 상태 반영 실패" "Saved · runtime update failed")
  | Ok Already_live ->
      committed Model.Toast_info (label "이미 실행 중 · 깨우기 신호 전송" "Already running · wake signal sent")
  | Ok Already_absent ->
      committed ~refresh_context:true Model.Toast_info (label "등록된 실행 없음" "No registered runtime")
  | Ok (Shutdown_submitted id) ->
      committed ~refresh_context:true Model.Toast_info
        (label ("요청 접수 · " ^ safe id) ("Submitted · " ^ safe id))
  | Ok (Shutdown_pending id) ->
      committed ~refresh_context:true Model.Toast_info
        (label ("이미 진행 중 · " ^ safe id) ("Already pending · " ^ safe id))
  | Ok (Pause_committed None) ->
      committed Model.Toast_info (label "저장됨 · 등록된 실행 없음" "Saved · no registered runtime")
  | Ok (Pause_committed (Some phase)) ->
      let level = if phase = Keeper_state_machine_phase.Paused then Model.Toast_success else Model.Toast_info in
      committed level (phase_notice phase)
  | Ok (Resume_committed phase) ->
      let level = if phase = Keeper_state_machine_phase.Running then Model.Toast_success else Model.Toast_info in
      committed ~refresh_context:true level (phase_notice phase)
  | Ok Applied ->
      if op = Keeper_wakeup then
        committed Model.Toast_info (label "신호 전송" "Signal sent")
      else committed ~refresh_context:true Model.Toast_success (label "처리됨" "Applied")
