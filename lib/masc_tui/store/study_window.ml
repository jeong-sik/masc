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

let announced (m : Model.t) =
  if not (Rbac.can_admin m.auth_session) || Observed.is_stale m.runtime.lane_addon_asks then None
  else
    let choose held (ask : Wire_lane_addons.lane_addon_ask_row) =
      match held with
      | Some (first : Wire_lane_addons.lane_addon_ask_row) when first.asked_at <= ask.asked_at ->
          held
      | Some _ | None -> Some ask
    in
    List.fold_left choose None (Runtime_addons_store.open_lane_addon_asks m.runtime)

let frame (m : Model.t) ask_modal =
  let nav =
    { m.nav with overlay = Some Nav.Ask_answer; return_overlay = None;
                 filter_focused = false; sidebar_focused = false }
  in
  { m with nav; inline_modal = None; ask_modal;
           drafts = Drafts.set_focus false m.drafts;
           config = Config_store.cancel_edit_field m.config }

let show_question row (m : Model.t) =
  let modal = Ask_modal_draft.ask_modal_for_lane_addon ~lang:m.lang row in
  frame m (Some modal), []

let apply (m : Model.t) (study_session, read) =
  let cmd request = Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_study request } in
  { m with runtime = { m.runtime with study_session } },
  List.map cmd (Option.to_list read)

let show query (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied _ -> m, []
  | Rbac.Allowed ->
      let session, request = Study_session.open_sheet query m.runtime.study_session in
      apply (frame m None) (session, Some request)

let refresh (m : Model.t) =
  if active m then apply m (Study_session.refresh m.runtime.study_session)
  else m, []

let changed (m, cmds) =
  let next, reads = refresh m in
  next, cmds @ reads

let receive ~now ~generation result (m : Model.t) =
  let session = m.runtime.study_session in
  if not (active m) || generation <> session.request.generation || session.read = Idle then m, []
  else
    let next, cmds = apply m
      (Study_session.receive ~generation (Result.map_error Msg.http_error_summary result) session) in
    match result with
    | Ok _ -> next, cmds
    | Error err ->
        let next, notices =
          Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "study")
            ~context:(Say.make ~ko:"풀이 기록 조회" ~en:"Study results") err next
        in
        (* A worker can retire during an observation. A change during that
           read, or a failed refresh of a visible grade, gets a fresh address.
           A failed first load still waits for a notice or the user's retry. *)
        match err with
        | Msg.Workspace_mismatch _ | Msg.Http_error { status = (401 | 403); _ } -> next, notices
        | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ ->
            let was_showing = match session.page with
              | Grades _ -> true
              | Dormant | Loading | No_answers | Failed _ -> false
            in
            if was_showing || session.read = Changed then changed (next, notices)
            else next, notices
