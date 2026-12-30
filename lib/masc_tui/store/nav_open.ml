open Masc_tui_core
open Masc_tui_protocol

let rbac_denied_nav (m : Model.t) reason =
  Notice.denied ~now:m.freshness.last_mono reason m

let open_overlay (m : Model.t) overlay =
  match Rbac_policy.decide_overlay m.auth_session overlay with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let help_scroll_offset =
    match overlay with
    | Nav.Help -> 0
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.System_gate _ ->
        m.nav.help_scroll_offset
  in
  let help_filter_query =
    match overlay with
    | Nav.Help -> ""
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.System_gate _ ->
        m.nav.help_filter_query
  in
  let queue_scroll_offset =
    match overlay with
    | Nav.Queue_context _ -> 0
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate _ ->
        m.nav.queue_scroll_offset
  in
  let return_overlay =
    match overlay, m.nav.overlay with
    | ( Nav.Help
      , Some
          ( ( Nav.Account
            | Nav.Settings _
            | Nav.Incidents
            | Nav.Queue_context _
            | Nav.Ask_answer
            | Nav.System_gate Nav.Media_viewer ) as prev ) ) ->
        Some prev
    | Nav.Help, Some Nav.Help -> m.nav.return_overlay
    | ( Nav.Help
      , ( Some
            ( Nav.Palette
            | Nav.Inline_action _
            | Nav.System_gate
                (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) )
        | None ) )
    | ( ( Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.System_gate _ )
      , (Some _ | None) ) ->
        None
  in
  let nav =
    {
      m.nav with
      overlay = Some overlay;
      return_overlay;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      help_scroll_offset;
      help_filter_query;
      queue_scroll_offset;
      dialog_scroll_offset = 0;
      palette_scroll_offset = 0;
      modal_edit_cursor = 0;
    }
  in
  let drafts =
    let drafts = Drafts.set_focus false m.drafts in
    if Nav.equal_overlay overlay (Nav.Inline_action Nav.Btw_query) then drafts
    else Nav_sidebar.clear_btw_if_leaving m drafts
  in
  let config =
    (match overlay, m.config.target with
    | Nav.Settings _, Wire_config.Target_keeper_create -> m.config
    | ( ( Nav.Settings _
        | Nav.Account
        | Nav.Palette
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help
        | Nav.System_gate _ )
      , ( Wire_config.Target_runtime
        | Wire_config.Target_keeper _
        | Wire_config.Target_keeper_create ) ) ->
        Config_store.cancel_edit_field m.config)
    |> Config_store.disarm_discard_confirm
  in
  let incidents = Incidents.disarm_clear_confirm m.incidents in
  let knowledge =
    (match overlay with
    | Nav.System_gate Nav.Media_viewer ->
        { m.knowledge with detail_scroll_offset = 0 }
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate
        (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) ->
        m.knowledge)
    |> Knowledge_documents_store.clear_pending_wiki_edit
  in
  let ask_modal =
    match overlay with
    | Nav.Ask_answer -> m.ask_modal
    | Nav.Help ->
        if
          Option.equal Nav.equal_overlay return_overlay (Some Nav.Ask_answer)
          || Pane_layout.has_preserved_ask_return nav
        then m.ask_modal
        else None
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Inline_action _
    | Nav.System_gate _ ->
        if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  let inline_modal =
    match overlay with
    | Nav.Inline_action kind -> Some (Modal_form.inline_modal_for kind)
    | Nav.Palette
    | Nav.Account
    | Nav.Settings _
    | Nav.Incidents
    | Nav.Queue_context _
    | Nav.Ask_answer
    | Nav.Help
    | Nav.System_gate _ ->
        None
  in
  let account =
    Account_store.close_token_editor m.account
    |> Account_store.disarm_clear_token
  in
  let personal_keepers =
    Personal_keepers_store.disarm_delete m.personal_keepers
  in
  let next =
    {
      m with
      nav;
      drafts;
      config;
      account;
      personal_keepers;
      incidents;
      knowledge;
      inline_modal;
      ask_modal;
    }
    |> Sidebar_layout.sync_sidebar_cursor |> Nav_jump.refresh_queue_on_entry
  in
  (next, View_fetches.fetches_for_current_view next)

