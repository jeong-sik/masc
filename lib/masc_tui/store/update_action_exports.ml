open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads
open Update_action_modals
open Update_action_steps

let copy_selected ~now (m : Model.t) =
  let copy_artifact_body (a : Wire_knowledge.artifact_entry) =
    let fmt_label =
      match Wire_knowledge.artifact_format_of_entry a with
      | `Html -> "HTML"
      | `Markdown -> "Markdown"
    in
    match Knowledge_store.artifact_detail_for_entry a m.knowledge with
    | Some detail ->
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "%s 본문 복사 중 (%dB)" fmt_label
                      (String.length detail.content))
               ~en:(Printf.sprintf "Copying %s body (%dB)" fmt_label
                      (String.length detail.content)))
            m
        , [ Cmd.Copy_clipboard detail.content ] )
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "%s 본문 불러와 복사 중…" fmt_label)
               ~en:(Printf.sprintf "Fetching %s body to copy…" fmt_label))
            m
        , [
            Cmd.Fetch_artifact_and_copy
              { epoch = m.epoch; id = a.id; revision = Some a.revision };
          ] )
  in
  let artifact_target_opt =
    match m.nav.overlay with
    | Some (Nav.System_gate Nav.Media_viewer) -> (
        match m.image_inspector with
        | Some _ -> `Other
        | None -> (
            match Model.focused_artifact m with
            | Some a -> `Artifact a
            | None -> `Other))
    | Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Incidents
        | Nav.Account
        | Nav.Help
        | Nav.System_gate
            (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) ) ->
        `Other
    | None -> (
        match Model.active_inspector m with
        | Some _ -> `Other
        | None ->
            if
              Nav.equal_workspace m.nav.workspace Nav.Knowledge
              && Nav.equal_knowledge_tab m.knowledge.active_tab
                   Nav.Knowledge_artifacts
            then
              match Knowledge_store.selected_artifact m.knowledge with
              | Some a -> `Artifact a
              | None -> `Other
            else `Other)
  in
  match artifact_target_opt with
  | `Artifact art -> copy_artifact_body art
  | `Other
    when Option.is_none m.nav.overlay
         && Option.is_none (Model.active_inspector m)
         && Nav.equal_workspace m.nav.workspace Nav.Work
         && Nav.equal_work_tab m.work.active_tab Nav.Work_harness ->
      open_harness_overrule_for_selected ~verdict:"approve" ~now m
  | `Other ->
  let copy_identity_for ~name =
    let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
    match ks.github_login.device_code with
    | Some code -> Some code
    | None -> (
        match ks.oauth_pending_login with
        | Some { Keeper_context_store.login = Wire_keeper_context.Oauth_login_exchange ex; _ } ->
            Some ex.authorize_url
        | Some { Keeper_context_store.login = Wire_keeper_context.Oauth_login_direct _; _ }
        | None ->
            Some name)
  in
  let text_opt =
    match m.nav.overlay with
    | Some (Nav.Inline_action Nav.Btw_query) -> (
        match m.drafts.btw with
        | Drafts.Btw_answered { reply; _ }
          when not (String.equal (String.trim reply) "") ->
            Some (Chat_transcript.scrub_secrets_in_text reply)
        | Drafts.Btw_streaming { buffer; _ }
          when not (String.equal (String.trim buffer) "") ->
            Some (Chat_transcript.scrub_secrets_in_text buffer)
        | Drafts.Btw_answered _
        | Drafts.Btw_streaming _
        | Drafts.Btw_idle
        | Drafts.Btw_sending _
        | Drafts.Btw_failed _ ->
            None)
    | Some (Nav.System_gate Nav.Media_viewer) -> None
    | Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action
            ( Nav.Gate_reject _
            | Nav.Verification_reject _
            | Nav.Harness_overrule _
            | Nav.Task_cancel _
            | Nav.Goal_drop _
            | Nav.Schedule_form
            | Nav.Connector_form
            | Nav.Repo_add_form
            | Nav.Board_new_post
            | Nav.Board_goal_proposal
            | Nav.Goal_confirmation_proof
            | Nav.Memory_act_form
            | Nav.Wiki_edit_form
            | Nav.Fusion_launch_form
            | Nav.Runtime_assign_form
            | Nav.Setup_account_key_form
            | Nav.Setup_login_start_form
            | Nav.Ma_provider_login_form
            | Nav.Ma_provider_key_add_form
            | Nav.Ma_provider_key_replace_form _
            | Nav.Ma_provider_key_remove_confirm _
            | Nav.Ma_provider_verify_form _
        | Nav.Ma_keeper_create_form
        | Nav.Ma_keeper_assign_form _
        | Nav.Ma_keeper_turn_form _
            | Nav.Board_comment _
            | Nav.Github_token_form _
            | Nav.Code_finder_form
            | Nav.Code_search_form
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
            | Nav.Runtime_param_set_form _
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Runtime_lane_create
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_create_form
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_attach_form
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _ )
        | Nav.Ask_answer
        | Nav.Account
        | Nav.Help
        | Nav.System_gate
            (Nav.Micro_viewport | Nav.Auth_gate | Nav.Server_offline) ) ->
        None
    | None -> (
        let diagram_copy_opt =
          match Memory_diagram.active_diagram m with
          | Some d when not (String.equal (String.trim d.copy_source) "") ->
              Some d.copy_source
          | Some _ | None -> None
        in
        let reading_copy_opt =
          match diagram_copy_opt with
          | Some _ as txt -> txt
          | None -> (
              match active_memory_reading m with
          | None -> None
          | Some (Knowledge_store.Reading_activity { event; _ }) ->
              let claims =
                List.filter_map
                  (fun (f : Wire_knowledge.memory_activity_fact) -> f.claim)
                  (event.after @ event.before)
              in
              let parts =
                claims
                @
                match event.reason with
                | Some r when not (String.equal (String.trim r) "") -> [ r ]
                | Some _ | None -> []
              in
              if parts <> [] then Some (String.concat "\n" parts)
              else Some event.identity
          | Some (Knowledge_store.Reading_ordinary_fact { fact; _ }) ->
              Some fact.claim
          | Some (Knowledge_store.Reading_source_fact { fact; _ }) ->
              Some (fact.path ^ "\n" ^ fact.claim)
          | Some
              (Knowledge_store.Reading_source_invalidation
                 { invalidation; _ }) ->
              Some invalidation.source_path
          | Some (Knowledge_store.Reading_diff_item { item; _ }) -> (
              match item with
              | Knowledge_store.Keeper_added f -> Some f.text
              | Knowledge_store.Keeper_updated u ->
                  Some ("- " ^ u.before.text ^ "\n+ " ^ u.after.text)
              | Knowledge_store.Keeper_retracted r -> Some r.text
              | Knowledge_store.Keeper_invalidated inv -> Some inv.text
              | Knowledge_store.World_current c -> Some c.claim
              | Knowledge_store.World_added e
              | Knowledge_store.World_retracted e ->
                  Some (Option.value ~default:e.summary e.claim_text)
              | Knowledge_store.World_updated u -> Some u.summary))
        in
        match reading_copy_opt with
        | Some txt -> Some txt
        | None -> (
        match Model.active_inspector m with
        | Some (Nav.Verification_inspector id) -> (
            match
              List.find_opt
                (fun (v : Wire_work.verification_request) ->
                  String.equal v.request_id id)
                (Work_store.verifications_list m.work)
            with
            | Some v -> Some v.task_title
            | None -> Some id)
        | Some (Nav.Tool_inspector name) -> Some name
        | Some (Nav.Skill_inspector ref_s) -> Some ref_s
        | Some (Nav.Exact_run_inspector run_id) -> Some run_id
        | Some (Nav.File_inspector peek) -> Some peek.path
        | None -> (
            match m.nav.workspace with
            | Nav.Knowledge -> (
                match m.knowledge.active_tab with
                | Nav.Knowledge_board -> (
                    match Knowledge_store.board_detail_post m.knowledge with
                    | None -> None
                    | Some p ->
                        if
                          Model.is_board_detail_active m
                          && m.knowledge.thread_view
                             = Knowledge_store.Thread_comments
                        then
                          Option.map
                            (fun (tc : Knowledge_store.threaded_comment) ->
                              tc.comment.body)
                            (Knowledge_store.selected_thread_comment
                               ~post_id:p.id m.knowledge)
                        else Some p.body)
                | Nav.Knowledge_wiki -> (
                    match Knowledge_store.selected_wiki_slug m.knowledge with
                    | None -> None
                    | Some slug -> (
                        match
                          Observed.to_option
                            (Knowledge_store.wiki_page_for ~slug
                               m.knowledge)
                        with
                        | Some detail
                          when not
                                 (String.equal
                                    (String.trim detail.body_markdown) "")
                          ->
                            Some detail.body_markdown
                        | Some _ | None -> Some slug))
                | Nav.Knowledge_artifacts -> None
                | Nav.Knowledge_memory -> (
                    match Observed.to_option m.knowledge.world_memory with
                    | Some wm -> (
                        match wm.briefing.text with
                        | Some txt -> Some txt
                        | None -> (
                            match wm.claims with
                            | c :: _ -> Some c.claim
                            | [] -> None))
                    | None -> None))
            | Nav.Infra -> (
                match m.infra.active_tab with
                | Nav.Infra_sandboxes ->
                    Infra_store.selected_sandbox_keeper m.infra
                | Nav.Infra_repos_changes ->
                    Option.map
                      (fun (r : Wire_infra.repository) -> r.url)
                      (Infra_store.selected_repository m.infra)
                | Nav.Infra_code ->
                    if Model.detail_pane_focused ~detail_index:1 m then
                      match Infra_store.open_file_for_current m.infra with
                      | Some f -> Some f.content
                      | None ->
                          Option.map
                            (fun (n : Wire_infra.workspace_tree_node) ->
                              n.path)
                            (Infra_store.selected_code_tree_node m.infra)
                    else
                      Option.map
                        (fun (n : Wire_infra.workspace_tree_node) -> n.path)
                        (Infra_store.selected_code_tree_node m.infra)
                | Nav.Infra_activity_logs -> (
                    match Infra_store.selected_timeline_entry m.infra with
                    | Some (Infra_store.Entry_log e) -> Some e.message
                    | Some (Infra_store.Entry_event ev) -> (
                        match ev.detail with
                        | Some d when not (String.equal (String.trim d) "")
                          ->
                            Some (ev.summary ^ "\n" ^ d)
                        | Some _ | None -> Some ev.summary)
                    | None -> None))
            | Nav.Keepers | Nav.Pulse -> (
                match active_keeper_for_tab Nav.Keeper_identity m with
                | Some name -> copy_identity_for ~name
                | None ->
                    let in_chat =
                      Nav.equal_workspace m.nav.workspace Nav.Keepers
                      && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                           Nav.Keeper_chat
                    in
                    match
                      if in_chat then latest_keeper_reply_text m else None
                    with
                    | Some (_, reply) -> Some reply
                    | None -> Model.selected_keeper_name m)
            | Nav.Work -> (
                match m.work.active_tab with
                | Nav.Work_pipeline -> (
                    match m.nav.pane_index with
                    | 1 when Model.work_pipeline_has_linked_card m ->
                        Option.map
                          (fun (v : Wire_work.verification_request) ->
                            v.task_title)
                          (Work_store.selected_verification m.work)
                    | _ ->
                        Option.map
                          (fun (g : Wire_work.goal) -> g.title)
                          (Work_store.selected_goal m.work))
                | Nav.Work_tasks ->
                    Option.map
                      (fun (task : Wire_work.task) -> task.title)
                      (Work_store.selected_task m.work)
                | Nav.Work_schedules ->
                    Option.map
                      (fun (s : Wire_work.schedule_row) -> s.schedule_id)
                      (Work_store.selected_schedule m.work)
                | Nav.Work_inbox -> (
                    if
                      Attention.filtered_items ~query:m.work.filter_query
                        m.attention
                      <> []
                    then
                      match
                        Attention.current_filtered_item
                          ~query:m.work.filter_query m.attention
                      with
                      | Some { payload = Attention.Payload_ask a; _ } ->
                          Some a.ask_id
                      | Some
                          {
                            payload =
                              ( Attention.Payload_tool_approval _
                              | Attention.Payload_gate _
                              | Attention.Payload_goal_confirmation _ );
                            summary;
                            _;
                          } ->
                          Some summary
                      | None -> None
                    else
                      Option.map
                        (fun (a : Wire_work.ask_row) -> a.ask_id)
                        (Work_store.selected_open_ask m.work))
                | Nav.Work_candle_scorecard -> (
                    let rows = Work_store.filtered_candle_balances m.work in
                    match List.nth_opt rows m.work.selected_index with
                    | Some row -> Some row.keeper
                    | None -> None)
                | Nav.Work_harness ->
                    (* Bare 'y' on Work_harness is intercepted for approve-overrule above;
                       use [H] (Copy_hash) to copy notes_hash. *)
                    None)
            | Nav.Runtime -> (
                match m.runtime.active_tab with
                | Nav.Runtime_addons_browser ->
                    if m.runtime.addon_catalog_mode then
                      match
                        Runtime_store.selected_addon_catalog_entry m.runtime
                      with
                      | Some (Wire_runtime.Catalog_package { manifest_path; _ }) ->
                          Some manifest_path
                      | Some (Wire_runtime.Catalog_issue { path; _ }) ->
                          Some path
                      | None -> None
                    else if m.nav.pane_index = 0 then
                      Option.map
                        (fun (inst : Wire_runtime.addon_instance) ->
                          inst.instance_id)
                        (Runtime_store.selected_addon_instance m.runtime)
                    else (
                      match m.runtime.browser_right_focus with
                      | `Clients ->
                          Option.map
                            (fun (cl : Wire_runtime.browser_client_row) ->
                              cl.client_id)
                            (Runtime_store.selected_browser_client m.runtime)
                      | `Tabs -> (
                          match Runtime_store.selected_browser_tab m.runtime with
                          | Some tb -> Some tb.url
                          | None ->
                              Option.map
                                (fun (cl : Wire_runtime.browser_client_row) ->
                                  cl.client_id)
                                (Runtime_store.selected_browser_client
                                   m.runtime)))
                | Nav.Runtime_tools_usage -> (
                    match m.runtime.tools_subview with
                    | Runtime_store.Tools_catalog_tree ->
                        Option.map
                          (fun (e : Wire_runtime.tool_catalog_entry) -> e.name)
                          (Runtime_store.selected_tool_catalog_entry m.runtime)
                    | Runtime_store.Tools_usage_calls ->
                        let tools = Runtime_store.filtered_tools m.runtime in
                        let idx =
                          Update_nav.clamp_index (List.length tools)
                            m.runtime.selected_index
                        in
                        Option.map
                          (fun (t : Wire_runtime.tool_summary) -> t.name)
                          (List.nth_opt tools idx)
                    | Runtime_store.Tools_keeper_skills ->
                        let keeper_names =
                          match Observed.to_option m.fleet.keepers with
                          | Some ks ->
                              List.map
                                (fun (k : Wire_fleet.keeper_summary) -> k.name)
                                ks
                          | None -> []
                        in
                        Runtime_store.selected_tools_surface_keeper
                          ~keeper_names m.runtime
                    | Runtime_store.Tools_quality_gate -> (
                        match Observed.to_option m.runtime.tool_quality with
                        | Some tq ->
                            let idx =
                              Update_nav.clamp_index
                                (List.length tq.by_tool)
                                m.runtime.selected_index
                            in
                            Option.map
                              (fun (r : Wire_runtime.tool_quality_tool_row) ->
                                r.name)
                              (List.nth_opt tq.by_tool idx)
                        | None -> None)
                    | Runtime_store.Tools_prompts_presets -> (
                        match m.runtime.pp_section with
                        | Runtime_store.Sec_prompts ->
                            Option.map
                              (fun (p : Wire_runtime.prompt_item) -> p.key)
                              (Runtime_store.selected_prompt_item m.runtime)
                        | Runtime_store.Sec_presets ->
                            Option.map
                              (fun (p : Wire_runtime.preset_manifest) ->
                                p.name)
                              (Runtime_store.selected_preset_manifest
                                 m.runtime)
                        | Runtime_store.Sec_params ->
                            Option.map
                              (fun (p : Wire_runtime.runtime_param_item) ->
                                p.key)
                              (Runtime_store.selected_runtime_param
                                 m.runtime)
                        | Runtime_store.Sec_async_requests ->
                            Option.map
                              (fun (r : Wire_runtime.async_request_row) ->
                                r.request_id)
                              (Runtime_store.selected_async_request
                                 m.runtime)))
                | Nav.Runtime_connectors ->
                    Option.map
                      (fun (c : Wire_runtime.connector_row) -> c.connector_id)
                      (Runtime_store.selected_connector m.runtime)
                | Nav.Runtime_fusion ->
                    Option.map
                      (fun (r : Wire_runtime.fusion_run) -> r.run_id)
                      (Runtime_store.selected_fusion_run m.runtime)
                | Nav.Runtime_quotas_credits ->
                    Option.map
                      (fun (a : Wire_runtime.account_usage) -> a.scope_id)
                      (Runtime_store.selected_credit_account
                         ~now_unix:m.freshness.last_wall_unix m.runtime)
                | Nav.Runtime_efficiency_spend ->
                    Option.map
                      (fun (r : Runtime_store.keeper_spend_row) -> r.keeper)
                      (Runtime_store.selected_keeper_spend_row m.runtime)
                | Nav.Runtime_failover_lanes ->
                    Option.map
                      (fun (l : Wire_runtime.failover_lane) -> l.id)
                      (Runtime_store.selected_lane m.runtime)))))
  in
  match text_opt with
  | Some txt ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"클립보드에 복사됨" ~en:"Copied to clipboard")
          m
      , [ Cmd.Copy_clipboard txt ] )
  | None -> (m, [])

let open_external ~now (m : Model.t) =
  let export_and_open_artifact (a : Wire_knowledge.artifact_entry) =
    let ext =
      Wire_knowledge.artifact_extension
        (Wire_knowledge.artifact_format_of_entry a)
    in
    let filename_stem =
      if String.trim a.title <> "" then a.title else a.id
    in
    let content_opt =
      Option.map
        (fun (d : Wire_knowledge.published_artifact_detail) -> d.content)
        (Knowledge_store.artifact_detail_for_entry a m.knowledge)
    in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:(Printf.sprintf "%s 파일 내보내기 후 열기 중…" ext)
           ~en:(Printf.sprintf "Exporting & opening %s…" ext))
        m
    , [
        Cmd.Export_artifact
          {
            epoch = m.epoch;
            id = a.id;
            revision = Some a.revision;
            filename_stem;
            ext;
            content_opt;
            open_after = true;
          };
      ] )
  in
  match Model.personal_memory_focused m with
  | Some view ->
      (match Personal_memory_store.selected view with
       | None -> m, []
       | Some fact ->
           m, [ Cmd.Open_memory_postcard { keeper = view.keeper; memory_id = fact.memory_id } ])
  | None ->
  match m.nav.overlay with
  | Some (Nav.Settings _) -> (
      match m.config.target with
      | Wire_config.Target_runtime -> (
          match Rbac_policy.decide_editor_target m.auth_session Cmd.Edit_runtime_toml with
          | Rbac.Denied reason -> rbac_denied_toast ~now reason m
          | Rbac.Allowed ->
              (m, [ Cmd.Open_editor_escape_hatch Cmd.Edit_runtime_toml ]))
      | Wire_config.Target_keeper name -> (
          match Rbac_policy.decide_editor_target m.auth_session (Cmd.Edit_keeper_toml name) with
          | Rbac.Denied reason -> rbac_denied_toast ~now reason m
          | Rbac.Allowed ->
              (m, [ Cmd.Open_editor_escape_hatch (Cmd.Edit_keeper_toml name) ]))
      | Wire_config.Target_keeper_create ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"새 키퍼 생성은 TUI 설정 화면에서 제출하세요 ($EDITOR 미지원)"
                 ~en:"Create new keepers in Settings UI ($EDITOR escape hatch unavailable for new keepers)")
              m
          , [] ))
  | Some (Nav.System_gate Nav.Media_viewer) -> (
      match m.image_inspector with
      | Some st -> (
          match Model.current_inspected_image st with
          | Some img ->
              let raw_name =
                Option.value img.filename
                  ~default:
                    (Option.value img.attachment_id ~default:"masc-image")
              in
              let filename_stem = Filename.remove_extension raw_name in
              let ext =
                Wire_attachment.extension_of_mime
                  (Option.value img.mime_type ~default:"image/png")
              in
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make ~ko:"이미지 외부 프로그램으로 여는 중…"
                     ~en:"Opening image externally…")
                  m
              , [
                  Cmd.Export_attachment
                    {
                      epoch = m.epoch;
                      url = img.media_path;
                      filename_stem;
                      ext;
                      open_after = true;
                    };
                ] )
          | None -> (m, []))
      | None -> (
          match Model.focused_artifact m with
          | Some art -> export_and_open_artifact art
          | None -> (m, [])))
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate
          (Nav.Micro_viewport | Nav.Auth_gate | Nav.Server_offline) ) ->
      (m, [])
  | None -> (
      let open_url_or_notice url_opt =
        match url_opt with
        | Some url -> (m, [ Cmd.Open_external_url url ])
        | None ->
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"열 수 있는 외부 URL 이 없습니다"
                   ~en:"No external http(s) URL on selected item")
                m
            , [] )
      in
      let wiki_external_url ~expected_slug () =
        match
          Observed.to_option
            (Knowledge_store.wiki_page_for ~slug:expected_slug m.knowledge)
        with
        | Some detail -> (
            match
              List.find_map
                (fun (lnk : Wire_knowledge.wiki_outgoing_link) ->
                  match lnk.target with
                  | Wire_knowledge.Link_external url -> Some url
                  | Wire_knowledge.Link_page _
                  | Wire_knowledge.Link_own_file _
                  | Wire_knowledge.Link_invalid_name _
                  | Wire_knowledge.Link_unsupported _ ->
                      None)
                detail.outgoing_links
            with
            | Some u -> Some u
            | None -> extract_first_http_url detail.body_markdown)
        | None -> None
      in
      match Model.active_inspector m with
      | Some _ -> (m, [])
      | None -> (
          match m.nav.workspace with
          | Nav.Infra -> (
              match m.infra.active_tab with
              | Nav.Infra_repos_changes -> (
                  match Infra_store.selected_repository m.infra with
                  | Some repo -> (m, [ Cmd.Open_external_url repo.url ])
                  | None -> open_url_or_notice None)
              | Nav.Infra_sandboxes -> (
                  match Infra_store.selected_sandbox_keeper m.infra with
                  | Some name ->
                      Update_nav.jump_to_keeper ~preserve_return:true
                        ~tab:Nav.Keeper_work_sandbox m name
                  | None -> (m, []))
              | Nav.Infra_code
              | Nav.Infra_activity_logs ->
                  (m, []))
          | Nav.Knowledge -> (
              match m.knowledge.active_tab with
              | Nav.Knowledge_artifacts -> (
                  match Knowledge_store.selected_artifact m.knowledge with
                  | Some a -> export_and_open_artifact a
                  | None -> open_url_or_notice None)
              | Nav.Knowledge_wiki -> (
                  match Knowledge_store.selected_wiki_slug m.knowledge with
                  | Some slug ->
                      open_url_or_notice
                        (wiki_external_url ~expected_slug:slug ())
                  | None -> open_url_or_notice None)
              | Nav.Knowledge_board ->
                  let url_opt =
                    Option.bind
                      (Knowledge_store.board_detail_post m.knowledge)
                      (fun (p : Wire_knowledge.board_post) ->
                        extract_first_http_url p.body)
                  in
                  open_url_or_notice url_opt
              | Nav.Knowledge_memory -> open_url_or_notice None)
          | Nav.Work -> (
              match m.work.active_tab with
              | Nav.Work_pipeline ->
                  let url_opt =
                    Option.bind (Work_store.selected_goal m.work)
                      (fun (g : Wire_work.goal) ->
                        match extract_first_http_url g.procedure with
                        | Some u -> Some u
                        | None -> extract_first_http_url g.measure)
                  in
                  open_url_or_notice url_opt
              | Nav.Work_tasks ->
                  let url_opt =
                    Option.bind (Work_store.selected_task m.work)
                      (fun (t : Wire_work.task) ->
                        Option.bind t.description extract_first_http_url)
                  in
                  open_url_or_notice url_opt
              | Nav.Work_schedules
              | Nav.Work_inbox
              | Nav.Work_candle_scorecard
              | Nav.Work_harness ->
                  (m, []))
          | Nav.Keepers -> (
              match
                (m.fleet.keeper_dive_tab, Model.selected_keeper_name m)
              with
              | Nav.Keeper_identity, Some name ->
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name
                      m.keeper_context
                  in
                  let url_opt =
                    match ks.github_login.device_url with
                    | Some u -> Some u
                    | None -> (
                        match ks.oauth_pending_login with
                        | Some
                            { Keeper_context_store.login =
                                Wire_keeper_context.Oauth_login_exchange ex; _ } ->
                            Some ex.authorize_url
                        | Some
                            { Keeper_context_store.login =
                                Wire_keeper_context.Oauth_login_direct _; _ }
                        | None ->
                            None)
                  in
                  open_url_or_notice url_opt
              | Nav.Keeper_work_sandbox, Some name
                when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                     && not
                          (Board_recovery.shown ~keeper:name
                             m.knowledge.board_recovery) ->
                  let infra =
                    m.infra
                    |> Infra_store.set_tab Nav.Infra_sandboxes
                    |> Infra_store.select_sandbox_by_keeper name
                  in
                  Update_nav.jump_to_workspace ~pane_index:1 ~return_from:m
                    { m with infra } Nav.Infra
              | Nav.Keeper_work_sandbox, Some name
                when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                     && Board_recovery.shown ~keeper:name
                          m.knowledge.board_recovery ->
                  (m, [])
              | Nav.Keeper_trace, Some name
                when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                     && Keeper_context_store.equal_trace_section
                          (Keeper_context_store.get_keeper ~keeper:name
                             m.keeper_context)
                            .trace_section
                          Keeper_context_store.Trace_tool_calls -> (
                  let ks =
                    Keeper_context_store.get_keeper ~keeper:name m.keeper_context
                  in
                  match Keeper_context_store.selected_tool_call ks with
                  | Some { file_target = Some target; _ } ->
                      let line =
                        match target.lines with
                        | Some (start_line, _) -> start_line
                        | None -> 1
                      in
                      let m, cmds =
                        Update_nav.open_inspector m
                          (Nav.File_inspector
                             { keeper = name; path = target.path; line })
                      in
                      (* Open with a few lines of context above the target. *)
                      ( {
                          m with
                          nav =
                            {
                              m.nav with
                              inspector_scroll_offset =
                                max 0 (line - 1 - file_peek_context_lines);
                            };
                        }
                      , cmds )
                  | Some { file_target = None; _ } | None ->
                      ( Model.with_toast ~now ~level:Model.Toast_info
                          (Say.make ~ko:"이 도구 기록에는 대상 파일이 없어요"
                             ~en:"This tool call has no target file")
                          m
                      , [] ))
              | (Nav.Keeper_identity | Nav.Keeper_work_sandbox), None
              | Nav.Keeper_work_sandbox, Some _
              | ( ( Nav.Keeper_chat
                  | Nav.Keeper_trace
                  | Nav.Keeper_memory
                  | Nav.Keeper_config )
                , (Some _ | None) ) ->
                  let url_opt =
                    Option.bind (latest_keeper_reply_text m) (fun (_, txt) ->
                        extract_first_http_url txt)
                  in
                  open_url_or_notice url_opt)
          | Nav.Runtime -> (
              match m.runtime.active_tab with
              | Nav.Runtime_addons_browser ->
                  if
                    (not m.runtime.addon_catalog_mode)
                    && m.nav.pane_index = 1
                    && m.runtime.browser_right_focus = `Tabs
                  then
                    let url_opt =
                      Option.bind
                        (Runtime_store.selected_browser_tab m.runtime)
                        (fun (tb : Wire_runtime.browser_tab_row) ->
                          extract_first_http_url tb.url)
                    in
                    open_url_or_notice url_opt
                  else
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make
                           ~ko:"브라우저 탭 패널(Tab → Space)에서 [o]로 URL을 열 수 있습니다"
                           ~en:"Focus Browser Tabs (Tab → Space) to open a tab URL with [o]")
                        m
                    , [] )
              | Nav.Runtime_quotas_credits ->
                  open_url_or_notice m.runtime.setup_login_auth_url
              | Nav.Runtime_efficiency_spend
              | Nav.Runtime_failover_lanes
              | Nav.Runtime_fusion
              | Nav.Runtime_tools_usage
              | Nav.Runtime_connectors ->
                  (m, []))
          | Nav.Pulse -> (m, [])))

