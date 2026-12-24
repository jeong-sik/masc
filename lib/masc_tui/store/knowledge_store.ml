open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let set_tab active_tab t =
  let next0 = Knowledge_state.set_tab_raw active_tab t in
  let next1 = Knowledge_documents_store.prune_domain_tabs active_tab next0 in
  match Knowledge_documents_store.active_doc_tab_for active_tab next1 with
  | Some key -> Knowledge_documents_store.sync_selection_to_doc_tab ~allow_clear_filter:true key next1
  | None -> Knowledge_documents_store.sync_active_doc_tab_to_selection next1

let cycle_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_knowledge_tab t.Knowledge_state.active_tab
    | Keymap.Prev -> Nav.prev_knowledge_tab t.Knowledge_state.active_tab
  in
  set_tab next_tab t

let active_list_len t =
  match t.Knowledge_state.active_tab with
  | Nav.Knowledge_board -> List.length (Knowledge_board_store.board_display_posts t)
  | Nav.Knowledge_wiki -> List.length (Knowledge_documents_store.wiki_display_pages t)
  | Nav.Knowledge_artifacts -> List.length (Knowledge_documents_store.artifacts_filtered t)
  | Nav.Knowledge_memory -> List.length (Knowledge_memory_store.memory_left_rows t)
  | Nav.Knowledge_studio -> 0

