open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_modals
open Update_action_reads

let info ~now say m = Model.with_toast ~now ~level:Model.Toast_info say m

let export ~now (m : Model.t) (artifact : Wire_artifacts.artifact_entry) =
  let ext =
    Wire_artifacts.artifact_extension (Wire_artifacts.artifact_format_of_entry artifact)
  in
  let content_opt =
    Option.map (fun (d : Wire_artifacts.published_artifact_detail) -> d.content)
      (Knowledge_documents_store.artifact_detail_for_entry artifact m.knowledge)
  in
  ( info ~now
      (Say.make
         ~ko:(Printf.sprintf "%s 파일 내보내는 중…" ext)
         ~en:(Printf.sprintf "Exporting %s…" ext))
      m
  , [
      Cmd.Export_artifact
        {
          epoch = m.epoch;
          id = artifact.id;
          revision = Knowledge_documents_store.artifact_revision_to_read artifact m.knowledge;
          filename_stem =
            (if String.trim artifact.title <> "" then artifact.title else artifact.id);
          ext;
          content_opt;
          open_after = false;
        };
    ] )

(* The arguments the tool requires, each with an empty value to fill in. *)
let execute_tool (m : Model.t) tool_name =
  let required =
    match Runtime_mcp_store.mcp_tool_schema_for ~name:tool_name m.runtime with
    | Some schema -> schema.required_params
    | None -> []
  in
  let args = List.map (Printf.sprintf "%S: \"\"") required in
  Nav_forms.open_inline_modal m
    (Nav.Tool_execute_form
       { tool_name = Some tool_name; args_json = "{" ^ String.concat ", " args ^ "}" })

let edit_skill ~now m reference =
  Update_slash.execute ~now m (Slash.Skill (Slash.Skill_edit reference))

(* The whole page: a search left in the settings would hide part of it. *)
let settings_page ~target tab (m : Model.t) =
  Nav_open.open_settings_at ~target tab
    { m with config = Config_store.set_search_query "" m.config }

let memory_evolution (m : Model.t) =
  let next =
    {
      m with
      knowledge =
        Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_evolution m.knowledge;
    }
  in
  (next, View_fetches.fetches_for_current_view next)

