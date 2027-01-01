open Masc_tui_core

let ack_closes_modal = function
  | Msg.Ack_close_modal | Msg.Ack_close_modal_and_refresh -> true
  | Msg.Ack_toast_only | Msg.Ack_refresh_view | Msg.Ack_editor_saved -> false

(* Match a worker or the exact file being removed, independent of its title. *)
let ack_matches_modal ~for_modal (modal : Model.inline_modal_state) =
  modal.submitting
  &&
  match for_modal, modal.kind with
  | None, _ -> false
  | Some (Nav.Harness_overrule acknowledged), Nav.Harness_overrule initial ->
      let field_hash = String.trim (Modal_form.modal_field_value ~key:"notes_hash" modal) in
      let current = if String.equal field_hash "" then String.trim initial else field_hash in
      String.equal current acknowledged
  | Some (Nav.Addon_detach_confirm { target = acknowledged; _ }),
    Nav.Addon_detach_confirm { target; _ } -> target = acknowledged
  | Some (Nav.Harness_overrule _ | Nav.Addon_detach_confirm _), _ -> false
  | Some
      (( Nav.Btw_query
       | Nav.Gate_reject _
       | Nav.Verification_reject _
       | Nav.Task_cancel _
       | Nav.Goal_drop _
       | Nav.Goal_measure_form _
       | Nav.Schedule_form
       | Nav.Connector_form
       | Nav.Repo_add_form
       | Nav.Board_new_post
       | Nav.Board_goal_proposal
       | Nav.Goal_confirm _
       | Nav.Memory_act_form
       | Nav.Wiki_edit_form
       | Nav.Board_comment _
       | Nav.Board_author_form _
       | Nav.Github_token_form _
       | Nav.Code_finder_form
       | Nav.Code_search_form
       | Nav.Task_create_form
       | Nav.Task_transition_form _
       | Nav.Task_link_goal _
       | Nav.Goal_upsert_form _
       | Nav.Board_delete_post _
       | Nav.Keeper_lifecycle_form _
       | Nav.Keeper_purge_confirm _
       | Nav.Addon_attach_form
       | Nav.Setup_login_input_form _
       | Nav.Keeper_control_confirm _
       | Nav.Keeper_clear_form _
       | Nav.Keeper_operator_note_form _
       | Nav.Discord_reply_form _
       | Nav.Tool_execute_form _
       | Nav.Skill_create_form
       | Nav.Skill_edit_form _
       | Nav.Skill_delete_confirm _
       | Nav.Prompt_override_form _
       | Nav.Preset_create_form
       | Nav.Addon_decl_form _
       | Nav.Addon_invoke_action _
       | Nav.Addon_act_form _
       | Nav.Browser_interact_form _
       | Nav.Ma_provider_login_form
       | Nav.Ma_provider_key_add_form
       | Nav.Ma_provider_key_replace_form _
       | Nav.Ma_provider_key_remove_confirm _
       | Nav.Ma_provider_verify_form _
       | Nav.Keeper_group_create_form
       | Nav.Ma_keeper_create_form
       | Nav.Ma_keeper_assign_form _
       | Nav.Ma_keeper_turn_form _ ) as expected), actual ->
      Nav.equal_inline_action_kind actual expected

