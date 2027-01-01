open Masc_tui_core
open Masc_tui_protocol

let available (m : Model.t) =
  Rbac.can_admin m.auth_session
  && Option.is_none m.nav.overlay && Option.is_none m.ask_modal
  && Option.is_none (Model.active_machine_view m)
  && not (Pane_focus.is_text_capture_active m)
  && not (Model.is_too_small_viewport m.viewport)

let active (m : Model.t) =
  Rbac.can_admin m.auth_session && Option.is_none m.ask_modal
  && Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Ask_answer)
  && match m.runtime.study_session.page with
     | Study_session.Dormant -> false
     | Loading | No_answers | Grades _ | Failed _ -> true

let waiting (m : Model.t) =
  if not (Rbac.can_admin m.auth_session) || Observed.is_stale m.runtime.lane_addon_asks then []
  else Runtime_addons_store.open_lane_addon_asks m.runtime

(* A refresh may reorder the snapshot. Break ties by the two parts of
   the question id so moving forward visits every waiting question. *)
let by_arrival (a : Wire_lane_addons.lane_addon_ask_row) (b : Wire_lane_addons.lane_addon_ask_row) =
  let time = Float.compare a.asked_at b.asked_at in
  if time <> 0 then time
  else
    let owner = String.compare a.declaration_id b.declaration_id in
    if owner <> 0 then owner else String.compare a.ask_id b.ask_id

let earlier held ask =
  match held with
  | Some first when by_arrival first ask <= 0 -> held
  | Some _ | None -> Some ask

let announced m = List.fold_left earlier None (waiting m)

let next_question (m : Model.t) =
  match m.ask_modal with
  | Some ({ lane_addon_declaration_id = Some owner; editing_free_text = false;
            submitting = false; error = None; _ } as modal)
    when Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Ask_answer) ->
      let rows = waiting m in
      let here (ask : Wire_lane_addons.lane_addon_ask_row) =
        String.equal ask.declaration_id owner && String.equal ask.ask_id modal.ask.ask_id in
      Option.bind (List.find_opt here rows) (fun current ->
        let after, before = List.fold_left (fun (after, before) row ->
            let order = by_arrival row current in
            if order > 0 then earlier after row, before
            else if order < 0 then after, earlier before row
            else after, before) (None, None) rows in
        match after with Some _ -> after | None -> before)
  | Some _ | None -> None

let frame (m : Model.t) =
  let nav =
    { m.nav with overlay = Some Nav.Ask_answer; return_overlay = None;
                 filter_focused = false; sidebar_focused = false }
  in
  { m with nav; inline_modal = None; ask_modal = None;
           drafts = Drafts.set_focus false m.drafts;
           config = Config_store.cancel_edit_field m.config }

let show_question row (m : Model.t) =
  let modal = Ask_modal_draft.ask_modal_for_lane_addon ~lang:m.lang row in
  let runtime = { m.runtime with study_session = Study_session.leave m.runtime.study_session } in
  Ask_modal_draft.ask_modal_open (frame { m with runtime }) modal, []

let apply (m : Model.t) (study_session, read) =
  let cmd request = Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_study request } in
  { m with runtime = { m.runtime with study_session } },
  List.map cmd (Option.to_list read)

let show query (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied _ -> m, []
  | Rbac.Allowed ->
      let session, request = Study_session.open_sheet query m.runtime.study_session in
      apply (frame m) (session, Some request)

let recorded ~declaration_id ~ask_id (m : Model.t) =
  let m =
    Ask_modal_draft.forget_ask ~owner:(Answer_guard.Installation declaration_id) ~ask_id m
  in
  let keep (row : Wire_lane_addons.lane_addon_ask_row) =
    not (String.equal declaration_id row.declaration_id && String.equal ask_id row.ask_id)
  in
  let lane_addon_asks =
    m.runtime.lane_addon_asks |> Observed.map (List.filter keep) |> Observed.invalidate
  in
  { m with runtime = { m.runtime with lane_addon_asks } },
  Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } }

type recovery = Unavailable | Check_record | Checking

