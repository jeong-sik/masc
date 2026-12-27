open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals
open Update_action_reads
open Update_action_steps

let as_admin ~now (m : Model.t) act =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Denied reason -> rbac_denied_toast ~now reason m
  | Allowed -> act ()

let removing ~now (m : Model.t) ~ko ~en what req =
  ( Model.with_toast ~now ~level:Model.Toast_info
      (Say.make ~ko:(ko ^ ": " ^ what) ~en:(en ^ ": " ^ what))
      m
  , [ Cmd.Http_post { epoch = m.epoch; req } ] )

let delete_skill ~now m reference =
  Update_slash.execute ~now m (Slash.Skill (Slash.Skill_delete reference))

let reject_verification ~now (m : Model.t) id =
  let is_it (v : Wire_verification.verification_request) = String.equal v.request_id id in
  match List.find_opt is_it (Work_store.verifications_list m.work) with
  | Some v -> Work_decisions.reject_verification_request ~now m v
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"검증 요청을 찾을 수 없습니다" ~en:"Verification request not found")
          m
      , [] )

let in_pipeline ~now (m : Model.t) =
  let in_card = m.nav.pane_index = 1 in
  if in_card && Pane_layout.work_pipeline_verifs_visible m then
    match Work_store.selected_verification m.work with
    | Some v -> Work_decisions.reject_verification_request ~now m v
    | None -> (m, [])
  else if in_card && Pane_layout.work_pipeline_has_linked_card m then
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Work_scroll_limits.hidden_verif_toast_msg m)
        m
    , [] )
  else
    match Work_store.selected_goal m.work with
    | Some g -> goal_action_on_stop ~now m g
    | None -> (m, [])

let delete_gate_rule ~now (m : Model.t) =
  match Work_store.selected_gate_rule m.work with
  | None -> (m, [])
  | Some rule ->
      as_admin ~now m (fun () ->
          let gate_snapshot = Observed.invalidate m.work.gate_snapshot in
          removing ~now
            { m with work = { m.work with gate_snapshot } }
            ~ko:"Always-Approve 규칙 삭제 중" ~en:"Deleting Always-Approve rule" rule.id
            (Post_gate_rule_delete { id = rule.id }))

let in_work ~now (m : Model.t) =
  match m.work.active_tab with
  | Work_pipeline -> in_pipeline ~now m
  | Work_tasks -> (
      match Work_store.selected_task m.work with
      | Some task -> Nav_forms.open_inline_modal m (Nav.Task_cancel task.id)
      | None -> (m, []))
  | Work_harness ->
      open_harness_overrule_for_selected ~verdict:Wire_verification.Harness_reject ~now m
  | Work_inbox -> (
      match m.work.inbox_subview with
      | Inbox_rules -> delete_gate_rule ~now m
      | Inbox_queue | Inbox_history -> (m, []))
  | Work_schedules | Work_candle_scorecard -> (m, [])

let in_prompts_presets ~now (m : Model.t) =
  match m.runtime.pp_section with
  | Sec_prompts ->
      as_admin ~now m (fun () ->
          match Runtime_prompts_store.selected_prompt_item m.runtime with
          | Some { key; _ } ->
              removing ~now m ~ko:"프롬프트 오버라이드 해제 중" ~en:"Clearing prompt override" key
                (Post_prompt_override { key; value = None; modal_submission_id = None })
          | None -> (m, []))
  | Sec_presets ->
      as_admin ~now m (fun () ->
          match Runtime_prompts_store.selected_preset_manifest m.runtime with
          | Some { name; _ } ->
              removing ~now m ~ko:"프리셋 삭제 중" ~en:"Deleting preset" name
                (Post_preset_delete { name })
          | None -> (m, []))
  | Sec_async_requests -> (m, [])

let in_runtime ~now (m : Model.t) =
  match m.runtime.active_tab with
  | Runtime_addons_browser
    when m.runtime.addon_view = Installations
         && m.nav.pane_index = 0
         && not (Model.is_zoomed_active m) ->
      as_admin ~now m (fun () -> open_selected_addon_removal ~now m)
  | Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      | Tools_keeper_skills when Pane_focus.detail_pane_focused ~detail_index:1 m -> (
          match Runtime_skills_store.selected_skill_surface m.runtime with
          | Some { reference; _ } -> delete_skill ~now m reference
          | None -> (m, []))
      | Tools_prompts_presets -> in_prompts_presets ~now m
      | Tools_usage_calls | Tools_catalog_tree | Tools_keeper_skills | Tools_quality_gate ->
          (m, []))
  | Runtime_addons_browser | Runtime_connectors | Runtime_models | Runtime_job_runs
  | Runtime_efficiency_spend ->
      (m, [])

let in_keepers (m : Model.t) =
  let ask = open_keeper_lifecycle_modal m in
  match (selected_keeper_for_lifecycle m, selected_keeper_name_for_lifecycle m) with
  | Some { name; paused = true; _ }, _ -> ask ~keeper:name ~default_action:"shutdown"
  | Some { name; paused = false; _ }, _ | None, Some name ->
      ask ~keeper:name ~default_action:"pause"
  | None, None -> (m, [])

let entity_reject_or_cancel ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some (Verification_inspector id) -> reject_verification ~now m id
    | Some (Skill_inspector reference) -> delete_skill ~now m reference
    | Some (Tool_inspector _ | Exact_run_inspector _ | File_inspector _) -> (m, [])
    | None -> (
        match m.nav.workspace with
        | Work -> in_work ~now m
        | Runtime -> in_runtime ~now m
        | Keepers -> in_keepers m
        | Knowledge when Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board ->
            open_board_author ~now ~operation:`Closure m
        | Pulse | Knowledge | Infra -> (m, []))