(* A write changed what the view reads, and the ack does not say which answers
   it changed. Each Work slot the forced refresh re-reads turns stale before the
   GET goes out: the same slots [Update]'s step reserves for these GETs. *)
let invalidate_reread_work_slot (work : Work_store.t) (cmd : Cmd.t) =
  (match cmd with
   | Cmd.Http_get { req = Cmd.Get_asks _; _ } ->
       { work with asks = Observed.invalidate work.asks }
   | Cmd.Http_get { req = Cmd.Get_tool_approvals _; _ } ->
       { work with tool_approvals = Observed.invalidate work.tool_approvals }
   | Cmd.Http_get { req = Cmd.Get_gate_pending; _ } -> Work_store.invalidate_gate work
   | Cmd.Http_get { req = Cmd.Get_planning; _ } -> Work_store.invalidate_planning work
   | Cmd.Http_get { req = Cmd.Get_candle_ledger _; _ } ->
       { work with candle_ledger = Observed.invalidate work.candle_ledger }
   | Cmd.Http_get { req = Cmd.Get_verifications _; _ } ->
       { work with verifications = Observed.invalidate work.verifications }
   | _ -> work)
  [@warning "-4"]

let apply_with_level ~level ~now ~label ~ack_scope ~for_modal result (m : Model.t) =
  match result with
  | Ok () ->
      let should_refresh =
        match ack_scope with
        | Msg.Ack_refresh_view
        | Msg.Ack_close_modal_and_refresh
        | Msg.Ack_editor_saved ->
            true
        | Msg.Ack_toast_only | Msg.Ack_close_modal -> false
      in
      let close_inline_modal =
        match m.inline_modal with
        | Some modal -> ack_closes_modal ack_scope && ack_matches_modal ~for_modal modal
        | None -> false
      in
      let nav, inline_modal =
        if not close_inline_modal then (m.nav, m.inline_modal)
        else
          let nav' =
            match m.nav.overlay with
            | Some (Nav.Inline_action _) ->
                { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
            | Some
                ( Nav.Palette
                | Nav.Account
                | Nav.Settings _
                | Nav.Incidents
                | Nav.Queue_context _
                | Nav.Ask_answer
                | Nav.Help
                | Nav.System_gate _ )
            | None ->
                m.nav
          in
          (nav', None)
      in
      let config =
        match ack_scope with
        | Msg.Ack_editor_saved -> Config_store.clear_dirty m.config
        | Msg.Ack_toast_only
        | Msg.Ack_close_modal
        | Msg.Ack_refresh_view
        | Msg.Ack_close_modal_and_refresh ->
            m.config
      in
      (* An attach changes the installation list, not the catalogue. Read
         that list on success even if its change notice is still in flight. *)
      let runtime =
        if close_inline_modal && for_modal = Some Nav.Addon_attach_form
           && Nav.equal_workspace nav.workspace Nav.Runtime
           && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
           && m.runtime.addon_view = Catalog then
          Runtime_addons_store.set_view Installations m.runtime
        else m.runtime
      in
      let next =
        Model.with_toast ~now ~level label
          { m with nav; inline_modal; config; runtime }
      in
      let cmds =
        if should_refresh then
          View_fetches.fetches_for_current_view ~force:true next
        else []
      in
      let work =
        List.fold_left invalidate_reread_work_slot next.work cmds
      in
      ({ next with work }, cmds)
  | Error err ->
      let inline_modal =
        if not (ack_closes_modal ack_scope) then m.inline_modal
        else
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              if ack_matches_modal ~for_modal modal then
                {
                  modal with
                  submitting = false;
                  error = Some (Msg.http_error_detail err);
                }
              else modal)
            m.inline_modal
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:label err { m with inline_modal }
      in
      let toast_msg =
        match err with
        | Msg.Transport (Health.Other_io _) when ack_scope = Msg.Ack_toast_only -> label
        | Msg.Transport (Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
                        | Health.Http_status _ | Health.Stream_eof | Health.Protocol_error _
                        | Health.Other_io _)
        | Msg.Workspace_mismatch _ | Msg.Http_error _ | Msg.Decode_error _ ->
            Msg.http_error_summary err
      in
      (Model.with_toast ~now ~level:Model.Toast_error toast_msg next, cmds)

let apply = apply_with_level ~level:Model.Toast_success

let refused ~now ~for_modal ~reason (m : Model.t) =
  let detail = Chat_secrets.scrub_secrets_in_text reason |> Text_util.sanitize_single_line in
  let short = Masc_tui_term.Grapheme.truncate_to_width ~max_width:200 ~ellipsis:"..." detail in
  let summary = Say.make ~ko:("요청 거절: " ^ short) ~en:("Request refused: " ^ short) in
  let inline_modal = Option.map (fun (current : Model.inline_modal_state) ->
      if ack_matches_modal ~for_modal current
      then { current with submitting = false; error = Some detail }
      else current) m.inline_modal in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source:Health.Source_client_http
      ~summary ~detail ~status:Health.Resolved m.incidents
  in
  Model.with_toast ~now ~level:Model.Toast_error summary { m with inline_modal; incidents }, []

let submitted_modal ~modal_submission_id ~accept (m : Model.t) =
  Option.bind m.inline_modal (fun (modal : Model.inline_modal_state) ->
    if modal.submitting && Int.equal modal.submission_id modal_submission_id && accept modal.kind
    then Some modal.kind
    else None)

let refresh_after_action ((next : Model.t), cmds) =
  let reads = View_fetches.fetches_for_current_view ~force:true next in
  let work = List.fold_left invalidate_reread_work_slot next.work reads in
  { next with work }, cmds @ reads

(* Preserve the operator's text on a lost write or an unchanged review
   note. Read the selected view without dispatching another mutation. *)
let retain_and_refresh ~now ~for_modal notice (m : Model.t) cmds =
  let inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
    if ack_matches_modal ~for_modal modal then
      { modal with submitting = false; error = Some (Say.resolve m.lang notice) }
    else modal) m.inline_modal in
  let next = Model.with_toast ~now ~level:Model.Toast_warning notice { m with inline_modal } in
  refresh_after_action (next, cmds)

let submitted_write_error ~now ~label ~for_modal ~unknown err m =
  match Msg.write_outcome err with
  | Msg.Write_refused ->
      apply ~now ~label ~ack_scope:Msg.Ack_close_modal_and_refresh ~for_modal (Error err) m
      |> refresh_after_action
  | Msg.Write_unknown ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context:label err m
      in
      retain_and_refresh ~now ~for_modal unknown next cmds

let repo_add ~now ~modal_submission_id result m =
  let for_modal =
    submitted_modal ~modal_submission_id ~accept:(Nav.equal_inline_action_kind Nav.Repo_add_form) m
  in
  match result with
  | Ok registered_id ->
      let detail = registered_id
          |> Chat_secrets.scrub_secrets_in_text |> Text_util.sanitize_single_line in
      let label = Say.concat ~sep:" · "
        [ Say.make ~ko:"저장소 등록됨" ~en:"Repository registered"; Say.literal detail ] in
      apply ~now ~label ~ack_scope:Msg.Ack_close_modal_and_refresh ~for_modal (Ok ()) m
  | Error err ->
      let label = Say.make ~ko:"저장소 등록" ~en:"Repository registration" in
      let unknown = Say.make
        ~ko:"등록 결과 미확인 · 다시 제출하기 전에 저장소 목록을 확인하세요."
        ~en:"Registration unconfirmed · check the list before resubmitting." in
      submitted_write_error ~now ~label ~for_modal ~unknown err m

let goal_transition ~now ~goal_id ~modal_submission_id result m =
  let open Masc_tui_protocol.Wire_goal_transition in
  let for_modal = Option.bind modal_submission_id (fun modal_submission_id ->
    submitted_modal ~modal_submission_id m ~accept:(Nav.equal_inline_action_kind (Nav.Goal_drop goal_id))) in
  let ack_scope = Msg.Ack_close_modal_and_refresh in
  let label = Say.make ~ko:"목표 변경" ~en:"Goal transition" in
  let with_goal notice = Say.concat ~sep:" · " [Say.literal (Text_util.sanitize_single_line goal_id); notice] in
  match result with
  | Error err ->
      (match Msg.write_outcome err with
       | Msg.Write_refused ->
           apply ~now ~label ~ack_scope ~for_modal (Error err) m |> refresh_after_action
       | Msg.Write_unknown ->
           let next, cmds =
             Update_incident.record_http_incident ~now ~source:Health.Source_client_http
               ~context:label err m
           in
           let notice = with_goal (Say.make
               ~ko:"변경 결과 미확인 · 다시 요청하기 전에 단계와 사유를 확인하세요."
               ~en:"Change unconfirmed · check the phase and reason before resubmitting.") in
           retain_and_refresh ~now ~for_modal notice next cmds)
  | Ok { change; delivery } ->
      let level, notice, retain =
        match change with
        | Phase_changed phase ->
            let phase = Masc_tui_protocol.Wire_goals.goal_phase_to_string phase in
            Model.Toast_success, Say.make ~ko:("목표 단계 변경 · " ^ phase)
              ~en:("Goal phase changed · " ^ phase), false
        | Already_in_phase _ when Option.is_some modal_submission_id ->
            Model.Toast_warning, Say.make
              ~ko:"이미 중단된 목표라 새 사유는 저장되지 않았습니다."
              ~en:"Goal already dropped. The new reason was not saved.", true
        | Already_in_phase _ ->
            Model.Toast_info, Say.make ~ko:"이미 요청한 단계입니다." ~en:"Already in the requested phase.", false
        | Verification_requested id ->
            let id = Text_util.sanitize_single_line id in
            Model.Toast_info, Say.make ~ko:("완료 검증 대기 · " ^ id)
              ~en:("Verification pending · " ^ id), false
      in
      let level, label =
        match delivery with
        | Delivered -> level, with_goal notice
        | Deferred ->
            let pending = Say.make ~ko:"후속 전달 재시도 대기" ~en:"Follow-up delivery pending retry" in
            Model.Toast_warning, with_goal (Say.concat ~sep:" · " [notice; pending])
      in
      if retain then retain_and_refresh ~now ~for_modal label m []
      else apply_with_level ~level ~now ~label ~ack_scope ~for_modal (Ok ()) m

let schedule_create ~now ~schedule_id ~modal_submission_id result (m : Model.t) =
  let open Masc_tui_protocol.Wire_schedules in
  let for_modal =
    match m.inline_modal with
    | Some { schedule_draft_id = Some id; _ } when String.equal schedule_id id ->
        submitted_modal ~modal_submission_id ~accept:(Nav.equal_inline_action_kind Nav.Schedule_form) m
    | Some _ | None -> None
  in
  let ack_scope = Msg.Ack_close_modal_and_refresh in
  let with_id notice = Say.concat ~sep:" · " [ notice; Say.literal (Text_util.sanitize_single_line schedule_id) ] in
  let label = with_id (Say.make ~ko:"예약 등록" ~en:"Schedule creation") in
  match result with
  | Ok Review_existing ->
      let notice = Say.make
        ~ko:"이미 등록된 번호입니다. 현재 초안과 일치하는지 확인하지 못했습니다. 변경하려면 기존 예약을 수정하세요."
        ~en:"Id in use. Draft match unconfirmed. Check and edit the existing schedule." in
      retain_and_refresh ~now ~for_modal (with_id notice) m []
  | Ok Id_reserved ->
      let notice = Say.make
        ~ko:"이미 사용한 번호입니다. 등록 내용을 확인할 수 없습니다. 새로 등록하기 전에 예약 이력을 확인하세요."
        ~en:"Id in use. Contents unconfirmed. Check schedule history before creating another." in
      retain_and_refresh ~now ~for_modal (with_id notice) m []
  | Ok Already_registered ->
      let notice = Say.make ~ko:"같은 예약을 확인했습니다. 새로 등록하지 않았습니다."
          ~en:"Matching schedule found. No additional schedule created." in
      apply_with_level ~now ~level:Model.Toast_info ~label:(with_id notice) ~ack_scope ~for_modal (Ok ()) m
  | Ok (Registered { first_due; _ }) ->
      let level, notice =
        match first_due with
        | Checked -> Model.Toast_success, Say.make ~ko:"예약 등록됨" ~en:"Schedule created"
        | Calendar_unverified zone ->
            let zone = Text_util.sanitize_single_line zone in
            Model.Toast_warning,
            Say.make ~ko:("예약 등록됨 · 이 기기에서 첫 실행 시각을 확인할 수 없습니다 · " ^ zone)
              ~en:("Schedule created · cannot check the first due time on this device · " ^ zone)
      in
      apply_with_level ~now ~level ~label:(with_id notice) ~ack_scope ~for_modal (Ok ()) m
  | Error err ->
      let unknown = with_id (Say.make
        ~ko:"등록 결과 미확인 · 다시 제출하기 전에 예약 번호를 확인하세요."
        ~en:"Creation unconfirmed · check the schedule id before resubmitting.") in
      submitted_write_error ~now ~label ~for_modal ~unknown err m

let harness_correction_read ~now ~notes_hash ~submission_id result (m : Model.t) =
  match m.inline_modal with
  | Some ({ correction_recovery = Some (Model.Checking_label submitted); _ } as modal)
    when modal.submitting && modal.submission_id = submission_id
         && Nav.equal_inline_action_kind modal.kind (Nav.Harness_overrule notes_hash) ->
      let notice = Say.make
          ~ko:"저장 미확인 · Ctrl+P로 새 판정 기록"
          ~en:"Save unconfirmed · Ctrl+P to append a new judgment" in
      let reviewed = Model.Reviewed_label
          { submitted; observed = Result.to_option result } in
      let modal = { modal with submitting = false; correction_recovery = Some reviewed;
                    error = Some (Say.resolve m.lang notice) } in
      let next = { m with inline_modal = Some modal } in
      let next, cmds = match result with
        | Ok _ -> next, []
        | Error err ->
            let context = Say.make ~ko:"최근 운영자 판정 조회" ~en:"Read latest operator judgment" in
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err next
      in
      Model.with_toast ~now ~level:Model.Toast_warning notice next, cmds
  | Some { correction_recovery = (None | Some (Model.Checking_label _ | Model.Reviewed_label _)); _ }
  | None -> m, []

let harness_overrule ~now ~notes_hash ~verdict ~modal_submission_id result m =
  let for_modal =
    submitted_modal ~modal_submission_id
      ~accept:(Nav.equal_inline_action_kind (Nav.Harness_overrule notes_hash)) m
  in
  let ack_scope = Msg.Ack_close_modal_and_refresh in
  let label = Say.make ~ko:"판정 정정" ~en:"Judgment correction" in
  match result with
  | Ok Masc_tui_protocol.Wire_verification.Correction_recorded ->
      let label = Say.make ~ko:"정정한 판정을 기록했습니다" ~en:"Correction recorded" in
      apply ~now ~label ~ack_scope ~for_modal (Ok ()) m
  | Ok Masc_tui_protocol.Wire_verification.Correction_follow_up_unconfirmed ->
      let label = Say.make ~ko:"판정 기록됨 · 후속 처리 미확인"
                    ~en:"Correction recorded · follow-up unconfirmed" in
      apply_with_level ~level:Model.Toast_warning ~now ~label ~ack_scope ~for_modal (Ok ()) m
  | Error err ->
      (match Msg.write_outcome err with
       | Msg.Write_refused -> apply ~now ~label ~ack_scope ~for_modal (Error err) m
       | Msg.Write_unknown ->
           let next, cmds =
             Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context:label err m
           in
           let notice = Say.make ~ko:"판정 기록 미확인" ~en:"Correction unconfirmed" in
           let next = Model.with_toast ~now ~level:Model.Toast_warning notice next in
           match for_modal, next.inline_modal with
           | Some _, Some modal ->
               let read = Cmd.Get_harness_correction { notes_hash; submission_id = modal_submission_id } in
               let checking = Say.make ~ko:"기록 미확인 · 운영자 판정 조회 중"
                                ~en:"Save unconfirmed · reading operator judgment" in
               let modal = { modal with correction_recovery = Some (Model.Checking_label verdict);
                                        error = Some (Say.resolve next.lang checking) } in
               { next with inline_modal = Some modal }, cmds @ [ Cmd.Http_get { epoch = next.epoch; req = read } ]
           | None, _ | Some _, None -> refresh_after_action (next, cmds))

let binding_change ~now ~modal_submission_id result (m : Model.t) =
  let open Masc_tui_protocol.Wire_connectors in
  (* The binding list is affected even when the operator has left its view. *)
  let runtime = Runtime_connectors_store.invalidate m.runtime in
  let m = { m with runtime } in
  let for_modal, ack_scope, label =
    match modal_submission_id with
    | Some modal_submission_id ->
        let form = submitted_modal ~modal_submission_id m
            ~accept:(Nav.equal_inline_action_kind Nav.Connector_form) in
        form, Msg.Ack_close_modal_and_refresh,
        Say.make ~ko:"커넥터 연결 설정 저장됨" ~en:"Connector binding saved"
    | None ->
        None, Msg.Ack_refresh_view,
        Say.make ~ko:"커넥터 연결 설정 해제됨" ~en:"Connector binding removed"
  in
  match result with
  | Ok observed ->
      let level, label = match observed with
        | Binding_as_written -> Model.Toast_success, label
        | Binding_read_unconfirmed ->
            Model.Toast_warning, Say.concat ~sep:" · "
              [ label; Say.make ~ko:"최신 목록 미확인" ~en:"Latest bindings unavailable" ]
        | Binding_now_different ->
            Model.Toast_warning, Say.concat ~sep:" · "
              [ label; Say.make ~ko:"다시 읽은 설정은 다릅니다" ~en:"Current bindings differ" ]
      in
      apply_with_level ~level ~now ~label ~ack_scope ~for_modal (Ok ()) m
  | Error err ->
      let label = Say.make ~ko:"커넥터 연결 변경" ~en:"Change connector binding" in
      (match Msg.write_outcome err with
       | Msg.Write_refused ->
           apply ~now ~label ~ack_scope ~for_modal (Error err) m |> refresh_after_action
       | Msg.Write_unknown ->
           let next, cmds = Update_incident.record_http_incident ~now
               ~source:Health.Source_client_http ~context:label err m in
           let notice = Say.make
             ~ko:"연결 설정 변경 미확인 · 다시 요청하기 전에 연결 목록을 확인하세요."
             ~en:"Binding change unconfirmed · check the list before resubmitting." in
           retain_and_refresh ~now ~for_modal notice next cmds)

let publication_notice label (receipt : Masc_tui_protocol.Wire_board_mutation.publication) =
  match receipt with
  | Published { unresolved = []; _ } -> Model.Toast_success, label
  | Published { unresolved; _ } ->
      let names = String.concat ", " unresolved |> Chat_secrets.scrub_secrets_in_text
        |> Text_util.sanitize_single_line in
      let notice = Say.make ~ko:("알림 대상 찾지 못함 · " ^ names)
          ~en:("Unresolved recipients · " ^ names) in
      Model.Toast_warning, Say.concat ~sep:" · " [ label; notice ]
  | Committed_without_reply id ->
      let id = Text_util.sanitize_single_line id in
      Model.Toast_warning,
      Say.make ~ko:("게시 후 응답 실패 · 다시 올리기 전에 글을 확인하세요 · " ^ id)
        ~en:("Posted but reply failed · check before resubmitting · " ^ id)

let board_create ~now ~modal_submission_id result m =
  let for_modal =
    submitted_modal ~modal_submission_id m ~accept:(fun kind ->
      Nav.equal_inline_action_kind kind Nav.Board_new_post
      || Nav.equal_inline_action_kind kind Nav.Board_goal_proposal)
  in
  let label = Say.make ~ko:"게시글 작성" ~en:"Board post" in
  let ack_scope = Msg.Ack_close_modal_and_refresh in
  let unconfirmed (next : Model.t) cmds =
    let notice = Say.make ~ko:"게시 결과 미확인 · 다시 올리기 전에 게시판을 확인하세요"
        ~en:"Publication unconfirmed · check the board before resubmitting" in
    let inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
      if ack_matches_modal ~for_modal modal then
        { modal with submitting = false; error = Some (Say.resolve next.lang notice) }
      else modal) next.inline_modal in
    Model.with_toast ~now ~level:Model.Toast_warning notice { next with inline_modal }, cmds
  in
  match result with
  | Ok (Masc_tui_protocol.Wire_board_mutation.Post_confirmed receipt) ->
      let level, label = publication_notice
          (Say.make ~ko:"게시글 작성 완료" ~en:"Board post created") receipt in
      apply_with_level ~level ~now ~label ~ack_scope ~for_modal (Ok ()) m
  | Ok Post_unconfirmed -> unconfirmed m []
  | Error err ->
      (match Msg.write_outcome err with
       | Msg.Write_refused -> apply ~now ~label ~ack_scope ~for_modal (Error err) m
       | Msg.Write_unknown ->
           let next, cmds =
             Update_incident.record_http_incident ~now ~source:Health.Source_client_http
               ~context:label err m
           in
           unconfirmed next cmds)

