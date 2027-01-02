open Masc_tui_core
open Masc_tui_protocol

let sync_config_for_keeper_tab ~name ~tab (config : Config_store.t) =
  match tab with
  | Nav.Keeper_config ->
      let config = Config_store.set_target (Wire_config.Target_keeper name) config in
      if Nav.equal_settings_tab config.active_tab Nav.Settings_general_ui then
        Config_store.set_tab Nav.Settings_keepers_companies config
      else config
  | Nav.Keeper_chat
  | Nav.Keeper_trace
  | Nav.Keeper_memory
  | Nav.Keeper_work_sandbox
  | Nav.Keeper_files
  | Nav.Keeper_identity ->
      Config_store.cancel_edit_field config

let sync_config_for_keeper_view (m : Model.t) =
  match m.nav.overlay with
  | Some (Nav.Settings _) -> m
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ )
  | None -> (
      match Model.active_inspector m with
      | Some _ -> m
      | None -> (
          match m.nav.workspace, Model.selected_keeper_name m with
          | Nav.Keepers, Some name ->
              let knowledge =
                if Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
                then
                  if
                    Option.equal String.equal m.knowledge.memory_diff_keeper
                      (Some name)
                  then m.knowledge
                  else
                    Knowledge_memory_store.set_memory_diff_keeper (Some name)
                      m.knowledge
                else
                  m.knowledge
                  |> Knowledge_memory_store.close_memory_reading
                  |> Knowledge_memory_store.close_memory_diagram
              in
              {
                m with
                config =
                  sync_config_for_keeper_tab ~name
                    ~tab:m.fleet.keeper_dive_tab m.config;
                knowledge;
                infra = Infra_store.sync_runtime_trace_keeper ~keeper:name m.infra;
              }
          | Nav.Keepers, None ->
              {
                m with
                knowledge =
                  m.knowledge
                  |> Knowledge_memory_store.close_memory_reading
                  |> Knowledge_memory_store.close_memory_diagram;
              }
          | (Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra), _ ->
              m))