let toggle_artifact_share ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed ->
  match active_artifact_target m with
  | None -> (m, [])
  | Some art -> (
      match
        ( m.server_identity.workspace
        , Knowledge_store.artifact_detail_for_entry art m.knowledge )
      with
      | Some ws, Some ({ sharing = Some sharing; _ } as detail) ->
          let operation_id = Random_id.uuid_v7 () in
          let next_shared = not sharing.shared in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:
                   (if next_shared then "외부 공유 활성화 요청 중..."
                   else "외부 공유 해제 요청 중...")
                 ~en:
                   (if next_shared then "Enabling external share..."
                   else "Disabling external share..."))
              m
          , [
              Cmd.Http_post
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Post_artifact_share
                      {
                        expected_workspace = (ws.base_path, ws.masc_root);
                        id = detail.artifact.id;
                        shared = next_shared;
                        operation_id;
                        expected_version = sharing.version;
                        expected_artifact_revision = detail.artifact.revision;
                        expected_artifact_sha256 = detail.artifact.body.sha256;
                      };
                };
            ] )
      | None, _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"서버 워크스페이스 정보가 아직 로드되지 않았습니다"
                 ~en:"Server workspace identity not loaded yet")
              m
          , [] )
      | Some _, Some { sharing = None; _ } ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"이 산출물의 외부 공유 상태를 알 수 없습니다"
                 ~en:"External sharing status is unavailable for this artifact")
              m
          , [] )
      | Some _, None ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"산출물 상세 정보를 불러오는 중입니다 — 잠시 후 [P]를 다시 누르세요"
                 ~en:"Loading artifact detail — press [P] again once loaded")
              m
          , [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Get_artifact_detail
                      { id = art.id; revision = Some art.revision };
                };
            ] ))

