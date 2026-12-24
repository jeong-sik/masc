open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let cycle_sub_tab (m : Model.t) dir =
  match m.nav.overlay with
  | Some (Nav.Settings _) ->
      let config = Config_store.cycle_tab dir m.config in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Settings config.active_tab);
          filter_focused = false;
        }
      in
      let next = { m with nav; config } in
      (next, View_fetches.fetches_for_current_view next)
  | Some (Nav.Queue_context tab) ->
      let next_tab =
        match dir with
        | Keymap.Next -> Nav.next_queue_context_tab tab
        | Keymap.Prev -> Nav.prev_queue_context_tab tab
      in
      let next =
        {
          m with
          nav =
            {
              m.nav with
              overlay = Some (Nav.Queue_context next_tab);
              filter_focused = false;
              queue_scroll_offset = 0;
            };
        } |> Nav_jump.refresh_queue_on_entry
      in
      (next, View_fetches.fetches_for_current_view next)
  | Some Nav.Ask_answer -> (
      match m.ask_modal with
      | Some modal when not modal.editing_free_text ->
          let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
          ({ m with ask_modal = Some (Ask_modal_draft.ask_modal_step_question ~delta modal) }, [])
      | Some _ | None -> (m, []))
  | Some
      ( Nav.Palette
      | Nav.Incidents
      | Nav.Inline_action _
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ ) ->
      (m, [])
  | None -> (
      match m.nav.inspector with
      | Some _ -> (m, [])
      | None -> (
          match m.nav.workspace with
          | Nav.Pulse -> (m, [])
          | Nav.Work ->
              let work = Work_store.cycle_tab dir m.work in
              let attention =
                if Nav.equal_work_tab work.active_tab Nav.Work_inbox then
                  Attention.sync_selection ~query:work.filter_query m.attention
                else m.attention
              in
              let infra = { m.infra with show_raw_json = false } in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                  json_scroll_offset = 0;
                }
              in
              let next =
                { m with nav; work; attention; infra }
                |> Sidebar_layout.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Knowledge ->
              let knowledge = Knowledge_store.cycle_tab dir m.knowledge in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next =
                { m with nav; knowledge } |> Sidebar_layout.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Keepers ->
              let zoomed_keeper = Model.is_zoomed_active m in
              if
                (not (Model.is_personal_keepers_mode m))
                && (m.nav.pane_index >= 1 || zoomed_keeper)
              then
                let fleet = Fleet_roster.cycle_keeper_dive_tab dir m.fleet in
                let drafts =
                  if Nav.equal_keeper_tab fleet.keeper_dive_tab Nav.Keeper_chat
                  then m.drafts
                  else Drafts.set_focus false m.drafts
                in
                let next_pane = if zoomed_keeper then 0 else 1 in
                let nav =
                  {
                    m.nav with
                    pane_index = next_pane;
                    filter_focused = false;
                    keeper_detail_scroll_offset = 0;
                  }
                in
                let config = Config_store.cancel_edit_field m.config in
                let knowledge =
                  let k =
                    m.knowledge
                    |> Knowledge_memory_store.close_memory_reading
                    |> Knowledge_memory_store.close_memory_diagram
                  in
                  if Nav.equal_keeper_tab fleet.keeper_dive_tab Nav.Keeper_memory
                  then k
                  else Knowledge_memory_store.unpin_memory_diff_revs k
                in
                let next =
                  { m with nav; drafts; fleet; config; knowledge }
                  |> Nav_jump.sync_config_for_keeper_view
                in
                (next, View_fetches.fetches_for_current_view next)
              else
                let fleet = Fleet_roster.cycle_fleet_mode dir m.fleet in
                let nav =
                  {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
                in
                let next = { m with nav; fleet } in
                (next, View_fetches.fetches_for_current_view next)
          | Nav.Runtime ->
              let runtime =
                {
                  (Runtime_store.cycle_tab dir m.runtime) with
                  addon_catalog_mode = false;
                }
              in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next =
                {
                  m with
                  nav;
                  runtime;
                  infra = { m.infra with show_raw_json = false };
                }
                |> Sidebar_layout.sync_sidebar_cursor
              in
              (next, View_fetches.fetches_for_current_view next)
          | Nav.Infra ->
              let infra =
                {
                  (Infra_store.cycle_tab dir m.infra
                  |> Infra_store.set_code_right_mode Infra_store.Code_file)
                  with
                  show_raw_json = false;
                }
              in
              let nav =
                {
                  m.nav with
                  pane_index = 0;
                  pre_zoom_pane_index = None;
                  zoomed = false;
                  filter_focused = false;
                }
              in
              let next = { m with nav; infra } |> Sidebar_layout.sync_sidebar_cursor in
              (next, View_fetches.fetches_for_current_view next)))