let switch_workspace (m : Model.t) ws =
  let nav =
    {
      m.nav with
      workspace = ws;
      inspector = None;
      inspector_return = None;
      workspace_return_stack = [];
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
  in
  let attention =
    match ws with
    | Nav.Work when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox ->
        Attention.sync_selection ~query:m.work.filter_query m.attention
    | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
    | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
        m.attention
  in
  let keeper_context =
    Keeper_context_store.clear_pinned_causal_turn_refs m.keeper_context
  in
  let next =
    {
      m with
      nav;
      drafts;
      config;
      knowledge;
      attention;
      keeper_context;
      account = Account_store.disarm_clear_token m.account;
      personal_keepers = Personal_keepers_store.disarm_delete m.personal_keepers;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = None;
    }
    |> sync_config_for_keeper_view
    |> Sidebar_layout.sync_sidebar_cursor
  in
  (next, View_fetches.fetches_for_current_view next)

let capture_workspace_return_frame (m : Model.t) : Model.workspace_return_frame =
  let overlay =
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
  let work_return_entity_id =
    match m.work.active_tab with
    | Nav.Work_pipeline ->
        Option.map (fun (g : Wire_goals.goal) -> g.id)
          (Work_store.selected_goal m.work)
    | Nav.Work_tasks ->
        Option.map (fun (t : Wire_tasks.task) -> t.id)
          (Work_store.selected_task m.work)
    | Nav.Work_inbox
    | Nav.Work_harness
    | Nav.Work_schedules
    | Nav.Work_candle_scorecard ->
        None
  in
  {
    Model.workspace = m.nav.workspace;
    inspector = m.nav.inspector;
    inspector_return = m.nav.inspector_return;
    work_tab = m.work.active_tab;
    work_return_entity_id;
    knowledge_tab = m.knowledge.active_tab;
    runtime_tab = m.runtime.active_tab;
    infra_tab = m.infra.active_tab;
    pane_index = m.nav.pane_index;
    pre_zoom_pane_index = m.nav.pre_zoom_pane_index;
    zoomed = m.nav.zoomed;
    overlay;
    memory_diff_pin =
      (match m.knowledge.memory_diff_window with
       | Knowledge_state.Window_revs { from_rev; to_rev } ->
           Some
             {
               Model.pin_keeper = m.knowledge.memory_diff_keeper;
               from_rev;
               to_rev;
             }
       | Knowledge_state.Window_24h
       | Knowledge_state.Window_7d
       | Knowledge_state.Window_30d ->
           None);
  }

let jump_to_keeper ?tab ?trace_section ?causal_turn_ref ?zoomed ?pane_index
    ?(preserve_return = true) (m : Model.t) (name : string) =
  let causal_denied =
    match causal_turn_ref with
    | None -> None
    | Some _ -> (
        match Rbac_policy.decide_keeper_tab m.auth_session Nav.Keeper_trace with
        | Rbac.Allowed -> None
        | Rbac.Denied reason -> Some reason)
  in
  match causal_denied with
  | Some reason ->
      ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )
  | None ->
  let target_tab =
    match (tab, causal_turn_ref) with
    | Some t, _ -> t
    | None, Some _ -> Nav.Keeper_trace
    | None, None -> m.fleet.keeper_dive_tab
  in
  let effective_trace_section =
    match (trace_section, causal_turn_ref) with
    | Some sec, _ -> Some sec
    | None, Some _ -> Some Keeper_context_store.Trace_causal
    | None, None -> None
  in
  let keeper_context =
    let kc0 =
      match causal_turn_ref with
      | Some tr ->
          m.keeper_context
          |> Keeper_context_store.clear_pinned_causal_turn_refs
               ~except_keeper:name
          |> Keeper_context_store.pin_causal_turn_ref ~keeper:name (Some tr)
      | None ->
          Keeper_context_store.clear_pinned_causal_turn_refs m.keeper_context
    in
    match effective_trace_section with
    | Some sec ->
        Keeper_context_store.set_trace_section ~keeper:name sec kc0
    | None -> kc0
  in
  let should_push_return =
    preserve_return
    && (Option.is_some m.nav.overlay
        || Option.is_some (Model.active_inspector m)
        || not (Nav.equal_workspace m.nav.workspace Nav.Keepers))
  in
  let workspace_return_stack =
    if should_push_return then
      capture_workspace_return_frame m :: m.nav.workspace_return_stack
    else if preserve_return then m.nav.workspace_return_stack
    else []
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Keepers;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let fleet0 =
    let in_filtered =
      List.exists
        (fun (k : Wire_keepers_roster.keeper_summary) -> String.equal k.name name)
        (Fleet_roster.filtered_keepers m.fleet)
    in
    if in_filtered || String.equal (String.trim m.fleet.filter_query) "" then
      m.fleet
    else Fleet_roster.set_filter "" m.fleet
  in
  let fleet =
    fleet0
    |> Fleet_roster.select_keeper name
    |> Fleet_roster.set_keeper_dive_tab target_tab
  in
  let drafts =
    m.drafts |> Drafts.set_active_keeper name |> Drafts.set_focus false
    |> Nav_sidebar.clear_btw_if_leaving m
  in
  let config = sync_config_for_keeper_tab ~name ~tab:target_tab m.config in
  let knowledge =
    let base0 =
      m.knowledge |> Knowledge_board_store.clear_armed_vote
      |> Knowledge_documents_store.clear_pending_artifact_revision
      |> Knowledge_documents_store.clear_pending_wiki_edit
    in
    match target_tab with
    | Nav.Keeper_memory ->
        base0
        |> Knowledge_memory_store.close_memory_diagram
        |> Knowledge_memory_store.set_memory_diff_keeper (Some name)
    | Nav.Keeper_work_sandbox
    | Nav.Keeper_files
    | Nav.Keeper_chat
    | Nav.Keeper_trace
    | Nav.Keeper_config
    | Nav.Keeper_identity ->
        base0
        |> Knowledge_memory_store.unpin_memory_diff_revs
        |> Knowledge_memory_store.close_memory_reading
        |> Knowledge_memory_store.close_memory_diagram
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      fleet;
      keeper_context;
      config;
      knowledge;
      infra =
        Infra_store.sync_runtime_trace_keeper ~keeper:name
          { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let want_zoom =
    match zoomed with
    | Some z -> z
    | None ->
        not (Model.uses_keeper_split ~width:(Pane_layout.inner_body_width next0) next0)
  in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let target_pane = Option.value pane_index ~default:1 in
  let max_pane = max 0 (Pane_layout.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane target_pane) in
  let next =
    if eff_zoomed then
      let z_m =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = true;
              pre_zoom_pane_index = Some clamped;
              pane_index = 0;
            };
        }
      in
      let z_max = max 0 (Pane_layout.focusable_pane_count z_m - 1) in
      let z_pane =
        match pane_index with
        | Some p -> max 0 (min z_max p)
        | None -> 0
      in
      { z_m with nav = { z_m.nav with pane_index = z_pane } }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_knowledge_thread ?zoomed ?return_from (m : Model.t)
    (post_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Knowledge;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let already_fresh_thread =
    match m.knowledge.active_thread with
    | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
        String.equal tp.id post_id
    | Observed.Failed { retryable = false; _ } ->
        Knowledge_state.targets_post ~post_id m.knowledge
    | Observed.Loading _
    | Observed.Value { freshness = Observed.Stale; _ }
    | Observed.Absent
    | Observed.Unreported
    | Observed.Failed _ ->
        false
  in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
    |> Knowledge_board_store.select_post_by_id
         ~read:
           (Cmd.read_of_get ~epoch:m.epoch ~now:m.freshness.last_mono
              (Cmd.Get_board_thread { post_id }))
         ~post_id
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:false in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Pane_layout.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane 1) in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  let cmds =
    if already_fresh_thread then View_fetches.fetches_for_current_view next
    else
      Cmd.Http_get
        {
          epoch = next.epoch;
          req = Cmd.Get_board_thread { post_id };
        }
      :: View_fetches.fetches_for_current_view next
  in
  (next, cmds)