let mcp_failure_detail reason =
  let text =
    match Masc_tui_protocol.Wire_common.parse_response_json reason with
    | Ok ((`Assoc _ | `List _) as json) ->
        Secret_patterns.redact_json_by ~masks_key:Secret_key_name.is_secret
          ~on_string:Chat_secrets.scrub_secrets_in_text json
        |> Yojson.Safe.to_string
    | Ok (`String value) -> value
    | Ok (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _) | Error _ -> reason
  in
  Chat_secrets.scrub_secrets_in_text text
  |> Text_util.sanitize_single_line |> Chat_secrets.scrub_secrets_in_text

let numbered_mcp ~now ~modal_submission_id ~kind ~notice result m =
  let for_modal =
    submitted_modal ~modal_submission_id ~accept:(Nav.equal_inline_action_kind kind) m
  in
  let unknown =
    Say.make ~ko:"반영 여부 미확인 · 다시 보내기 전에 최신 기록을 확인하세요."
      ~en:"Write unconfirmed · check the current record before resubmitting."
  in
  match result with
  | Ok (Masc_tui_protocol.Wire_mcp_write.Recorded receipt) ->
      let level, label = notice receipt in
      apply_with_level ~now ~level ~label ~ack_scope:Msg.Ack_close_modal_and_refresh
        ~for_modal (Ok ()) m
  | Ok (Masc_tui_protocol.Wire_mcp_write.Refused reason) ->
      refused ~now ~for_modal ~reason:(mcp_failure_detail reason) m
  | Ok (Masc_tui_protocol.Wire_mcp_write.Unconfirmed reason) ->
      let detail = mcp_failure_detail reason in
      let short = Masc_tui_term.Grapheme.truncate_to_width ~max_width:240 ~ellipsis:"..." detail in
      let notice = Say.concat ~sep:" · " [unknown; Say.literal short] in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source:Health.Source_client_http
          ~summary:unknown ~detail ~status:Health.Resolved m.incidents
      in
      retain_and_refresh ~now ~for_modal notice { m with incidents } []
  | Error err ->
      submitted_write_error ~now ~label:(Msg.http_error_summary err) ~for_modal ~unknown err m

let with_record_id id notice =
  Say.concat ~sep:" · " [notice; Say.literal (Text_util.sanitize_single_line id)]

let task_create ~now ~modal_submission_id =
  numbered_mcp ~now ~modal_submission_id ~kind:Nav.Task_create_form
    ~notice:(fun task_id ->
      Model.Toast_success, with_record_id task_id (Say.make ~ko:"작업 생성 완료" ~en:"Task created"))

let task_transition ~now ~modal_submission_id ~task_id =
  numbered_mcp ~now ~modal_submission_id ~kind:(Nav.Task_transition_form { task_id })
    ~notice:(function
      | Masc_tui_protocol.Wire_task_write.Changed ->
          Model.Toast_success,
          with_record_id task_id (Say.make ~ko:"작업 상태 전환 완료" ~en:"Task transitioned")
      | Masc_tui_protocol.Wire_task_write.Unchanged ->
          Model.Toast_info,
          with_record_id task_id (Say.make ~ko:"작업 상태 변경 없음" ~en:"Task unchanged"))

let goal_upsert ~now ~modal_submission_id ~id =
  let open Masc_tui_protocol.Wire_goal_save in
  let notice { goal_id; events } =
    let level, message =
      match events with
      | Recorded ->
          Model.Toast_success,
          (match id with
           | Some _ -> Say.make ~ko:"목표 수정 완료" ~en:"Goal updated"
           | None -> Say.make ~ko:"목표 생성 완료" ~en:"Goal created")
      | Deferred ->
          Model.Toast_warning,
          Say.make ~ko:"목표 저장됨 · 이력 기록 재시도 대기" ~en:"Goal saved · event recording queued"
      | Unknown ->
          Model.Toast_warning,
          Say.make ~ko:"목표 저장됨 · 이력 기록 미확인" ~en:"Goal saved · event recording unconfirmed"
    in
    level, with_record_id goal_id message
  in
  numbered_mcp ~now ~modal_submission_id ~kind:(Nav.Goal_upsert_form id) ~notice

let goal_measure ~now ~modal_submission_id ~(target : Nav.goal_measure_target) =
  numbered_mcp ~now ~modal_submission_id ~kind:(Nav.Goal_measure_form target)
    ~notice:(fun () -> Model.Toast_success,
      with_record_id target.goal_id (Say.make ~ko:"측정값을 기록했습니다" ~en:"Measurement recorded"))

let refresh_group_choices ((next : Model.t), cmds) =
  let open Masc_tui_protocol in
  (* The schema lists empty groups before the roster has a member to show. *)
  match next.config.target with
  | Wire_config.Target_runtime -> (next, cmds)
  | Wire_config.Target_keeper _ | Wire_config.Target_keeper_create ->
      let config =
        { next.config with schema = Observed.invalidate next.config.schema }
      in
      let refresh =
        Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_config_schema config.target }
      in
      ({ next with config }, refresh :: cmds)

let keeper_group_create ~now ~modal_submission_id ~group_id result (m : Model.t) =
  let open Masc_tui_protocol in
  let for_modal =
    submitted_modal ~modal_submission_id m
      ~accept:(Nav.equal_inline_action_kind Nav.Keeper_group_create_form)
  in
  match result with
  | Ok (Wire_keeper_group.Refused reason) -> refused ~now ~for_modal ~reason m
  | Error err ->
      let label =
        Say.make ~ko:"그룹을 만들었는지 확인하지 못했습니다. 그룹 목록을 확인하세요."
          ~en:"Group creation unconfirmed. Check the group list before retrying."
      in
      let next, cmds =
        apply ~now ~label ~ack_scope:Msg.Ack_close_modal ~for_modal (Error err) m
      in
      (match Msg.write_outcome err with
       | Msg.Write_refused -> next, cmds
       | Msg.Write_unknown ->
           (* A 2xx GraphQL reply can itself contain an error. Only a matching
              group ID confirms creation, even if the file now exists. *)
           let next = Model.with_toast ~now ~level:Model.Toast_error label next in
           refresh_group_choices (next, cmds))
  | Ok Wire_keeper_group.Created ->
      let label =
        Say.make
          ~ko:(group_id ^ " 그룹을 만들었습니다. Keeper 설정에서 그룹을 고르세요.")
          ~en:("Created " ^ group_id ^ ". Choose the group in Keeper settings.")
      in
      apply ~now ~label ~ack_scope:Msg.Ack_close_modal ~for_modal (Ok ()) m
      |> refresh_group_choices