let move_selection ?(pane_index = 0) ?viewport_rows ?max_detail_scroll ~delta t =
  match t.Knowledge_state.active_tab with
  | Nav.Knowledge_board | Nav.Knowledge_wiki | Nav.Knowledge_artifacts ->
      if pane_index = 1 then
        let max_scroll =
          match max_detail_scroll with
          | Some ms -> max 0 ms
          | None -> (
              let vis =
                max 1
                  (Option.value viewport_rows
                     ~default:Store_scroll.default_viewport_rows)
              in
              match t.Knowledge_state.active_tab with
              | Nav.Knowledge_board -> (
                  match Knowledge_board_store.board_detail_post t with
                  | Some p ->
                      max 0 (List.length (String.split_on_char '\n' p.body) - vis)
                  | None -> 0)
              | Nav.Knowledge_wiki -> (
                  let body_opt =
                    Option.bind (Knowledge_documents_store.selected_wiki_slug t)
                      (fun slug ->
                        Option.map
                          (fun (p : Wire_wiki.wiki_page_detail) ->
                            p.body_markdown)
                          (Observed.to_option (Knowledge_documents_store.wiki_page_for ~slug t)))
                  in
                  match body_opt with
                  | Some body ->
                      max 0 (List.length (String.split_on_char '\n' body) - vis)
                  | None -> 0)
              | Nav.Knowledge_artifacts -> (
                  match Knowledge_documents_store.selected_artifact t with
                  | Some a ->
                      let body_lines =
                        match Knowledge_documents_store.artifact_detail_for_entry a t with
                        | Some d ->
                            List.length (String.split_on_char '\n' d.content)
                        | None -> 0
                      in
                      max 0 (8 + body_lines - vis)
                  | None -> 0)
              | Nav.Knowledge_memory | Nav.Knowledge_studio -> 0)
        in
        let detail_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (t.Knowledge_state.detail_scroll_offset + delta)
        in
        { t with Knowledge_state.detail_scroll_offset }
      else
        let len = active_list_len t in
        let selected_index = Knowledge_state.clamp_index len (t.Knowledge_state.selected_index + delta) in
        let header_row, vis_row =
          match t.active_tab with
          | Nav.Knowledge_board -> Knowledge_board_store.board_row t ~selected_index
          | Nav.Knowledge_wiki -> Knowledge_documents_store.wiki_row t ~selected_index
          | Nav.Knowledge_artifacts | Nav.Knowledge_memory | Nav.Knowledge_studio ->
              (selected_index, selected_index)
        in
        let scroll_offset =
          Knowledge_state.adjust_grouped_scroll ?viewport_rows ~scroll:t.Knowledge_state.scroll_offset
            ~header_row vis_row
        in
        let same_selection =
          Int.equal selected_index t.Knowledge_state.selected_index
          && (delta = 0 || len = 0 || Option.is_none t.Knowledge_state.pending_wiki_jump_slug)
        in
        let detail_scroll_offset =
          if same_selection then t.Knowledge_state.detail_scroll_offset else 0
        in
        let pending_wiki_edit_slug =
          if same_selection then t.Knowledge_state.pending_wiki_edit_slug else None
        in
        let active_thread_target =
          match Knowledge_board_store.uncached_thread_target t with
          | Some _ when not same_selection -> None
          | Some _ | None -> t.Knowledge_state.active_thread_target
        in
        let updated =
          {
            t with
            selected_index;
            active_thread_target;
            Knowledge_state.pending_wiki_jump_slug =
              (if same_selection then t.Knowledge_state.pending_wiki_jump_slug else None);
            Knowledge_state.wiki_reading = (if same_selection then t.Knowledge_state.wiki_reading else None);
            scroll_offset;
            detail_scroll_offset;
            pending_wiki_edit_slug;
            Knowledge_state.pending_artifact_revision =
              (if same_selection then t.Knowledge_state.pending_artifact_revision else None);
            Knowledge_state.armed_vote = (if same_selection then t.Knowledge_state.armed_vote else None);
            Knowledge_state.thread_view = (if same_selection then t.Knowledge_state.thread_view else Knowledge_state.Thread_post);
            Knowledge_state.thread_selected_comment =
              (if same_selection then t.Knowledge_state.thread_selected_comment else None);
            Knowledge_state.thread_comment_scroll =
              (if same_selection then t.Knowledge_state.thread_comment_scroll else 0);
            Knowledge_state.artifact_search_query =
              (if same_selection then t.Knowledge_state.artifact_search_query else "");
            Knowledge_state.artifact_search_match_idx =
              (if same_selection then t.Knowledge_state.artifact_search_match_idx else 0);
          }
        in
        if same_selection then updated
        else (
          match updated.Knowledge_state.active_tab with
          | Nav.Knowledge_wiki -> (
              match Knowledge_documents_store.selected_wiki_page updated with
              | Some p -> Knowledge_documents_store.record_doc_tab (Knowledge_state.Tab_wiki p.slug) updated
              | None -> updated)
          | Nav.Knowledge_artifacts -> (
              match Knowledge_documents_store.selected_artifact updated with
              | Some a -> Knowledge_documents_store.record_doc_tab (Knowledge_state.Tab_artifact a.id) updated
              | None -> updated)
          | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> updated)
  | Nav.Knowledge_studio -> t
  | Nav.Knowledge_memory ->
      if pane_index = 1 then
        match t.Knowledge_state.memory_diagram with
        | Some d
          when Knowledge_memory_store.memory_diagram_matches_scope ~keeper_opt:t.Knowledge_state.memory_diff_keeper d
          ->
            let max_scroll = Option.value max_detail_scroll ~default:0 in
            Knowledge_memory_store.scroll_memory_diagram ~max_scroll ~delta t
        | Some _ | None -> (
            match t.Knowledge_state.memory_reading with
            | Some entry
              when Knowledge_memory_reading.memory_reading_matches_scope ~keeper_opt:t.Knowledge_state.memory_diff_keeper
                     entry ->
                let max_scroll = Option.value max_detail_scroll ~default:0 in
                Knowledge_memory_store.scroll_memory_reading ~max_scroll ~delta t
            | Some _ | None -> (
                match t.Knowledge_state.memory_diff_keeper, t.Knowledge_state.memory_view_mode with
                | Some kp, Knowledge_state.View_evolution ->
                    Knowledge_memory_store.move_memory_activity ~keeper:kp ?viewport_rows ~delta t
                | Some kp, Knowledge_state.View_facts ->
                    Knowledge_memory_store.move_memory_facts ~keeper:kp ?viewport_rows ~delta t
                | Some _, Knowledge_state.View_diff
                | None, (Knowledge_state.View_evolution | Knowledge_state.View_facts | Knowledge_state.View_diff) ->
                    let max_scroll =
                      match max_detail_scroll with
                      | Some ms -> max 0 ms
                      | None ->
                          let vis =
                            max 1
                              (Option.value viewport_rows
                                 ~default:Store_scroll.default_viewport_rows)
                          in
                          max 0 (Knowledge_memory_store.memory_diff_line_count t - vis)
                    in
                    let diff_scroll_offset =
                      Store_scroll.clamp_scroll ~max_scroll
                        (t.Knowledge_state.diff_scroll_offset + delta)
                    in
                    let entry_delta =
                      let ad = abs delta in
                      if ad <= 1 || ad >= 100_000 then delta
                      else
                        let step = max 1 (ad / 3) in
                        if delta < 0 then -step else step
                    in
                    let selected_diff_index =
                      Knowledge_state.clamp_index (Knowledge_memory_store.memory_diff_entry_count t)
                        (t.Knowledge_state.selected_diff_index + entry_delta)
                    in
                    { t with Knowledge_state.diff_scroll_offset; selected_diff_index }))
      else
        let len = active_list_len t in
        let selected_index = Knowledge_state.clamp_index len (t.Knowledge_state.selected_index + delta) in
        let scroll_offset =
          Store_scroll.adjust_scroll ?viewport_rows ~scroll:t.Knowledge_state.scroll_offset
            selected_index
        in
        let moved = { t with Knowledge_state.selected_index; scroll_offset } in
        match Knowledge_memory_store.selected_memory_left_row moved with
        | Some Knowledge_state.Left_world_scope -> Knowledge_memory_store.set_memory_diff_keeper None moved
        | Some (Knowledge_state.Left_writer w) -> Knowledge_memory_store.set_memory_diff_keeper (Some w.keeper) moved
        | Some (Knowledge_state.Left_conflict _) | None -> moved

