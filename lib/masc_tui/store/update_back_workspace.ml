open Masc_tui_core

let clear_filters (m : Model.t) =
  if not (String.equal (Update_nav.current_filter_query m) "") then
    Update_nav.set_active_filter_query "" m
  else if
    Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
    && not (Work_store.equal_task_status_filter m.work.task_status_filter Work_store.Status_all)
  then
    ( { m with
        nav = { m.nav with pane_index = 0 };
        work = Work_store.set_task_status_filter Work_store.Status_all m.work;
      }
    , [] )
  else if
    Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
    && not (Work_store.equal_goal_phase_filter m.work.goal_phase_filter Work_store.Goal_filter_all)
  then
    ( { m with
        nav = { m.nav with pane_index = 0 };
        work = Work_store.set_goal_phase_filter Work_store.Goal_filter_all m.work;
      }
    , [] )
  else m, []

let return_or_clear m =
  match Update_nav.pop_workspace_return m with
  | Some result -> result
  | None -> clear_filters m

let back_from_code (m : Model.t) =
  if Option.is_some m.infra.code.name_picker then
    ({ m with infra = Infra_store.close_name_picker m.infra }, [])
  else if not (Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_file)
  then
    ({ m with infra = Infra_store.set_code_right_mode Infra_store.Code_file m.infra }, [])
  else return_or_clear m

let leave_pane (m : Model.t) =
  match m.nav.workspace with
  | Nav.Keepers
    when m.nav.pane_index = 1 && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_config ->
      ({ m with nav = { m.nav with pane_index = 0 } }, [])
  | Nav.Infra when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code ->
      back_from_code m
  | Nav.Runtime
    when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
         && m.runtime.addon_catalog_mode ->
      let next =
        { m with
          nav = { m.nav with pane_index = 0 };
          runtime = { m.runtime with addon_catalog_mode = false };
        }
        |> Update_nav.clamp_for_pane
      in
      next, []
  | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra | Nav.Runtime ->
      return_or_clear m

let unpin_memory (m : Model.t) =
  let next = { m with knowledge = Knowledge_memory_store.unpin_memory_diff_revs m.knowledge } in
  next, View_fetches.fetches_for_current_view next

let back_from_zoom (m : Model.t) =
  (* In a Keeper dive the comparison belongs to the zoomed detail. In
     Knowledge the comparison stays pinned when leaving zoom. *)
  if Model.asks_to_restore_preset m then
    ( { m with
        nav = { m.nav with pane_index = 0 };
        runtime = { m.runtime with preset_restore = None };
      }
    , [] )
  else if
    Nav.equal_workspace m.nav.workspace Nav.Keepers
    && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
    && Knowledge_memory_store.is_memory_diff_pinned m.knowledge
  then unpin_memory m
  else if Update_nav.wiki_link_back_ready m then Update_nav.wiki_link_back m
  else if Model.is_zoomed_active m then Update_nav.unzoom_view m, []
  else if
    Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
    && Knowledge_memory_store.is_memory_diff_pinned m.knowledge
  then unpin_memory m
  else leave_pane m

let has_raw_detail (m : Model.t) =
  m.infra.show_raw_json && Model.detail_visible m
  && match m.nav.workspace with
     | Nav.Work ->
         Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
         || Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
     | Nav.Runtime -> Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_failover_lanes
     | Nav.Infra -> Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes
     | Nav.Pulse | Nav.Knowledge | Nav.Keepers -> false

let close_raw_detail (m : Model.t) =
  let next =
    { m with
      infra = { m.infra with show_raw_json = false; detail_scroll_offset = 0 };
      runtime = { m.runtime with detail_scroll_offset = 0 };
      nav = { m.nav with json_scroll_offset = 0 };
    }
    |> Update_nav.clamp_for_pane
  in
  next, []