let jump_to_knowledge_wiki ?zoomed ?return_from (m : Model.t) (slug : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Knowledge;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
    |> Knowledge_documents_store.select_wiki_slug ~slug
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:false in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Pane_layout.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane 1) in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_goal ?zoomed ?return_from (m : Model.t) (goal_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Work;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
  in
  match Work_store.select_goal_by_id ~goal_id m.work with
  | Error `Not_listed ->
      (* Zooming whatever stays selected would show, and let [a]/[x] act on,
         a different goal. *)
      ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
          (Say.make
             ~ko:(Printf.sprintf "목록에 없는 목표라 열지 않았습니다: %s" goal_id)
             ~en:(Printf.sprintf "Goal %s is not in the loaded list; not opened" goal_id))
          m
      , [] )
  | Ok work ->
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      work;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:true in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some 0;
            pane_index = 0;
          };
      }
    else next0
  in
  (next, View_fetches.fetches_for_current_view next)

let jump_to_task ?zoomed ?return_from (m : Model.t) (task_id : string) =
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = Nav.Work;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
  in
  match Work_store.select_task_by_id ~task_id m.work with
  | Error `Not_listed ->
      ( Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_warning
          (Say.make
             ~ko:(Printf.sprintf "목록에 없는 Task여서 열지 않았습니다: %s" task_id)
             ~en:(Printf.sprintf "Task %s is not in the loaded list; not opened" task_id))
          m
      , [] )
  | Ok work ->
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      work;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let want_zoom = Option.value zoomed ~default:true in
  let eff_zoomed = want_zoom && Model.can_zoom_current_view next0 in
  let next =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some 0;
            pane_index = 0;
          };
      }
    else next0
  in
  (next, View_fetches.fetches_for_current_view next)

let refresh_queue_on_entry (m : Model.t) =
  if Option.equal Nav.equal_overlay m.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)) then
    match Model.target_keeper m with
    | Some keeper ->
        let queue = Fleet_chat_stream.chat_queue_for ~keeper m.fleet in
        let fleet =
          Fleet_chat_stream.set_chat_queue ~keeper
            { queue with read = Observed.invalidate queue.read } m.fleet
        in
        { m with fleet }
    | None -> m
  else m