let open_incidents (m : Model.t) =
  let incidents = m.incidents |> Incidents.reset_view |> Incidents.mark_all_read in
  open_overlay { m with incidents } Nav.Incidents

let open_settings_at ~target tab (m : Model.t) =
  let config = m.config |> Config_store.set_target target |> Config_store.set_tab tab in
  open_overlay { m with config } (Nav.Settings tab)

let open_global_settings ?search_query (m : Model.t) =
  match Rbac_policy.decide_overlay m.auth_session (Nav.Settings Nav.Settings_general_ui) with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let config =
    m.config
    |> Config_store.set_target Wire_config.Target_runtime
    |> Config_store.set_tab Nav.Settings_general_ui
  in
  let config =
    match search_query with
    | Some q -> Config_store.set_search_query q config
    | None -> config
  in
  open_overlay { m with config } (Nav.Settings config.active_tab)

let select_settings_tab (m : Model.t) tab =
  let config = Config_store.set_tab tab m.config in
  let nav = { m.nav with overlay = Some (Nav.Settings tab) } in
  let next = { m with nav; config } in
  (next, View_fetches.fetches_for_current_view next)

let open_inspector (m : Model.t) (insp : Nav.inspector) =
  match Rbac_policy.decide_inspector m.auth_session insp with
  | Rbac.Denied reason -> rbac_denied_nav m reason
  | Rbac.Allowed ->
  let return_overlay =
    match m.nav.overlay with
    | Some ((Nav.Incidents | Nav.Queue_context _ | Nav.Ask_answer) as ov) ->
        Some ov
    | Some
        ( Nav.Palette
        | Nav.Settings _
        | Nav.Inline_action _
        | Nav.Account
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        None
  in
  let inspector_return =
    match m.nav.inspector, m.nav.inspector_return with
    | Some _, Some (p, z, prev_ov) ->
        let ov =
          if Option.equal Nav.equal_overlay return_overlay (Some Nav.Ask_answer)
          then Some Nav.Ask_answer
          else prev_ov
        in
        Some (p, z, ov)
    | Some _, None | None, (Some _ | None) ->
        Some (m.nav.pane_index, m.nav.zoomed, return_overlay)
  in
  let nav =
    {
      m.nav with
      inspector = Some insp;
      inspector_return;
      overlay = None;
      pane_index = 0;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      json_scroll_offset = 0;
    }
  in
  let work =
    match insp with
    | Nav.Verification_inspector req_id ->
        m.work
        |> Work_store.set_verification_dive_tab Work_store.Verif_tab_evidence
        |> Work_store.select_verification_evidence ~verification_id:req_id
    | Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _ ->
        m.work
  in
  let drafts =
    Drafts.set_focus false m.drafts |> Nav_sidebar.clear_btw_if_leaving m
  in
  let fleet = m.fleet in
  let config = Config_store.cancel_edit_field m.config in
  let infra =
    let infra = { m.infra with show_raw_json = false } in
    match insp with
    | Nav.File_inspector peek ->
        Infra_store.open_file_peek ~keeper:peek.keeper ~path:peek.path infra
    | Nav.Verification_inspector _ | Nav.Tool_inspector _ | Nav.Skill_inspector _
    | Nav.Exact_run_inspector _ ->
        infra
  in
  let knowledge =
    m.knowledge |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
  in
  let runtime =
    match insp with
    | Nav.Skill_inspector ref_s ->
        let skill_editor_loaded =
          match m.runtime.skill_editor_loaded with
          | Observed.Value { data = r, loaded; _ }
            when String.equal r ref_s || String.equal loaded.reference ref_s ->
              m.runtime.skill_editor_loaded
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent
        in
        {
          m.runtime with
          skill_editor_loaded;
          skill_editor_preview = Observed.absent;
        }
    | Nav.Exact_run_inspector run_id ->
        let exact_run_detail =
          match m.runtime.exact_run_detail with
          | Observed.Value { data = rid, _; _ } when String.equal rid run_id ->
              m.runtime.exact_run_detail
          | Observed.Value _
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              Observed.absent
        in
        { m.runtime with exact_run_detail }
    | Nav.Tool_inspector _ -> { m.runtime with scroll_offset = 0 }
    | Nav.Verification_inspector _ | Nav.File_inspector _ -> m.runtime
  in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  let next =
    {
      m with
      nav;
      drafts;
      fleet;
      work;
      runtime;
      config;
      knowledge;
      infra;
      inline_modal = None;
      ask_modal;
    }
  in
  (next, View_fetches.fetches_for_current_view next)

let navigate_menu_target ?(keep_sidebar_focus = false) (m : Model.t)
    (target : Nav.menu_target) =
  let preserve_sidebar (next, cmds) =
    if not keep_sidebar_focus then (next, cmds)
    else
      let cursor = Nav.menu_item_index target in
      let inner_h = Nav_sidebar.sidebar_inner_height next in
      let rows =
        Sidebar_layout.sidebar_visual_rows_for
          ~collapsed:next.nav.collapsed_sidebar_sections
      in
      let scroll =
        Sidebar_layout.sidebar_viewport_start_for ~rows ~inner_h
          ~scroll:m.nav.sidebar_scroll ~cursor
      in
      ( {
          next with
          nav =
            {
              next.nav with
              sidebar_open = m.nav.sidebar_open;
              sidebar_focused = true;
              sidebar_cursor = cursor;
              sidebar_scroll = scroll;
            };
        }
      , cmds )
  in
  match target with
  | Nav.Menu_pulse -> Nav_jump.switch_workspace m Nav.Pulse |> preserve_sidebar
  | Nav.Menu_work tab ->
      let work =
        if Nav.equal_work_tab m.work.active_tab tab then m.work
        else Work_store.set_tab tab m.work
      in
      Nav_jump.switch_workspace { m with work } Nav.Work |> preserve_sidebar
  | Nav.Menu_knowledge tab ->
      let knowledge =
        if Nav.equal_knowledge_tab m.knowledge.active_tab tab then m.knowledge
        else Knowledge_store.set_tab tab m.knowledge
      in
      Nav_jump.switch_workspace { m with knowledge } Nav.Knowledge |> preserve_sidebar
  | Nav.Menu_keepers -> Nav_jump.switch_workspace m Nav.Keepers |> preserve_sidebar
  | Nav.Menu_keeper_tab tab ->
      let fleet = Fleet_roster.set_keeper_dive_tab tab m.fleet in
      let m1, cmds1 = Nav_jump.switch_workspace { m with fleet } Nav.Keepers in
      let next, cmds =
        match Model.selected_keeper_name m1 with
        | Some _ when Pane_layout.focusable_pane_count m1 >= 2 ->
            let m2 =
              { m1 with nav = { m1.nav with pane_index = 1 } }
              |> Nav_jump.sync_config_for_keeper_view
              |> Sidebar_layout.sync_sidebar_cursor
            in
            (m2, cmds1 @ View_fetches.fetches_for_current_view m2)
        | Some name when not keep_sidebar_focus ->
            let m2, cmds2 =
              Nav_jump.jump_to_keeper ~tab ~zoomed:true ~preserve_return:false m1 name
            in
            (m2, cmds1 @ cmds2)
        | Some _ | None -> (m1, cmds1)
      in
      preserve_sidebar (next, cmds)
  | Nav.Menu_runtime tab ->
      let runtime =
        if Nav.equal_runtime_tab m.runtime.active_tab tab then m.runtime
        else Runtime_state.set_tab tab m.runtime
      in
      Nav_jump.switch_workspace { m with runtime } Nav.Runtime |> preserve_sidebar
  | Nav.Menu_infra tab ->
      let infra =
        if Nav.equal_infra_tab m.infra.active_tab tab then m.infra
        else Infra_store.set_tab tab m.infra
      in
      Nav_jump.switch_workspace { m with infra } Nav.Infra |> preserve_sidebar
  | Nav.Menu_account ->
      if keep_sidebar_focus then (m, []) else open_overlay m Nav.Account
  | Nav.Menu_settings ->
      if keep_sidebar_focus then (m, []) else open_global_settings m
  | Nav.Menu_incidents ->
      if keep_sidebar_focus then (m, []) else open_incidents m
  | Nav.Menu_queue_context ->
      if keep_sidebar_focus then (m, [])
      else open_overlay m (Nav.Queue_context Nav.Drawer_queue)
  | Nav.Menu_help ->
      if keep_sidebar_focus then (m, []) else open_overlay m Nav.Help

let activate_sidebar_cursor (m : Model.t) =
  match Nav.menu_item_of_index m.nav.sidebar_cursor with
  | None -> (Nav_sidebar.exit_sidebar_focus m, [])
  | Some it -> navigate_menu_target ~keep_sidebar_focus:false m it.target

let close_inspector ?(preserve_overlay = false) (m : Model.t) =
  match m.nav.inspector with
  | None -> (m, [])
  | Some _ ->
      let ret_pane, ret_zoom, ret_overlay =
        match m.nav.inspector_return with
        | Some frame -> frame
        | None -> (0, false, None)
      in
      let nav_cleared =
        { m.nav with inspector = None; inspector_return = None }
      in
      let keep_ask = Pane_layout.has_preserved_ask_return nav_cleared in
      let restored_overlay, restored_ask_modal =
        if preserve_overlay then (m.nav.overlay, m.ask_modal)
        else
          match ret_overlay with
          | Some Nav.Ask_answer ->
              if Option.is_some m.ask_modal then
                (Some Nav.Ask_answer, m.ask_modal)
              else (None, None)
          | Some
              (( Nav.Incidents
               | Nav.Queue_context _
               | Nav.Palette
               | Nav.Settings _
               | Nav.Inline_action _
               | Nav.Account
               | Nav.Help
               | Nav.System_gate _ ) as ov) ->
              (Some ov, if keep_ask then m.ask_modal else None)
          | None -> (None, if keep_ask then m.ask_modal else None)
      in
      let next0 =
        {
          m with
          nav =
            {
              nav_cleared with
              overlay = None;
              pane_index = 0;
              zoomed = false;
              inspector_scroll_offset = 0;
              inspector_fold = Model.Fold_compact;
              json_scroll_offset = 0;
            };
          ask_modal = restored_ask_modal;
          config = Config_store.cancel_edit_field m.config;
          knowledge =
            m.knowledge
            |> Knowledge_board_store.clear_armed_vote
            |> Knowledge_memory_store.close_memory_reading
            |> Knowledge_documents_store.clear_pending_artifact_revision
            |> Knowledge_memory_store.close_memory_diagram
            |> Knowledge_documents_store.clear_pending_wiki_edit;
          infra = { m.infra with show_raw_json = false };
        }
      in
      let restored_zoom = ret_zoom && Model.can_zoom_current_view next0 in
      let next1 =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = restored_zoom;
              pre_zoom_pane_index =
                (if restored_zoom then next0.nav.pre_zoom_pane_index else None);
              pane_index = ret_pane;
            };
        }
      in
      let max_pane = max 0 (Pane_layout.focusable_pane_count next1 - 1) in
      let clamped_pane = max 0 (min max_pane ret_pane) in
      let next2 =
        { next1 with nav = { next1.nav with pane_index = clamped_pane } }
        |> Nav_clamp.clamp_for_pane
      in
      let next =
        { next2 with nav = { next2.nav with overlay = restored_overlay } }
        |> Nav_jump.sync_config_for_keeper_view
      in
      (next, View_fetches.fetches_for_current_view next)