let recovery (m : Model.t) =
  let session = m.runtime.study_session in
  match m.ask_modal with
  | Some ({ opens_study = true; lane_addon_declaration_id = Some declaration_id; _ } as modal)
    when Rbac.can_admin m.auth_session && not modal.editing_free_text
         && Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Ask_answer) ->
      let lookup = Wire_study.Resolve { declaration_id; ask_id = modal.ask.ask_id } in
      if modal.submitting then
        if session.read <> Idle && session.request.query = lookup then Checking
        else Unavailable
      else if Option.is_some modal.error || Ask_modal_draft.ask_live_status m modal = Ask_live_closed
      then Check_record
      else Unavailable
  | Some _ | None -> Unavailable

(* A transport failure can arrive after the write. Keep the window open
   until this exact installation and question turn up as answered. *)
let check_record (m : Model.t) =
  match recovery m, m.ask_modal with
  | Check_record, Some ({ lane_addon_declaration_id = Some declaration_id; _ } as modal) ->
      let query = Wire_study.Resolve { declaration_id; ask_id = modal.ask.ask_id } in
      let session, request = Study_session.open_sheet query m.runtime.study_session in
      let ask_modal = Some { modal with submitting = true } in
      apply { m with ask_modal } ({ session with page = Dormant }, Some request)
  | (Unavailable | Check_record | Checking), (Some _ | None) -> m, []

let refresh (m : Model.t) =
  if active m then apply m (Study_session.refresh m.runtime.study_session)
  else m, []

let changed (m, cmds) =
  let next, reads = refresh m in
  next, cmds @ reads

let failure err =
  let reason = Msg.http_error_summary err in
  match err with
  | Msg.Workspace_mismatch _ | Msg.Http_error { status = (401 | 403); _ } ->
      Study_session.Access_changed reason
  | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ -> Study_session.Read_failed reason

let receive_check ~now result (modal : Model.ask_modal) (m : Model.t) =
  let matches owner id =
    modal.lane_addon_declaration_id = Some owner && String.equal modal.ask.ask_id id in
  let confirmed declaration_id ask_id query =
    let next, refresh = recorded ~declaration_id ~ask_id m in
    let next = Model.with_toast ~now ~level:Model.Toast_success
        (Say.make ~ko:"저장된 답안을 확인했어요." ~en:"Found the recorded answer.") next in
    let next, reads = show query next in
    next, refresh :: reads
  in
  match result with
  | Ok (Wire_study.Latest_answer (Some target)) when matches target.declaration_id target.ask_id ->
      confirmed target.declaration_id target.ask_id (Wire_study.Snapshot target)
  | Ok (Recorded_awaiting_worker { declaration_id; ask_id }) when matches declaration_id ask_id ->
      confirmed declaration_id ask_id (Wire_study.Resolve { declaration_id; ask_id })
  | Ok (Latest_answer _ | Recorded_awaiting_worker _ | Results _) | Error _ ->
      let error, next, cmds = match result with
        | Ok _ ->
            Say.make ~ko:"이 퀴즈의 풀이를 아직 찾지 못했어요." ~en:"No recorded answer found for this quiz yet.",
            m, []
        | Error err ->
            let next, cmds =
              Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "study")
                ~context:(Say.make ~ko:"답안 기록 확인" ~en:"Check recorded answer") err m
            in
            Msg.http_error_summary err, next, cmds
      in
      let ask_modal = Option.map (fun (current : Model.ask_modal) ->
          { current with submitting = false; error = Some error }) next.ask_modal in
      let study_session = Study_session.leave next.runtime.study_session in
      { next with ask_modal; runtime = { next.runtime with study_session } }, cmds

let receive ~now ~generation result (m : Model.t) =
  let stale () =
    match result with
    | Ok _ -> (m, [])
    | Error err ->
        Update_reply_failure.stale_err_reply ~now ~source:(Health.Source_runtime "study")
          ~ko:"풀이 기록 조회" ~en:"Study results" err m
  in
  let session = m.runtime.study_session in
  if generation <> session.request.generation || session.read = Idle then stale ()
  else match m.ask_modal with
  | Some modal when recovery m = Checking -> receive_check ~now result modal m
  | Some _ -> stale ()
  | None when not (active m) -> stale ()
  | None ->
    let next, cmds = apply m
      (Study_session.receive ~generation (Result.map_error failure result) session) in
    match result with
    | Ok _ -> next, cmds
    | Error err ->
        let next, notices =
          Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "study")
            ~context:(Say.make ~ko:"풀이 기록 조회" ~en:"Study results") err next
        in
        next, notices @ cmds
