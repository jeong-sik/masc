open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let help_max_scroll (m : Model.t) =
  let modal_w = min (max 0 (m.viewport.cols - 4)) 128 in
  let modal_h = min (max 0 (m.viewport.rows - 4)) 28 in
  let inner_w = if modal_w >= 2 && modal_h >= 2 then modal_w - 2 else 0 in
  let inner_h = if modal_w >= 2 && modal_h >= 2 then modal_h - 2 else 0 in
  if inner_w <= 0 || inner_h <= 0 then 0
  else
    let pad_x = if inner_w >= 72 then 2 else 1 in
    let content_w = max 0 (inner_w - (2 * pad_x)) in
    let tui_lbl = Server_build_label.tui_build_label m in
    let server_lbl = Server_build_label.server_build_label m in
    let has_build_bar =
      ((not (String.equal tui_lbl "")) || Option.is_some server_lbl)
      && inner_h >= 4
    in
    let build_header_h =
      if not has_build_bar then 0 else if inner_h >= 6 then 2 else 1
    in
    let body_after_build_h = max 0 (inner_h - build_header_h) in
    let filter_header_h =
      if body_after_build_h < 3 then 0
      else if body_after_build_h >= 5 then 2
      else 1
    in
    let content_h = max 1 (body_after_build_h - filter_header_h) in
    let compact_count (grp : Keymap.help_group) =
      1 + List.length grp.entries + 1
    in
    let groups =
      Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang:m.lang
      |> List.filter_map (fun (g : Keymap.help_group) ->
             let entries =
               List.filter
                 (fun (e : Keymap.help_entry) ->
                   Rbac_policy.can_run_keymap_action_in_model m e.action)
                 g.entries
             in
             if entries = [] then None else Some { g with entries })
      |> Keymap.filter_help_groups ~query:m.nav.help_filter_query
    in
    let is_left_cat = function
      | Keymap.Cat_actions | Keymap.Cat_navigation -> true
      | Keymap.Cat_overlays | Keymap.Cat_composer | Keymap.Cat_approval -> false
    in
    let left_lines =
      List.fold_left
        (fun acc (g : Keymap.help_group) ->
          if is_left_cat g.category then acc + compact_count g else acc)
        0 groups
    in
    let right_lines =
      List.fold_left
        (fun acc (g : Keymap.help_group) ->
          if not (is_left_cat g.category) then acc + compact_count g else acc)
        0 groups
    in
    let total =
      if content_w >= 72 then max left_lines right_lines
      else left_lines + right_lines
    in
    max 0 (total - content_h)

let queue_context_max_scroll (m : Model.t) tab =
  let modal_h = min (max 0 (m.viewport.rows - 4)) 24 in
  let inner_h = if modal_h >= 2 then modal_h - 2 else 0 in
  let body_h = max 1 (inner_h - 2) in
  let keeper =
    match Model.target_keeper m with
    | Some k -> k
    | None -> Drafts.target_keeper_key m.drafts
  in
  let total_rows =
    match tab with
    | Nav.Drawer_queue ->
        let queue, txs = Model.drawer_queue ~keeper m in
        let server_rows = List.length queue.operations in
        let local_rows = List.length txs in
        let others = Drafts.other_keepers_draft_count m.drafts in
        let running_rows = if Option.is_some queue.running_batch then 1 else 0 in
        let draft_rows =
          if String.equal (String.trim (Drafts.draft_for ~keeper m.drafts).text) ""
          then 0
          else 3
        in
        Chat_submit.queue_intro_rows m ~keeper + running_rows + 1 + server_rows
        + (if txs = [] then 0 else 1 + local_rows)
        + draft_rows + (if others > 0 then 1 else 0)
    | Nav.Drawer_schedules -> List.length (Work_store.schedules_list m.work)
    | Nav.Drawer_context ->
        let keeper_opt = Fleet_state.find_keeper ~name:keeper m.fleet in
        let ctx_st =
          Keeper_context_store.get_keeper ~keeper m.keeper_context
        in
        let eff_row =
          match Observed.to_option m.runtime.efficiency with
          | None -> None
          | Some eff ->
              List.find_opt
                (fun (r : Wire_keeper_efficiency.keeper_efficiency_row) ->
                  String.equal r.keeper keeper)
                eff.keepers
        in
        let turn_entry = Keeper_context_store.selected_turn_entry ctx_st in
        let r = ref 0 in
        (match Observed.to_option ctx_st.turn_records, turn_entry with
        | Some _, Some _ -> r := !r + 1
        | _ -> ());
        (* Ratio gauge + spacer *)
        r := !r + 3;
        (* Cache bar / fallback turn composition *)
        (match eff_row with
        | Some _ -> r := !r + 4
        | None -> r := !r + (if Option.is_some turn_entry then 3 else 1));
        if Option.is_some keeper_opt then r := !r + 1;
        if Option.is_some eff_row && Option.is_some turn_entry then r := !r + 3;
        if Option.is_some (Keeper_context_store.cache_outcome_for_selected_turn ctx_st)
        then r := !r + 1;
        if Option.is_some (Observed.to_option ctx_st.next_request) then
          r := !r + 1;
        (* Spacer + turn history section *)
        r := !r + 1;
        (match Fleet_transcript_view.turn_records_for ~keeper m.fleet with
        | Observed.Value { data; _ } ->
            let measured =
              List.filter_map Wire_turn_context_fill.turn_record_context_fill data.rows
            in
            r := !r + 1 + (if measured = [] then 1 else 2)
            + if data.skipped_rows > 0 then 1 else 0
        | Observed.Loading _ | Observed.Failed _ | Observed.Absent
        | Observed.Unreported ->
            r := !r + 1);
        (* Spacer + compaction facts *)
        r := !r + 2;
        !r
  in
  max 0 (total_rows - body_h)