let copy_hash ~now (m : Model.t) =
  match active_artifact_target m with
  | Some list_art ->
      let art =
        match Knowledge_store.artifact_detail_for_entry list_art m.knowledge with
        | Some d -> d.artifact
        | None -> list_art
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"SHA-256 복사됨" ~en:"Copied SHA-256")
          m
      , [ Cmd.Copy_clipboard art.body.sha256 ] )
  | None ->
      if Option.is_some m.nav.overlay then (m, [])
      else (
        match Model.active_inspector m with
        | Some _ -> (m, [])
        | None ->
            if
              Nav.equal_workspace m.nav.workspace Nav.Work
              && Nav.equal_work_tab m.work.active_tab Nav.Work_harness
            then
              match Work_store.selected_harness_verdict m.work with
              | Some v when not (String.equal (String.trim v.notes_hash) "") ->
                  ( Model.with_toast ~now ~level:Model.Toast_info
                      (Say.make ~ko:"notes_hash 복사됨"
                         ~en:"Copied notes_hash")
                      m
                  , [ Cmd.Copy_clipboard v.notes_hash ] )
              | Some _ | None -> (m, [])
            else (m, []))

let copy_public_url ~now (m : Model.t) =
  match active_artifact_target m with
  | Some art ->
      let url =
        let id =
          match Knowledge_store.artifact_detail_for_entry art m.knowledge with
          | Some d -> d.artifact.id
          | None -> art.id
        in
        "/published-artifacts/" ^ id
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:("공개 URL 복사됨: " ^ url)
             ~en:("Copied public URL: " ^ url))
          m
      , [ Cmd.Copy_clipboard url ] )
  | None -> (m, [])