let can_operate_knowledge_doc_tabs (m : Model.t) =
  Option.is_none m.nav.overlay
  && Option.is_none (Model.active_inspector m)
  && (not (Sidebar_layout.sidebar_has_focus m))
  && (Surface_frame.ui_body_rect m).h >= Wiki_card_layout.doc_tab_strip_min_h
  && Nav.equal_workspace m.nav.workspace Nav.Knowledge
  &&
  match m.knowledge.active_tab with
  | Nav.Knowledge_wiki | Nav.Knowledge_artifacts -> true
  | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> false

let finish_knowledge_doc_tab_change ~(prev : Model.t)
    (knowledge : Knowledge_state.t) =
  let next0 = { prev with knowledge } in
  let detail_scroll_offset =
    Int.min (Knowledge_scroll_limits.knowledge_detail_max_scroll next0) knowledge.detail_scroll_offset
  in
  let next =
    if Int.equal detail_scroll_offset knowledge.detail_scroll_offset then next0
    else { next0 with knowledge = { knowledge with detail_scroll_offset } }
  in
  let cmds =
    match next.knowledge.active_tab with
    | Nav.Knowledge_wiki ->
        let prev_slug =
          Knowledge_documents_store.selected_wiki_slug prev.knowledge
        in
        let next_slug =
          Knowledge_documents_store.selected_wiki_slug next.knowledge
        in
        if not (Option.equal String.equal prev_slug next_slug) then
          View_fetches.selected_wiki_page_fetch next
        else []
    | Nav.Knowledge_artifacts -> (
        let prev_art_id =
          Option.map
            (fun (a : Wire_artifacts.artifact_entry) -> a.id)
            (Knowledge_documents_store.selected_artifact prev.knowledge)
        in
        match Knowledge_documents_store.selected_artifact next.knowledge with
        | Some a ->
            let changed =
              not (Option.equal String.equal prev_art_id (Some a.id))
            in
            let loaded_matches =
              Option.is_some
                (Knowledge_documents_store.artifact_detail_for_entry a next.knowledge)
            in
            if changed && not loaded_matches then
              [
                Cmd.Http_get
                  {
                    epoch = next.epoch;
                    req =
                      Cmd.Get_artifact_detail
                        { id = a.id; revision = Some a.revision };
                  };
              ]
              |> Rbac_policy.filter_cmds next.auth_session
            else []
        | None -> [])
    | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> []
  in
  (next, cmds)

let cycle_knowledge_doc_tab dir (m : Model.t) =
  if not (can_operate_knowledge_doc_tabs m) then (m, [])
  else
    let knowledge = Knowledge_documents_store.cycle_doc_tab dir m.knowledge in
    if knowledge == m.knowledge then (m, [])
    else finish_knowledge_doc_tab_change ~prev:m knowledge

let close_knowledge_doc_tab (m : Model.t) =
  if not (can_operate_knowledge_doc_tabs m) then (m, [])
  else
    let knowledge = Knowledge_documents_store.close_active_doc_tab m.knowledge in
    if knowledge == m.knowledge then (m, [])
    else finish_knowledge_doc_tab_change ~prev:m knowledge