let back_from_detail (m : Model.t) =
  if Option.is_some m.knowledge.pending_wiki_edit_slug then
    ({ m with knowledge = Knowledge_documents_store.clear_pending_wiki_edit m.knowledge }, [])
  else if
    Model.is_artifact_doc_search_active m
    && not (String.equal m.knowledge.artifact_search_query "")
  then
    ({ m with knowledge = Knowledge_documents_store.set_artifact_search "" m.knowledge }, [])
  else if Model.is_board_detail_active m && m.knowledge.thread_view = Knowledge_state.Thread_comments
  then
    let knowledge =
      m.knowledge |> Knowledge_board_store.reset_thread_view |> Knowledge_board_store.clear_armed_vote
    in
    ({ m with knowledge }, [])
  else if
    Nav.equal_workspace m.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_failover_lanes
    && Runtime_store.raw_preview_warnings m.runtime <> []
  then
    ({ m with runtime = Runtime_store.dismiss_runtime_raw_preview m.runtime }, [])
  else if has_raw_detail m then close_raw_detail m
  else back_from_zoom m

let back_from_inspector (m : Model.t) =
  match m.nav.inspector with
  | Some _ -> Update_nav.close_inspector m
  | None ->
      let m =
        if m.nav.zoomed && not (Model.can_zoom_current_view m) then
          { m with nav = { m.nav with zoomed = false; pre_zoom_pane_index = None } }
        else m
      in
      back_from_detail m

let narrow_zoom (m : Model.t) =
  m.nav.zoomed
  && let unzoomed = { m with nav = { m.nav with zoomed = false } } in
     not (Model.uses_keeper_split ~width:(Model.inner_body_width unzoomed) unzoomed)

let chat_interrupt (m : Model.t) =
  if Option.is_some (Model.active_inspector m) || not (Model.is_in_keeper_chat m) then None
  else
    match Model.selected_keeper_name m with
    | None -> None
    | Some keeper ->
        (match Chat_live_phase.escape_interrupt_target ~model:m ~keeper with
         | Some (`Turn_token _) when narrow_zoom m -> None
         | Some target -> Some (keeper, target)
         | None -> None)

let back_from_reading ~now (m : Model.t) =
  if Option.is_some (Model.personal_memory_focused m) then
    Update_action_steps.back_out_of_personal_memory m, []
  else if Option.is_some (Memory_diagram.active_diagram m) then
    ({ m with knowledge = Knowledge_memory_store.close_memory_diagram m.knowledge }, [])
  else if Option.is_some (Update_action_reads.active_memory_reading m) then
    ({ m with knowledge = Knowledge_memory_store.close_memory_reading m.knowledge }, [])
  else
    match chat_interrupt m with
    | Some (keeper, target) ->
        Update_action_steps.request_keeper_interrupt ~from_escape:true ~now ~keeper ~target m
    | None -> back_from_inspector m

let back_from_composer (m : Model.t) =
  let drafts =
    match Composer_popup.resolve m with
    | Composer_popup.Composer_popup_slash _
      when String.equal (String.trim (Drafts.current_draft m.drafts).text) "/" ->
        (* A bare slash is a peek. Keep attachments when leaving it. *)
        m.drafts |> Drafts.clear_current_draft_text |> Drafts.set_focus false
    | Composer_popup.Composer_popup_slash _
    | Composer_popup.Composer_popup_mention _ -> Drafts.dismiss_popup m.drafts
    | Composer_popup.Composer_popup_none -> Drafts.set_focus false m.drafts
  in
  ({ m with drafts }, [])

let back ~now (m : Model.t) =
  if
    Option.is_some m.knowledge.armed_vote && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
  then ({ m with knowledge = Knowledge_board_store.clear_armed_vote m.knowledge }, [])
  else if m.nav.filter_focused then
    let cleared, cmds = Update_nav.set_active_filter_query "" m in
    ({ cleared with nav = { cleared.nav with filter_focused = false } }, cmds)
  else if Model.sidebar_has_focus m || Model.sidebar_drawer_open m then
    Update_nav.exit_sidebar_focus m, []
  else if Drafts.is_focused m.drafts then back_from_composer m
  else if Model.is_keeper_config_active m && Config_store.is_editing_field m.config then
    ({ m with config = Config_store.cancel_edit_field m.config }, [])
  else if Model.is_keeper_config_active m && not (String.equal m.config.search_query "") then
    ({ m with config = Config_store.set_search_query "" m.config }, [])
  else back_from_reading ~now m
