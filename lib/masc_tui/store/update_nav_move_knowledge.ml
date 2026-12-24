open Masc_tui_core

let moved_knowledge ~delta ~eff_pane ~has_matching_diagram ~max_detail_scroll ~viewport_rows
    (m : Model.t) =
  if has_matching_diagram then
    let max_scroll = Update_nav_scroll_limits.memory_diagram_max_scroll m in
    Knowledge_memory_store.scroll_memory_diagram ~max_scroll ~delta m.knowledge
  else if
    Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
    && eff_pane = 1
    && m.knowledge.thread_view = Knowledge_state.Thread_comments
  then
    match Knowledge_board_store.board_detail_post_id m.knowledge with
    | Some post_id -> (
        match Observed.to_option m.knowledge.active_thread with
        | Some (tp, _ :: _) when String.equal tp.id post_id ->
            let max_scroll = Knowledge_scroll_limits.knowledge_detail_max_scroll m in
            let thread_comment_scroll =
              Store_scroll.clamp_scroll ~max_scroll
                (m.knowledge.thread_comment_scroll
               + delta)
            in
            { m.knowledge with thread_comment_scroll }
        | Some _ | None -> m.knowledge)
    | None -> m.knowledge
  else if
    Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
    && eff_pane = 1
    && not
         (Knowledge_state.equal_memory_subview
            m.knowledge.memory_subview
            Knowledge_state.Mem_diff_flow)
  then
    let max_scroll = Knowledge_scroll_limits.knowledge_detail_max_scroll m in
    Knowledge_memory_store.move_memory_subview_scroll ~max_scroll ~delta m.knowledge
  else
    Knowledge_store.move_selection ~pane_index:eff_pane
      ~viewport_rows ?max_detail_scroll ~delta
      m.knowledge

(* Asks for what the list now names, when that is not what the detail holds. *)
let reads_for_selection ~eff_pane ~(knowledge : Knowledge_state.t) ~(next0 : Model.t)
    ~prev_art_id ~prev_mem_keeper ~prev_post_id (m : Model.t) =
  match knowledge.active_tab, eff_pane with
  | Nav.Knowledge_wiki, 0 ->
      (next0, View_fetches.selected_wiki_page_fetch next0)
  | Nav.Knowledge_memory, 0 ->
      let cmds =
        if not (Option.equal String.equal prev_mem_keeper knowledge.memory_diff_keeper)
        then View_fetches.fetches_for_current_view next0
        else []
      in
      (next0, cmds)
  | Nav.Knowledge_artifacts, 0 -> (
      match Knowledge_documents_store.selected_artifact knowledge with
      | Some a ->
          let loaded_matches =
            Option.is_some (Knowledge_documents_store.artifact_detail_for_entry a knowledge)
          in
          let cmds =
            if
              (not (Option.equal String.equal prev_art_id (Some a.id)))
              || not loaded_matches
            then
              [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req = Cmd.Get_artifact_detail { id = a.id; revision = Some a.revision };
                  };
              ]
            else []
          in
          (next0, cmds)
      | None -> (next0, []))
  | Nav.Knowledge_board, 0 -> (
      match Knowledge_board_store.board_detail_post_id knowledge with
      | Some post_id ->
          let thread_matches =
            match knowledge.active_thread with
            | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                String.equal tp.id post_id
            | Observed.Failed { retryable = false; _ }
            | Observed.Loading _ ->
                Option.equal String.equal knowledge.active_thread_target (Some post_id)
            | Observed.Value { freshness = Observed.Stale; _ }
            | Observed.Absent
            | Observed.Unreported
            | Observed.Failed { retryable = true; _ } ->
                false
          in
          if
            (not (Option.equal String.equal prev_post_id (Some post_id)))
            || not thread_matches
          then
            let req = Cmd.Get_board_thread { post_id; comment_limit = Some 100 } in
            let knowledge' =
              Knowledge_board_store.mark_thread_loading
                ~post_id
                ~read: (Cmd.read_of_get ~epoch:m.epoch ~now:m.freshness.last_mono req)
                knowledge
            in
            ( { next0 with knowledge = knowledge' }
            , [ Cmd.Http_get { epoch = m.epoch; req } ] )
          else (next0, [])
      | None -> (next0, []))
  | Nav.Knowledge_wiki, _
  | Nav.Knowledge_artifacts, _
  | Nav.Knowledge_board, _
  | Nav.Knowledge_studio, _
  | Nav.Knowledge_memory, _ ->
      (next0, [])

let apply_move ~delta ~pane_index ~viewport_rows (m : Model.t) =
  let eff_pane =
    if Model.is_zoomed_active m then 1
    else pane_index
  in
  let prev_mem_keeper = m.knowledge.memory_diff_keeper in
  let has_matching_diagram =
    Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
    && Option.is_some (Memory_diagram.active_diagram m)
  in
  let has_matching_reading =
    Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory
    &&
    match m.knowledge.memory_reading with
    | Some entry ->
        Knowledge_memory_reading.memory_reading_matches_scope
          ~keeper_opt:m.knowledge.memory_diff_keeper entry
    | None -> false
  in
  (* The Board post the detail shows: an uncached jump target until the list
     selection moves off its row. *)
  let prev_post_id = Knowledge_board_store.board_detail_post_id m.knowledge in
  let prev_art_id =
    match Knowledge_documents_store.selected_artifact m.knowledge with
    | Some a -> Some a.id
    | None -> None
  in
  let max_detail_scroll =
    if eff_pane = 1 then
      if has_matching_diagram then
        Some (Update_nav_scroll_limits.memory_diagram_max_scroll m)
      else if has_matching_reading then
        Some (Update_nav_scroll_limits.memory_reading_max_scroll m)
      else Some (Knowledge_scroll_limits.knowledge_detail_max_scroll m)
    else None
  in
  let knowledge =
    moved_knowledge ~delta ~eff_pane ~has_matching_diagram ~max_detail_scroll ~viewport_rows m
  in
  let next0 = { m with knowledge } in
  reads_for_selection ~eff_pane ~knowledge ~next0 ~prev_art_id ~prev_mem_keeper ~prev_post_id m
