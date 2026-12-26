open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals
open Update_action_steps

let info ~now say m = (Model.with_toast ~now ~level:Model.Toast_info say m, [])

let naming_a_keeper (m : Model.t) =
  m.config
  |> Config_store.set_target Wire_config.Target_keeper_create
  |> Config_store.set_tab Nav.Settings_keepers_companies
  |> Config_store.begin_edit_new_keeper_name

(* The settings are open already. *)
let in_settings ~now (m : Model.t) =
  if
    Config_store.equal_config_target m.config.target Wire_config.Target_keeper_create
    || Nav.equal_settings_tab m.config.active_tab Nav.Settings_keepers_companies
  then
    let nav = { m.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) } in
    let next =
      { m with nav; config = naming_a_keeper m }
      |> Model.with_toast ~now ~level:Model.Toast_info
           (Say.make ~ko:"새 Keeper 이름을 입력하고 Enter를 누르세요"
              ~en:"Type new keeper name and press Enter")
    in
    let schema = Cmd.Get_config_schema Wire_config.Target_keeper_create in
    let cmds = View_fetches.fetches_for_current_view next in
    if Cmd.reads schema cmds then (next, cmds)
    else (next, Cmd.Http_get { epoch = next.epoch; req = schema } :: cmds)
  else
    info ~now
      (Say.make ~ko:"설정 저장은 Ctrl+S를 사용하세요" ~en:"Use Ctrl+S to save config changes")
      m

let new_skill ~now m = Update_slash.execute ~now m (Slash.Skill Slash.Skill_new)

let in_knowledge ~now (m : Model.t) =
  match m.knowledge.active_tab with
  | Knowledge_board -> Nav_forms.open_inline_modal m Nav.Board_new_post
  | Knowledge_artifacts
    when Pane_focus.is_artifact_doc_search_active m
         && not (String.equal (String.trim m.knowledge.artifact_search_query) "") ->
      step_artifact_search ~now ~delta:1 m
  | Knowledge_wiki | Knowledge_artifacts | Knowledge_studio | Knowledge_memory -> (m, [])

let in_work ~now (m : Model.t) =
  match m.work.active_tab with
  | Work_pipeline -> open_goal_upsert_modal m ()
  | Work_tasks -> Nav_forms.open_inline_modal m Nav.Task_create_form
  | Work_schedules -> Nav_forms.open_schedule_form_populated m
  | Work_harness ->
      open_harness_overrule_for_selected ~verdict:Wire_verification.Harness_reject ~now m
  | Work_inbox | Work_candle_scorecard ->
      info ~now
        (Say.make
           ~ko:"Goal 생성은 Goal, Task 생성은 Task, 예약 생성은 예약 탭에서 [n]을 누르세요"
           ~en:
             "Press [n] on Goals to create a Goal, Tasks to add a Task, or Schedules to add a schedule")
        m

let in_runtime ~now (m : Model.t) =
  match m.runtime.active_tab with
  | Runtime_connectors -> open_connector_form_populated m
  | Runtime_addons_browser -> (
      match m.runtime.addon_view with
      | Installations -> open_addon_attach_modal `Manual m
      | Catalog -> (
          match Runtime_addons_store.selected_catalog_preview m.runtime with
          | Some (preview, _) -> open_addon_attach_modal (`Package preview) m
          | None ->
              info ~now (Say.make ~ko:"[Enter]로 패키지를 먼저 확인하세요"
                ~en:"Press [Enter] to preview this package first") m)
      | Logs _ | History | Browser -> m, [])
  | Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      | Tools_keeper_skills -> new_skill ~now m
      | Tools_prompts_presets -> (
          match m.runtime.pp_section with
          | Sec_presets -> Nav_forms.open_inline_modal m Nav.Preset_create_form
          | Sec_prompts | Sec_async_requests -> (m, []))
      | Tools_usage_calls | Tools_catalog_tree | Tools_quality_gate -> (m, []))
  | Runtime_models | Runtime_job_runs | Runtime_efficiency_spend -> (m, [])

let in_infra (m : Model.t) =
  match m.infra.active_tab with
  | Infra_repos_changes -> Nav_forms.open_inline_modal m Nav.Repo_add_form
  | Infra_sandboxes | Infra_code | Infra_activity_logs -> (m, [])

let create_new ~now (m : Model.t) =
  match m.nav.overlay with
  | Some (Settings _) -> in_settings ~now m
  | Some
      ( Palette | Incidents | Queue_context _ | Inline_action _ | Ask_answer | Account | Help
      | System_gate _ ) ->
      (m, [])
  | None when Sidebar_layout.sidebar_has_focus m -> (m, [])
  | None -> (
      match Model.active_inspector m with
      | Some (Skill_inspector _) -> new_skill ~now m
      | Some
          ( Verification_inspector _ | Tool_inspector _ | Exact_run_inspector _
          | File_inspector _ ) ->
          (m, [])
      | None -> (
          match m.nav.workspace with
          | Pulse -> Nav_forms.open_inline_modal m Nav.Board_new_post
          | Work -> in_work ~now m
          | Knowledge -> in_knowledge ~now m
          | Keepers ->
              Nav_open.open_overlay
                { m with config = naming_a_keeper m }
                (Nav.Settings Nav.Settings_keepers_companies)
          | Runtime -> in_runtime ~now m
          | Infra -> in_infra m))