let set_filter filter_query t =
  let wiki_search =
    if
      String.equal
        (String.lowercase_ascii (String.trim filter_query))
        (String.lowercase_ascii (String.trim t.Knowledge_state.filter_query))
    then t.Knowledge_state.wiki_search
    else Observed.absent
  in
  {
    t with
    filter_query;
    wiki_search;
    Knowledge_state.armed_vote = None;
    Knowledge_state.pending_artifact_revision = None;
    Knowledge_state.pending_wiki_jump_slug = None;
    Knowledge_state.wiki_reading = None;
    Knowledge_state.selected_index = 0;
    Knowledge_state.scroll_offset = 0;
    Knowledge_state.diff_scroll_offset = 0;
    Knowledge_state.detail_scroll_offset = 0;
    Knowledge_state.selected_fact_index = 0;
    Knowledge_state.facts_scroll_offset = 0;
    Knowledge_state.selected_activity_index = 0;
    Knowledge_state.activity_scroll_offset = 0;
    Knowledge_state.selected_diff_index = 0;
    Knowledge_state.memory_reading = None;
    Knowledge_state.memory_reading_scroll = 0;
    Knowledge_state.memory_diagram = None;
    Knowledge_state.pending_wiki_edit_slug = None;
  }
  |> Knowledge_documents_store.sync_active_doc_tab_to_selection

let mark_stale_all t =
  let t = Knowledge_documents_store.invalidate_artifacts t in
  {
    t with
    Knowledge_state.board = Observed.invalidate t.Knowledge_state.board;
    board_hearths = Observed.invalidate t.Knowledge_state.board_hearths;
    active_thread = Observed.invalidate t.Knowledge_state.active_thread;
    wiki_index = Observed.invalidate t.Knowledge_state.wiki_index;
    wiki_pages = Knowledge_state.String_map.map Observed.invalidate t.Knowledge_state.wiki_pages;
    wiki_log = Observed.invalidate t.Knowledge_state.wiki_log;
    wiki_lint = Observed.invalidate t.Knowledge_state.wiki_lint;
    active_artifact_detail = Observed.invalidate t.Knowledge_state.active_artifact_detail;
    pending_artifact_revision = None;
    artifact_checks = Observed.invalidate t.Knowledge_state.artifact_checks;
    world_memory = Observed.invalidate t.Knowledge_state.world_memory;
    memory_diffs = Knowledge_state.Memory_diff_map.map Observed.invalidate t.Knowledge_state.memory_diffs;
    memory_os_internals =
      Knowledge_state.String_map.map Observed.invalidate t.Knowledge_state.memory_os_internals;
    keeper_memory_facts =
      Knowledge_state.String_map.map Observed.invalidate t.Knowledge_state.keeper_memory_facts;
    keeper_memory_activity =
      Knowledge_state.String_map.map Observed.invalidate t.Knowledge_state.keeper_memory_activity;
    keeper_memory_health = Observed.invalidate t.Knowledge_state.keeper_memory_health;
    memory_health_keeper = Observed.invalidate t.Knowledge_state.memory_health_keeper;
    workspace_memory_ledger = Observed.invalidate t.Knowledge_state.workspace_memory_ledger;
    workspace_memory_ledger_auth_denied = false;
    workspace_memory_context = Observed.invalidate t.Knowledge_state.workspace_memory_context;
    workspace_memory_context_auth_denied = false;
    keeper_memory_facts_auth_denied = Knowledge_state.String_set.empty;
    keeper_memory_journal = Observed.invalidate t.Knowledge_state.keeper_memory_journal;
    keeper_memory_journal_auth_denied = Knowledge_state.String_set.empty;
  }