let in_knowledge ~now (m : Model.t) =
  match m.knowledge.active_tab with
  | Knowledge_wiki -> (
      match Knowledge_documents_store.selected_wiki_slug m.knowledge with
      | Some slug -> open_wiki_edit_modal ~now m ~slug
      | None -> (m, []))
  | Knowledge_memory -> (
      match m.knowledge.memory_subview with
      | Mem_diff_flow -> memory_evolution m
      | Mem_health_ledger | Mem_context -> (m, []))
  | Knowledge_board -> open_board_author ~now ~operation:`Edit m
  | Knowledge_artifacts | Knowledge_studio -> (m, [])

let in_keepers (m : Model.t) =
  let of_keeper open_page =
    match Model.selected_keeper_name m with
    | Some name -> open_page ~target:(Wire_config.Target_keeper name)
    | None -> (m, [])
  in
  let chat_keeper =
    if Model.is_personal_keepers_mode m then None else Model.selected_keeper_name m
  in
  let in_detail = m.nav.pane_index >= 1 || Model.is_zoomed_active m in
  match m.fleet.keeper_dive_tab with
  (* The notice in the chat names this key whichever pane has the focus. *)
  | Keeper_chat ->
      Option.bind chat_keeper (fun keeper -> Update_action_steps.take_back_message ~keeper m)
      |> Option.fold ~none:(m, []) ~some:Update_action_focus.focus_composer
  | Keeper_work_sandbox | Keeper_config | Keeper_memory | Keeper_trace | Keeper_identity
    when not in_detail ->
      (m, [])
  | Keeper_work_sandbox ->
      of_keeper (fun ~target -> settings_page ~target Nav.Settings_sandbox_ssh m)
  | Keeper_config ->
      of_keeper (fun ~target ->
          Nav_open.open_settings_at ~target Nav.Settings_keepers_companies m)
  | Keeper_memory ->
      memory_evolution { m with nav = { m.nav with keeper_detail_scroll_offset = 0 } }
  | Keeper_trace | Keeper_identity -> (m, [])

let in_addons ~now (m : Model.t) =
  if m.runtime.addon_view = Catalog then
    match Runtime_addons_store.catalog_action_preview m.runtime with
    | Ok (preview, carried) -> Addon_declaration_draft.create m preview ~carried
    | Error reason -> info ~now reason m, []
  else
    match Runtime_addons_store.selected_addon_instance m.runtime with
    | Some { instance_id; action_selector; _ } ->
        Nav_forms.open_inline_modal m (Nav.Addon_invoke_action { instance_id; action_selector })
    | None ->
        ( info ~now
            (Say.make ~ko:"액션을 호출할 Add-on을 선택하세요"
               ~en:"Select an addon instance to invoke an action")
            m
        , [] )

let in_runtime ~now (m : Model.t) =
  match m.runtime.active_tab with
  | Runtime_addons_browser -> in_addons ~now m
  | Runtime_connectors ->
      settings_page ~target:Wire_config.Target_runtime Nav.Settings_voice_integrations m
  | Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      | Tools_keeper_skills when Pane_focus.detail_pane_focused ~detail_index:1 m -> (
          match Runtime_skills_store.selected_skill_surface m.runtime with
          | Some { reference; _ } -> edit_skill ~now m reference
          | None -> (m, []))
      | Tools_prompts_presets -> (
          match m.runtime.pp_section with
          | Sec_prompts -> (
              match Runtime_prompts_store.selected_prompt_item m.runtime with
              | Some { key; _ } ->
                  Update_slash.execute ~now m
                    (Slash.Prompt (Slash.Prompt_set { key; value = None }))
              | None -> (m, []))
          | Sec_presets | Sec_async_requests -> (m, []))
      | Tools_usage_calls | Tools_catalog_tree | Tools_keeper_skills | Tools_quality_gate ->
          (m, []))
  | Runtime_models | Runtime_job_runs | Runtime_efficiency_spend -> (m, [])

let in_work ~now (m : Model.t) =
  match m.work.active_tab with
  | Work_pipeline ->
      if m.nav.pane_index = 1 && Pane_layout.work_pipeline_verifs_visible m then (m, [])
      else (
        match Work_store.selected_goal m.work with
        | Some goal -> open_goal_upsert_modal m ~goal ()
        | None ->
            ( info ~now
                (Say.make ~ko:"편집할 목표를 선택하세요" ~en:"Select a goal to edit")
                m
            , [] ))
  | Work_candle_scorecard ->
      settings_page ~target:Wire_config.Target_runtime Nav.Settings_board_memory_candle m
  | Work_tasks | Work_schedules | Work_inbox | Work_harness -> (m, [])

let in_infra (m : Model.t) =
  match m.infra.active_tab with
  | Infra_sandboxes -> (
      let page target = settings_page ~target Nav.Settings_sandbox_ssh m in
      match (Model.selected_sandbox_keeper m, m.infra.sandbox_target) with
      | Some name, _ -> page (Wire_config.Target_keeper name)
      | None, Browse_sandboxes -> page Wire_config.Target_runtime
      | None, Target_keeper _ -> (m, []))
  | Infra_repos_changes | Infra_code | Infra_activity_logs -> (m, [])

let edit_or_export ~now (m : Model.t) =
  match active_artifact_target m with
  | Some artifact -> export ~now m artifact
  | None when Option.is_some m.nav.overlay -> (m, [])
  | None -> (
      match Model.active_inspector m with
      | Some (Tool_inspector name) -> execute_tool m name
      | Some (Skill_inspector reference) -> edit_skill ~now m reference
      | Some (Exact_run_inspector _ | File_inspector _ | Verification_inspector _) -> (m, [])
      | None -> (
          match m.nav.workspace with
          | Work -> in_work ~now m
          | Knowledge -> in_knowledge ~now m
          | Keepers -> in_keepers m
          | Runtime -> in_runtime ~now m
          | Infra -> in_infra m
          | Pulse -> (m, [])))

let in_editor ~now (m : Model.t) target say =
  match Rbac_policy.decide_editor_target m.auth_session target with
  | Denied reason -> Notice.denied ~now reason m
  | Allowed -> (info ~now say m, [ Cmd.Open_editor_escape_hatch target ])

let open_external_editor ~now (m : Model.t) =
  match m.nav.overlay with
  | Some (Settings _) -> Update_action_exports.open_external ~now m
  | Some
      ( Palette | Incidents | Queue_context _ | Inline_action _ | Ask_answer | Account | Help
      | System_gate _ ) ->
      (m, [])
  | None when Option.is_some (Model.active_inspector m) -> (m, [])
  | None -> (
      match m.nav.workspace with
      | Runtime ->
          in_editor ~now m Cmd.Edit_runtime_toml
            (Say.make ~ko:"편집할 런타임 설정을 읽는 중…"
               ~en:"Loading runtime configuration for editing…")
      | Knowledge when Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_wiki -> (
          match Knowledge_documents_store.selected_wiki_slug m.knowledge with
          | Some slug ->
              in_editor ~now m (Cmd.Edit_wiki_page slug)
                (Say.make
                   ~ko:("외부 편집기로 Wiki 열기: " ^ slug)
                   ~en:("Opening wiki page in $EDITOR: " ^ slug))
          | None -> (m, []))
      | Knowledge | Work | Keepers | Infra | Pulse -> (m, []))