let jump_to_workspace ?(pane_index = 0) ?(zoomed = false) ?return_from
    (m : Model.t) ws =
  (* The return frame records where the user came from. A caller that
     retargets the destination tab before jumping passes the untouched model
     as [return_from] so the frame keeps the departure tab. *)
  let origin = Option.value return_from ~default:m in
  let workspace_return_stack =
    capture_workspace_return_frame origin :: origin.nav.workspace_return_stack
  in
  let nav0 =
    {
      m.nav with
      workspace = ws;
      inspector = None;
      inspector_return = None;
      workspace_return_stack;
      overlay = None;
      pane_index = 0;
      pre_zoom_pane_index = None;
      zoomed = false;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      inspector_scroll_offset = 0;
      inspector_fold = Model.Fold_compact;
      keeper_detail_scroll_offset = 0;
      json_scroll_offset = 0;
    }
  in
  let keep_ask = Pane_layout.has_preserved_ask_return nav0 in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let knowledge =
    m.knowledge
    |> Knowledge_memory_store.unpin_memory_diff_revs
    |> Knowledge_memory_store.close_memory_reading
    |> Knowledge_memory_store.close_memory_diagram
    |> Knowledge_documents_store.clear_pending_wiki_edit
    |> Knowledge_board_store.clear_armed_vote
    |> Knowledge_documents_store.clear_pending_artifact_revision
  in
  let attention =
    match ws with
    | Nav.Work when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox ->
        Attention.sync_selection ~query:m.work.filter_query m.attention
    | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
    | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
        m.attention
  in
  let next0 =
    {
      m with
      nav = nav0;
      drafts;
      config;
      knowledge;
      attention;
      infra = { m.infra with show_raw_json = false };
      runtime = { m.runtime with pending_addon_decl_path = None };
      inline_modal = None;
      ask_modal = (if keep_ask then m.ask_modal else None);
    }
    |> sync_config_for_keeper_view
    |> Sidebar_layout.sync_sidebar_cursor
  in
  let eff_zoomed = zoomed && Model.can_zoom_current_view next0 in
  let max_pane = max 0 (Pane_layout.focusable_pane_count next0 - 1) in
  let clamped = max 0 (min max_pane pane_index) in
  let next1 =
    if eff_zoomed then
      {
        next0 with
        nav =
          {
            next0.nav with
            zoomed = true;
            pre_zoom_pane_index = Some clamped;
            pane_index = 0;
          };
      }
    else { next0 with nav = { next0.nav with pane_index = clamped } }
  in
  let next = Nav_clamp.clamp_for_pane next1 in
  (next, View_fetches.fetches_for_current_view next)