let keeper_tab_max_scroll ~embedded (m : Model.t) ~name ~tab =
  let content_w, content_h =
    Chat_transcript.keeper_content_rect_size ~embedded ~model:m
  in
  if content_w <= 0 || content_h <= 0 then 0
  else
    match tab with
    | Nav.Keeper_memory -> (
        let subbar_h = if content_h >= 4 then 1 else 0 in
        let body_h = max 0 (content_h - subbar_h) in
        match m.knowledge.keeper_memory_subview with
        | Knowledge_state.Kmem_diff_flow ->
            let footer_h = if body_h >= 7 then 2 else 0 in
            let inner_h = max 0 (body_h - footer_h) in
            let hdr_rows =
              match
                Observed.to_option
                  (Knowledge_memory_store.memory_diff_for ~keeper:(Some name)
                     ~window:m.knowledge.memory_diff_window m.knowledge)
              with
              | Some
                  {
                    retrieval_heat = heat;
                    body = Wire_memory_diff.Keeper_diff _;
                    _;
                  } ->
                  let has_os =
                    Option.is_some
                      (Observed.to_option
                         (Knowledge_memory_store.memory_os_internals_for ~keeper:name
                            m.knowledge))
                  in
                  let base = 2 + if has_os then 1 else 0 in
                  let heat_rows =
                    match heat with
                    | Some h when h.hot + h.warm + h.cold + h.never_retrieved > 0
                                  && inner_h - base >= 4 -> 3
                    | None when inner_h > base -> 1
                    | Some _ | None -> 0
                  in
                  let y_after_heat = base + heat_rows in
                  let flow_h =
                    Masc_tui_ui.Memory_flow.chart_height_for
                      ~avail_h:(inner_h - y_after_heat)
                  in
                  let flow_rows =
                    if flow_h > 0 then
                      let rem_after = inner_h - (y_after_heat + flow_h) in
                      flow_h + if rem_after > 0 then 1 else 0
                    else 0
                  in
                  y_after_heat + flow_rows
              | Some { body = Wire_memory_diff.World_diff _; _ } | None -> 0
            in
            let vis_h = max 1 (inner_h - hdr_rows) in
            let total =
              Knowledge_memory_store.keeper_memory_diff_line_count ~name m.knowledge
            in
            max 0 (total - vis_h)
        | Knowledge_state.Kmem_health
        | Knowledge_state.Kmem_facts_tree
        | Knowledge_state.Kmem_journal ->
            let pad_x =
              if content_w < 20 then 0
              else if content_w < 44 then 1
              else Masc_tui_ui.Layout.card_pad_x (Surface_frame.ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total =
              List.length
                (Memory_detail_lines.keeper_memory_subview_lines ~width:inner_w ~name m.knowledge)
            in
            max 0 (total - max 1 body_h))
    | Nav.Keeper_trace -> (
        let trace_hdr_h =
          if content_h >= 6 then 2 else if content_h >= 2 then 1 else 0
        in
        let trace_body_h = max 1 (content_h - trace_hdr_h) in
        let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
        match ks.trace_section with
        | Keeper_context_store.Trace_metrics_logs ->
            let pad_x =
              if content_w < 20 then 0
              else if content_w < 44 then 1
              else Masc_tui_ui.Layout.card_pad_x (Surface_frame.ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total = List.length (Keeper_detail_lines.keeper_logs_lines ~width:inner_w ~name ks) in
            max 0 (total - trace_body_h)
        | Keeper_context_store.Trace_runtime -> (
            match Infra_store.runtime_trace_for ~keeper:name m.infra with
            | None -> 0
            | Some tr ->
                let tree_h = max 1 (trace_body_h - 3) in
                max 0 (Masc_tui_ui.Json_tree.line_count ~max_depth:4 tr.raw - tree_h))
        | Keeper_context_store.Trace_context
        | Keeper_context_store.Trace_tool_calls ->
            0)
    | Nav.Keeper_identity ->
        let pad_x =
          if content_w < 20 then 0
          else if content_w < 44 then 1
          else Masc_tui_ui.Layout.card_pad_x (Surface_frame.ui_bp m)
        in
        let inner_w = max 1 (content_w - (2 * pad_x)) in
        let total =
          List.length (Keeper_identity_rows.keeper_identity_lines ~width:inner_w ~name m)
        in
        max 0 (total - max 1 content_h)
    | Nav.Keeper_work_sandbox ->
        let left_h =
          if content_w >= 76 then content_h
          else
            match
              Masc_tui_ui.Layout.split_v ~gap:1
                (Rect.make ~x:0 ~y:0 ~w:content_w ~h:content_h)
                [ Masc_tui_ui.Layout.Ratio 0.56; Masc_tui_ui.Layout.Flex 1 ]
            with
            | t :: _ -> t.h
            | [] -> content_h
        in
        let n_tasks =
          List.length
            (List.filter
               (fun (tk : Wire_tasks.task) ->
                 Option.equal String.equal (Wire_tasks.assignee tk.status)
                   (Some name))
               (Work_store.tasks m.work))
        in
        let n_scheds =
          List.length
            (Keeper_cadence.keeper_schedules ~name (Work_store.schedules_list m.work))
        in
        let n_posts =
          List.length
            (List.filter
               (fun (p : Wire_board.board_post) -> String.equal p.author name)
               (Knowledge_board_store.filtered_posts m.knowledge))
        in
        (* Fixed rows besides the cadence block: three section hairlines
           (tasks, schedules, posts) and three blank spacers separating them. *)
        let total_rows =
          Keeper_cadence.block_rows (Fleet_turns.turn_pulse m.fleet name)
          + 6
          + max 1 n_tasks + max 1 n_scheds + max 1 n_posts
        in
        max 0 (total_rows - max 1 left_h)
    | Nav.Keeper_chat
    | Nav.Keeper_config ->
        0

let memory_reading_max_scroll (m : Model.t) =
  match m.knowledge.memory_reading with
  | None -> 0
  | Some entry ->
      let bp = Surface_frame.ui_bp m in
      let br = Surface_frame.ui_body_rect m in
      let keeper_padded_w cw =
        let pad_x =
          if cw < 20 then 0
          else if cw < 44 then 1
          else Masc_tui_ui.Layout.card_pad_x bp
        in
        max 0 (cw - (2 * pad_x))
      in
      let rect_w, rect_h =
        match Model.active_inspector m with
        | Some _ -> (0, 0)
        | None -> (
            match m.nav.workspace with
            | Nav.Keepers
              when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
              ->
                let zoomed_keeper =
                  Model.is_zoomed_active m
                in
                let cw, ch =
                  Chat_transcript.keeper_content_rect_size
                    ~embedded:(not zoomed_keeper) ~model:m
                in
                let subbar_h = if ch >= 4 then 1 else 0 in
                let ch_after = max 0 (ch - subbar_h) in
                let footer_h = if ch_after >= 7 then 2 else 0 in
                (keeper_padded_w cw, max 0 (ch_after - footer_h))
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_memory ->
                let content =
                  (Knowledge_panes.memory ~bp br m).detail
                  |> Surface_frame.ui_card_inner |> Surface_frame.ui_pad_content ~bp
                in
                (content.w, content.h)
            | Nav.Pulse
            | Nav.Work
            | Nav.Keepers
            | Nav.Knowledge
            | Nav.Runtime
            | Nav.Infra ->
                (0, 0))
      in
      if rect_w <= 0 || rect_h <= 1 then 0
      else
        (* [render_full_reading] reserves 1 row for the Full Reading header. *)
        let body_h = max 1 (rect_h - 1) in
        let total =
          List.length
            (Knowledge_memory_reading.project_memory_reading_lines ~width:rect_w
               ~theme:(Theme.of_preset m.theme_preset) ~lang:m.lang ~now_unix:m.freshness.last_wall_unix entry)
        in
        max 0 (total - body_h)

let memory_diagram_max_scroll (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (_, content_rect) ->
      let body_rect, _ = Memory_diagram.diagram_body_rect ~content_rect d in
      if Rect.is_empty body_rect then 0
      else
        let total =
          match Knowledge_memory_store.memory_diagram_rendered d with
          | Some (Knowledge_state.Diagram_text { lines; _ }) ->
              List.length lines
          | Some (Knowledge_state.Diagram_pele_png { fallback_lines; _ }) ->
              if Memory_diagram.can_render_png_in_rect ~content_rect d then 0
              else List.length fallback_lines
          | None -> 0
        in
        max 0 (total - body_rect.h)
  | (Some _ | None), (Some _ | None) -> 0

(* The lines of an inspector have the whole body for their card. *)
let inspector_content m =
  Surface_frame.ui_pad_content ~bp:(Surface_frame.ui_bp m)
    (Surface_frame.ui_card_inner (Surface_frame.ui_body_rect m))

let tool_inspector_max_scroll ~tool_name (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let card, _ = Runtime_panes.inspected_tool ~bp (Surface_frame.ui_body_rect m) in
  let content = Surface_frame.ui_pad_content ~bp (Surface_frame.ui_card_inner card) in
  Detail_text.rows_max_scroll content
    (List.length
       (Inspector_lines.tool_inspector_lines ~width:content.w
          ~theme:(Theme.of_preset m.theme_preset)
          m ~tool_name))

let skill_inspector_max_scroll ~reference m =
  let content = inspector_content m in
  Detail_text.rows_max_scroll content
    (List.length (Inspector_lines.skill_inspector_lines ~width:content.w m ~reference))

let exact_run_inspector_max_scroll ~run_id m =
  let content = inspector_content m in
  Detail_text.rows_max_scroll content
    (List.length (Inspector_lines.exact_run_inspector_lines ~width:content.w m ~run_id))

let file_inspector_max_scroll (peek : Nav.file_peek) (m : Model.t) =
  let content = inspector_content m in
  match Infra_store.file_peek_content ~keeper:peek.keeper ~path:peek.path m.infra with
  | Some c ->
      if Model.equal_fold_mode m.nav.inspector_fold Model.Fold_expanded
         && Masc_tui_ui.File_peek_mode.can_wrap_source
              (Masc_tui_ui.File_peek_mode.classify ~line:peek.line
                 ~path:peek.path ~content:c.content)
      then
        let rows = Inspector_lines.file_peek_display_lines ~width:content.w ~wrapped:true c.content in
        max 0 (List.length rows - max 1 (content.h - 1))
      else
        (* One header row above the peek body; measure rendered rows for the active mode. *)
        Masc_tui_ui.File_peek_mode.max_scroll
          ~theme:(Theme.of_preset m.theme_preset)
          ~width:content.w
          ~height:(max 0 (content.h - 1))
          ~path:peek.path ~line:peek.line ~content:c.content
  (* Nothing to measure until the body arrives. Bounding by the current
     offset keeps the target line [o] chose. *)
  | None -> m.nav.inspector_scroll_offset