let pop_workspace_return (m : Model.t) =
  match m.nav.workspace_return_stack with
  | [] -> None
  | frame :: rest ->
      let keep_ask =
        Option.equal Nav.equal_overlay frame.overlay (Some Nav.Ask_answer)
        || Pane_layout.has_preserved_ask_return
             {
               m.nav with
               inspector_return = frame.inspector_return;
               workspace_return_stack = rest;
             }
      in
      let restored_overlay, restored_ask_modal =
        match frame.overlay with
        | Some Nav.Ask_answer ->
            if Option.is_some m.ask_modal then (Some Nav.Ask_answer, m.ask_modal)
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
      let work0 =
        if Nav.equal_work_tab m.work.active_tab frame.work_tab then m.work
        else Work_store.set_tab frame.work_tab m.work
      in
      (* [entity_listed = false] when the frame's goal or task is no longer
         listed: the tab is restored but not zoomed onto another entity. *)
      let work, entity_listed =
        match frame.work_return_entity_id with
        | None -> (work0, true)
        | Some id -> (
            let reselect selected select =
              if Option.equal String.equal selected (Some id) then (work0, true)
              else
                match select work0 with
                | Ok w -> (w, true)
                | Error `Not_listed -> (work0, false)
            in
            match frame.work_tab with
            | Nav.Work_pipeline ->
                reselect
                  (Option.map (fun (g : Wire_goals.goal) -> g.id)
                     (Work_store.selected_goal work0))
                  (Work_store.select_goal_by_id ~goal_id:id)
            | Nav.Work_tasks ->
                reselect
                  (Option.map (fun (t : Wire_tasks.task) -> t.id)
                     (Work_store.selected_task work0))
                  (Work_store.select_task_by_id ~task_id:id)
            | Nav.Work_inbox
            | Nav.Work_harness
            | Nav.Work_schedules
            | Nav.Work_candle_scorecard ->
                (work0, true))
      in
      let knowledge0 =
        if Nav.equal_knowledge_tab m.knowledge.active_tab frame.knowledge_tab then
          m.knowledge
        else Knowledge_store.set_tab frame.knowledge_tab m.knowledge
      in
      let knowledge1 =
        knowledge0
        |> Knowledge_memory_store.unpin_memory_diff_revs
        |> Knowledge_memory_store.close_memory_reading
        |> Knowledge_board_store.clear_armed_vote
        |> Knowledge_documents_store.clear_pending_artifact_revision
        |> Knowledge_memory_store.close_memory_diagram
        |> Knowledge_documents_store.clear_pending_wiki_edit
      in
      (* The jump unpinned the revision range; the frame carries it back so
         [Esc] returns to the same comparison, not the pre-pin window. *)
      let knowledge =
        match frame.memory_diff_pin with
        | None -> knowledge1
        | Some { Model.pin_keeper; from_rev; to_rev } ->
            let keeper =
              if Option.equal String.equal knowledge1.memory_diff_keeper
                   pin_keeper
              then None
              else Some pin_keeper
            in
            Knowledge_memory_store.pin_memory_diff_revs ?keeper ~from_rev ~to_rev
              knowledge1
      in
      let runtime0 =
        if Nav.equal_runtime_tab m.runtime.active_tab frame.runtime_tab then
          m.runtime
        else Runtime_state.set_tab frame.runtime_tab m.runtime
      in
      let runtime = { runtime0 with pending_addon_decl_path = None } in
      let infra0 =
        if Nav.equal_infra_tab m.infra.active_tab frame.infra_tab then m.infra
        else Infra_store.set_tab frame.infra_tab m.infra
      in
      let infra = { infra0 with show_raw_json = false } in
      let drafts =
        m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m
      in
      let config = Config_store.cancel_edit_field m.config in
      let attention =
        match frame.workspace with
        | Nav.Work when Nav.equal_work_tab work.active_tab Nav.Work_inbox ->
            Attention.sync_selection ~query:work.filter_query m.attention
        | Nav.Pulse -> Attention.sync_selection ~query:"" m.attention
        | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra ->
            m.attention
      in
      let keeper_context =
        if Nav.equal_workspace m.nav.workspace Nav.Keepers then
          Keeper_context_store.clear_pinned_causal_turn_refs m.keeper_context
        else m.keeper_context
      in
      let next0 =
        {
          m with
          nav =
            {
              m.nav with
              workspace = frame.workspace;
              inspector = frame.inspector;
              inspector_return = frame.inspector_return;
              workspace_return_stack = rest;
              overlay = None;
              pane_index = 0;
              pre_zoom_pane_index = None;
              zoomed = false;
              filter_focused = false;
              sidebar_focused = false;
              inspector_scroll_offset = 0;
              inspector_fold = Model.Fold_compact;
              keeper_detail_scroll_offset = 0;
              json_scroll_offset = 0;
            };
          drafts;
          config;
          attention;
          keeper_context;
          work;
          knowledge;
          runtime;
          infra;
          inline_modal = None;
          ask_modal = restored_ask_modal;
        }
      in
      let restored_zoom =
        frame.zoomed && entity_listed && Model.can_zoom_current_view next0
      in
      let next1 =
        {
          next0 with
          nav =
            {
              next0.nav with
              zoomed = restored_zoom;
              pre_zoom_pane_index =
                (if restored_zoom then frame.pre_zoom_pane_index else None);
              pane_index = frame.pane_index;
            };
        }
      in
      let max_pane = max 0 (Pane_layout.focusable_pane_count next1 - 1) in
      let clamped_pane = max 0 (min max_pane frame.pane_index) in
      let next2 =
        { next1 with nav = { next1.nav with pane_index = clamped_pane } }
        |> Nav_clamp.clamp_for_pane
      in
      let next =
        { next2 with nav = { next2.nav with overlay = restored_overlay } }
        |> sync_config_for_keeper_view
        |> Sidebar_layout.sync_sidebar_cursor
      in
      Some (next, View_fetches.fetches_for_current_view next)
