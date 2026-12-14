[@@@ocaml.warning "+44"]

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_nav

let move_sidebar (m : Model.t) (dir : Keymap.move_dir) =
  let n = List.length Nav.all_menu_items in
  if n <= 0 then (m, [])
  else
    let next_cursor =
      match dir with
      | Keymap.Up -> clamp_index n (m.nav.sidebar_cursor - 1)
      | Keymap.Down -> clamp_index n (m.nav.sidebar_cursor + 1)
      | Keymap.Page_up -> clamp_index n (m.nav.sidebar_cursor - 6)
      | Keymap.Page_down -> clamp_index n (m.nav.sidebar_cursor + 6)
      | Keymap.Home -> 0
      | Keymap.End -> n - 1
      | Keymap.Left | Keymap.Right -> clamp_index n m.nav.sidebar_cursor
    in
    let inner_h = sidebar_inner_height m in
    let scroll =
      Model.sidebar_viewport_start ~inner_h ~scroll:m.nav.sidebar_scroll
        ~cursor:next_cursor
    in
    let m_moved =
      {
        m with
        nav =
          {
            m.nav with
            sidebar_focused = true;
            filter_focused = false;
            sidebar_cursor = next_cursor;
            sidebar_scroll = scroll;
          };
        drafts = Drafts.set_focus false m.drafts;
      }
    in
    (m_moved, [])

let move_delta = function
  | Keymap.Up -> -1
  | Keymap.Down -> 1
  | Keymap.Page_up -> -10
  | Keymap.Page_down -> 10
  | Keymap.Home -> -100000
  | Keymap.End -> 100000
  | Keymap.Left | Keymap.Right -> 0

let scroll_delta = function
  | Keymap.Up -> -1
  | Keymap.Down -> 1
  | Keymap.Page_up -> -10
  | Keymap.Page_down -> 10
  | Keymap.Home -> -100000
  | Keymap.End -> 100000
  | Keymap.Left | Keymap.Right -> 0

let json_card_max_scroll ~bp ~max_depth (json_card_rect : Rect.t)
    (json : Yojson.Safe.t) =
  let inner = ui_card_inner json_card_rect in
  if Rect.is_empty inner then 0
  else
    let content = ops_pad_content ~bp inner in
    if Rect.is_empty content then 0
    else
      let lines =
        Masc_tui_ui.Json_tree.flatten ~max_depth ~redact_secrets:true json
      in
      max 0 (List.length lines - content.h)

let help_max_scroll (m : Model.t) =
  let modal_w = min (max 0 (m.viewport.cols - 4)) 128 in
  let modal_h = min (max 0 (m.viewport.rows - 4)) 28 in
  let inner_w = if modal_w >= 2 && modal_h >= 2 then modal_w - 2 else 0 in
  let inner_h = if modal_w >= 2 && modal_h >= 2 then modal_h - 2 else 0 in
  if inner_w <= 0 || inner_h <= 0 then 0
  else
    let pad_x = if inner_w >= 72 then 2 else 1 in
    let content_w = max 0 (inner_w - (2 * pad_x)) in
    let tui_lbl = Model.tui_build_label m in
    let server_lbl = Model.server_build_label m in
    let has_build_bar =
      ((not (String.equal tui_lbl "")) || Option.is_some server_lbl)
      && inner_h >= 4
    in
    let header_h =
      if not has_build_bar then 0 else if inner_h >= 6 then 2 else 1
    in
    let content_h = max 1 (inner_h - header_h) in
    let compact_count (grp : Keymap.help_group) =
      1 + List.length grp.entries + 1
    in
    let groups =
      Keymap.compact_help_entries ~scope_chain:Keymap.all_scopes ~lang:m.lang
    in
    let is_left_cat = function
      | Keymap.Cat_navigation | Keymap.Cat_actions -> true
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
    match resolve_target_keeper m with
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
        queue_intro_rows m ~keeper + running_rows + 1 + server_rows
        + (if txs = [] then 0 else 1 + local_rows)
        + draft_rows + (if others > 0 then 1 else 0)
    | Nav.Drawer_schedules -> List.length (Work_store.schedules_list m.work)
    | Nav.Drawer_context ->
        let keeper_opt = Fleet_store.find_keeper ~name:keeper m.fleet in
        let ctx_st =
          Keeper_context_store.get_keeper ~keeper m.keeper_context
        in
        let eff_row =
          match Observed.to_option m.runtime.efficiency with
          | None -> None
          | Some eff ->
              List.find_opt
                (fun (r : Wire_runtime.keeper_efficiency_row) ->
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
        (match Fleet_store.turn_records_for ~keeper m.fleet with
        | Observed.Value { data; _ } ->
            let measured =
              List.filter_map Wire_fleet.turn_record_context_fill data.rows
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
        | Knowledge_store.Kmem_diff_flow ->
            let footer_h = if body_h >= 7 then 2 else 0 in
            let inner_h = max 0 (body_h - footer_h) in
            let hdr_rows =
              match
                Observed.to_option
                  (Knowledge_store.memory_diff_for ~keeper:(Some name)
                     ~window:m.knowledge.memory_diff_window m.knowledge)
              with
              | Some
                  {
                    retrieval_heat = heat;
                    body = Wire_knowledge.Keeper_diff _;
                    _;
                  } ->
                  let has_os =
                    Option.is_some
                      (Observed.to_option
                         (Knowledge_store.memory_os_internals_for ~keeper:name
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
              | Some { body = Wire_knowledge.World_diff _; _ } | None -> 0
            in
            let vis_h = max 1 (inner_h - hdr_rows) in
            let total =
              Knowledge_store.keeper_memory_diff_line_count ~name m.knowledge
            in
            max 0 (total - vis_h)
        | Knowledge_store.Kmem_health
        | Knowledge_store.Kmem_facts_tree
        | Knowledge_store.Kmem_journal ->
            let pad_x =
              if content_w < 20 then 0
              else if content_w < 44 then 1
              else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total =
              List.length
                (keeper_memory_subview_lines ~width:inner_w ~name m.knowledge)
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
              else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
            in
            let inner_w = max 1 (content_w - (2 * pad_x)) in
            let total = List.length (keeper_logs_lines ~width:inner_w ~name ks) in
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
          else Masc_tui_ui.Layout.card_pad_x (ui_bp m)
        in
        let inner_w = max 1 (content_w - (2 * pad_x)) in
        let total =
          List.length (keeper_identity_lines ~width:inner_w ~name m)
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
               (fun (tk : Wire_work.task) ->
                 match tk.status with
                 | Wire_work.Claimed { assignee; _ }
                 | Wire_work.InProgress { assignee; _ }
                 | Wire_work.AwaitingVerification { assignee; _ }
                 | Wire_work.Done { assignee; _ } ->
                     String.equal assignee name
                 | Wire_work.Cancelled { cancelled_by; _ } ->
                     String.equal cancelled_by name
                 | Wire_work.Todo -> false)
               (Work_store.tasks m.work))
        in
        let n_scheds =
          List.length
            (Keeper_cadence.keeper_schedules ~name (Work_store.schedules_list m.work))
        in
        let n_posts =
          List.length
            (List.filter
               (fun (p : Wire_knowledge.board_post) -> String.equal p.author name)
               (Knowledge_store.filtered_posts m.knowledge))
        in
        (* Fixed rows besides the cadence block: three section hairlines
           (tasks, schedules, posts) and three blank spacers separating them. *)
        let total_rows =
          Keeper_cadence.block_rows (Fleet_store.turn_pulse m.fleet name)
          + 6
          + max 1 n_tasks + max 1 n_scheds + max 1 n_posts
        in
        max 0 (total_rows - max 1 left_h)
    | Nav.Keeper_chat
    | Nav.Keeper_config ->
        0


let identity_rows (m : Model.t) ~name =
  List.map identity_row_of_entry (keeper_identity_entries m ~name)

(* Keeps a Keeper's identity selection on what it named after its rows
   change. A selected account's row that went leaves the selection on its
   service's row, and that is stored, so the account's row coming back does
   not take the highlight unasked. A row whose service went stays named and
   selects nothing, so no key acts on a row the operator did not pick. The
   scroll moves as far as the selection did, as it does on a key. *)
let settle_identity_selection ~(before : Model.t) (m : Model.t) ~name =
  match (Keeper_context_store.get_keeper ~keeper:name m.keeper_context).identity_selected with
  | None -> m
  | Some row ->
      let rows = identity_rows m ~name in
      let on_tab r = Option.is_some (Keeper_context_store.identity_row_index ~rows (Some r)) in
      let kept =
        match row with
        | _ when on_tab row -> row
        | Keeper_context_store.Identity_row_account { provider; _ }
          when on_tab (Keeper_context_store.Identity_row_service provider) ->
            Keeper_context_store.Identity_row_service provider
        | Keeper_context_store.Identity_row_account _
        | Keeper_context_store.Identity_row_service _
        | Keeper_context_store.Identity_row_github ->
            row
      in
      let moved =
        match
          ( Keeper_context_store.identity_row_index ~rows:(identity_rows before ~name) (Some row),
            Keeper_context_store.identity_row_index ~rows (Some kept) )
        with
        | Some was, Some now -> now - was
        | Some _, None | None, (Some _ | None) -> 0
      in
      let max_scroll =
        keeper_tab_max_scroll ~embedded:(not (Model.is_zoomed_active m)) m ~name
          ~tab:Nav.Keeper_identity
      in
      let keeper_context =
        Keeper_context_store.select_identity_row ~keeper:name kept m.keeper_context
      in
      let keeper_context =
        if moved = 0 then keeper_context
        else
          Keeper_context_store.move_identity_scroll ~keeper:name ~max_scroll ~delta:moved
            keeper_context
      in
      { m with keeper_context }

let memory_reading_max_scroll (m : Model.t) =
  match m.knowledge.memory_reading with
  | None -> 0
  | Some entry ->
      let bp = ui_bp m in
      let br = ui_body_rect m in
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
                let body_after_bar =
                  match
                    Masc_tui_ui.Layout.split_v br
                      [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
                  with
                  | [ _; b ] -> b
                  | _ -> br
                in
                let right_rect =
                  if Model.is_zoomed_active m then body_after_bar
                  else
                    let left_ratio =
                      Model.effective_split_ratio_for_width
                        ~total_w:body_after_bar.w ~base:0.48 m
                    in
                    snd
                      (Masc_tui_ui.Layout.adaptive_split_2
                         ~stack_on_compact:true ~left_ratio ~top_ratio:0.48
                         bp body_after_bar)
                in
                let content =
                  right_rect |> ui_card_inner |> ui_pad_content ~bp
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
            (Knowledge_store.project_memory_reading_lines ~width:rect_w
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
          match Knowledge_store.memory_diagram_rendered d with
          | Some (Knowledge_store.Diagram_text { lines; _ }) ->
              List.length lines
          | Some (Knowledge_store.Diagram_pele_png { fallback_lines; _ }) ->
              if Memory_diagram.can_render_png_in_rect ~content_rect d then 0
              else List.length fallback_lines
          | None -> 0
        in
        max 0 (total - body_rect.h)
  | (Some _ | None), (Some _ | None) -> 0

let dive_max_scroll (m : Model.t) active =
  let bp = ui_bp m in
  let br = ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  match active with
  | Nav.Tool_inspector tool_name ->
      let top_h = Model.tool_inspector_top_height ~body_h:br.h in
      let meta_rect =
        match
          Masc_tui_ui.Layout.split_v_bp bp br
            [ Masc_tui_ui.Layout.Fixed top_h; Masc_tui_ui.Layout.Flex 1 ]
        with
        | a :: _ -> a
        | [] -> br
      in
      let mc = ui_card_inner meta_rect |> ui_pad_content ~bp in
      if Rect.is_empty mc then 0
      else
        let lines = tool_inspector_lines ~width:mc.w ~theme m ~tool_name in
        max 0 (List.length lines - max 1 mc.h)
  | Nav.Skill_inspector ref_s ->
      let content = ui_card_inner br |> ui_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let lines = skill_inspector_lines ~width:content.w m ~reference:ref_s in
        max 0 (List.length lines - max 1 content.h)
  | Nav.Exact_run_inspector run_id ->
      let content = ui_card_inner br |> ui_pad_content ~bp in
      if Rect.is_empty content then 0
      else
        let lines = exact_run_inspector_lines ~width:content.w m ~run_id in
        max 0 (List.length lines - max 1 content.h)
  | Nav.File_inspector peek -> (
      let content = ui_card_inner br |> ui_pad_content ~bp in
      match
        Infra_store.file_peek_content ~keeper:peek.keeper ~path:peek.path m.infra
      with
      | Some c ->
          if Model.equal_fold_mode m.nav.inspector_fold Model.Fold_expanded
             && Masc_tui_ui.File_peek_mode.can_wrap_source
                  (Masc_tui_ui.File_peek_mode.classify ~line:peek.line
                     ~path:peek.path ~content:c.content)
          then
            let rows = file_peek_display_lines ~width:content.w ~wrapped:true c.content in
            max 0 (List.length rows - max 1 (content.h - 1))
          else
            (* One header row above the peek body; measure rendered rows for the active mode. *)
            Masc_tui_ui.File_peek_mode.max_scroll ~theme ~width:content.w
              ~height:(max 0 (content.h - 1))
              ~path:peek.path ~line:peek.line ~content:c.content
      (* Nothing to measure until the body arrives. Bounding by the current
         offset keeps the target line [o] chose. *)
      | None -> m.nav.inspector_scroll_offset)
  | Nav.Verification_inspector req_id -> (
      match
        List.find_opt
          (fun (v : Wire_work.verification_request) ->
            String.equal v.request_id req_id)
          (Work_store.verifications_list m.work)
      with
      | None -> 0
      | Some v ->
          let main_card_rect, json_card_rect =
            split_dive_with_json_store ~bp ~model:m
              ~show_raw_json:m.infra.show_raw_json br
          in
          let main_max =
            let inner = ui_card_inner main_card_rect in
            let notices = Work_store.verification_notice_rows ~max_rows:(Int.min 3 inner.h) m.work in
            let inner = { inner with y = inner.y + notices; h = inner.h - notices } in
            if Rect.is_empty inner then 0
            else
              let content = ops_pad_content ~bp inner in
              let y = ref inner.y in
              let bot = Rect.bottom inner in
              let has_header_band = inner.h >= 8 in
              if has_header_band then y := !y + 2;
              let action_h = if bot - !y >= 6 then 1 else 0 in
              let body_bot = bot - action_h in
              let kv_rows =
                (if not has_header_band then 1 else 0)
                + (if Option.is_some v.review_observation then 1 else 0)
                + 1
              in
              y := min body_bot (!y + kv_rows);
              let rest =
                Rect.make ~x:content.x ~y:!y ~w:content.w
                  ~h:(max 0 (body_bot - !y))
              in
              let tab_lines = verification_dive_tab_lines ~width:content.w m v in
              let tab_max = max 0 (List.length tab_lines - max 1 rest.h) in
              match m.work.verification_dive_tab with
              | Work_store.Verif_tab_summary
              | Work_store.Verif_tab_specs
              | Work_store.Verif_tab_tlc ->
                  tab_max
              | Work_store.Verif_tab_evidence ->
                  let split_gap = if rest.h >= 10 then 1 else 0 in
                  let chk_r, diff_r =
                    match
                      Masc_tui_ui.Layout.split_v ~gap:split_gap rest
                        [ Masc_tui_ui.Layout.Ratio 0.56; Masc_tui_ui.Layout.Flex 1 ]
                    with
                    | [ a; b ] -> (a, b)
                    | _ -> (rest, Rect.empty)
                  in
                  let ev_max =
                    if Rect.is_empty chk_r then 0
                    else
                      let ev_h = max 1 (chk_r.h - 1) in
                      max 0 (List.length tab_lines - ev_h)
                  in
                  let diff_max =
                    if Rect.is_empty diff_r then 0
                    else
                      let dr_h = max 0 (diff_r.h - 1) in
                      if dr_h <= 0 then 0
                      else max 0 (Work_dive_content.rejection_diff_row_count ~lang:m.lang v - dr_h)
                  in
                  max ev_max diff_max
          in
          let json_max =
            if Rect.is_empty json_card_rect then 0
            else
              json_card_max_scroll ~bp ~max_depth:4 json_card_rect
                (Work_dive_content.json_of_verification_store v)
          in
          max main_max json_max)

let move_keeper_config_selection ~embedded ~name ~delta (m : Model.t) =
  let _, content_h =
    Chat_transcript.keeper_content_rect_size ~embedded ~model:m
  in
  let viewport_rows = max 1 (content_h - 4) in
  let fallback_count =
    if Option.is_some (Fleet_store.find_keeper ~name m.fleet) then 5 else 0
  in
  let config =
    Config_store.move_keeper_selection ~viewport_rows ~lang:m.lang
      ~fallback_count ~delta m.config
  in
  ({ m with nav = { m.nav with keeper_detail_scroll_offset = 0 }; config }, [])

let apply_move (m : Model.t) dir =
  let allow_in_filter =
    match dir with
    | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Left | Keymap.Right | Keymap.Home | Keymap.End -> false
  in
  let is_page_scroll =
    match dir with
    | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
    | Keymap.Home | Keymap.End ->
        false
  in
  if m.nav.filter_focused && not allow_in_filter then (m, [])
  else if Option.is_none m.nav.overlay && Drafts.is_focused m.drafts then
    if not is_page_scroll then
      let drafts =
        match dir with
        | Keymap.Left -> Drafts.move_cursor `Left m.drafts
        | Keymap.Right -> Drafts.move_cursor `Right m.drafts
        | Keymap.Home -> Drafts.move_cursor `Home m.drafts
        | Keymap.End -> Drafts.move_cursor `End m.drafts
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down ->
            m.drafts
      in
      ({ m with drafts }, [])
    else
      let chat_delta = -(move_delta dir) in
      match Model.active_inspector m with
      | None
        when Nav.equal_workspace m.nav.workspace Nav.Keepers
             && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
             && (Model.focusable_pane_count m >= 2
                || (Model.is_zoomed_active m)) -> (
          let embedded = not (Model.is_zoomed_active m) in
          match Model.selected_keeper_name m with
          | Some name ->
              let max_scroll =
                Chat_transcript.max_scroll_for_model_in ~embedded ~model:m
                  ~keeper:name
              in
              ( {
                  m with
                  fleet =
                    Fleet_store.move_chat_scroll ~max_scroll ~delta:chat_delta
                      m.fleet;
                }
              , [] )
          | None -> (m, []))
      | Some _
      | None ->
          (m, [])
  else
    let viewport_rows = estimated_viewport_rows m in
    match m.nav.overlay with
    | Some Nav.Palette ->
        let delta = move_delta dir in
        let len = palette_len m in
        let selected = clamp_index len (m.palette.selected + delta) in
        let list_h =
          let modal_h = min (max 0 (m.viewport.rows - 4)) 22 in
          let inner_h = max 0 (modal_h - 2) in
          max 1 (inner_h - 3)
        in
        let palette_scroll_offset, _ =
          Masc_tui_ui.Table.compute_viewport ~total_rows:(max 1 len)
            ~viewport_rows:list_h ~scroll:m.nav.palette_scroll_offset
            ~selected:(Some selected)
        in
        ( {
            m with
            palette = { m.palette with selected };
            nav = { m.nav with palette_scroll_offset };
          }
        , [] )
    | Some (Nav.Settings _) ->
        let two_pane = Config_store.is_two_pane_width ~cols:m.viewport.cols in
        let cfg0 =
          if not two_pane then
            Config_store.set_pane Config_store.Pane_inspector m.config
          else m.config
        in
        let config =
          match dir with
          | Keymap.Left ->
              if
                two_pane
                && Config_store.equal_settings_pane cfg0.settings_pane
                     Config_store.Pane_tree
              then Config_store.collapse_or_leave cfg0
              else cfg0
          | Keymap.Right ->
              if
                two_pane
                && Config_store.equal_settings_pane cfg0.settings_pane
                     Config_store.Pane_tree
              then Config_store.expand_or_enter cfg0
              else cfg0
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End ->
              let delta = move_delta dir in
              Config_store.move_selection ~viewport_rows ~delta cfg0
        in
        let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
        ({ m with nav; config }, [])
    | Some Nav.Incidents ->
        if m.incidents.zoomed then
          let max_scroll = incidents_detail_max_scroll m in
          ( {
              m with
              incidents =
                Incidents.move_detail_scroll ~max_scroll
                  ~delta:(scroll_delta dir) m.incidents;
            }
          , [] )
        else
          let delta = move_delta dir in
          ( {
              m with
              incidents =
                Incidents.move_selection ~viewport_rows ~delta m.incidents;
            }
          , [] )
    | Some (Nav.Inline_action _) -> (
        match m.inline_modal with
        | None -> (m, [])
        | Some modal ->
            let editable =
              (not modal.submitting)
              &&
              match modal.kind, m.drafts.btw with
              | Nav.Btw_query, Drafts.Btw_idle -> true
              | ( Nav.Btw_query
                , ( Drafts.Btw_sending _
                  | Drafts.Btw_streaming _
                  | Drafts.Btw_answered _
                  | Drafts.Btw_failed _ ) ) ->
                  false
              | ( ( Nav.Gate_reject _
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
                , _ ) ->
                  true
            in
            if not editable then
              match modal.kind with
              | Nav.Btw_query ->
                  let delta = scroll_delta dir in
                  let max_scroll = btw_max_scroll m in
                  let btw_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.btw_scroll_offset + delta)
                  in
                  ({ m with nav = { m.nav with btw_scroll_offset } }, [])
              | Nav.Gate_reject _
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
              | Nav.Setup_login_input_form _ ->
                  (m, [])
            else
              let next_modal =
                match dir with
                | Keymap.Up -> Model.modal_cycle_field ~delta:(-1) modal
                | Keymap.Down -> Model.modal_cycle_field ~delta:1 modal
                | Keymap.Left
                | Keymap.Right
                | Keymap.Home
                | Keymap.End
                | Keymap.Page_up
                | Keymap.Page_down ->
                    modal
              in
              let modal_edit_cursor =
                match dir with
                | Keymap.Up | Keymap.Down ->
                    String.length (Model.modal_active_field_value next_modal)
                | Keymap.Left
                | Keymap.Right
                | Keymap.Home
                | Keymap.End
                | Keymap.Page_up
                | Keymap.Page_down ->
                    m.nav.modal_edit_cursor
              in
              ( {
                  m with
                  inline_modal = Some next_modal;
                  nav = { m.nav with modal_edit_cursor };
                }
              , [] ))
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | None -> (m, [])
        | Some modal ->
            let next_modal =
              if modal.editing_free_text then
                match dir with
                | Keymap.Left -> Model.ask_modal_move_free_text_cursor `Left modal
                | Keymap.Right ->
                    Model.ask_modal_move_free_text_cursor `Right modal
                | Keymap.Home -> Model.ask_modal_move_free_text_cursor `Home modal
                | Keymap.End -> Model.ask_modal_move_free_text_cursor `End modal
                | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down ->
                    modal
              else
                match dir with
                | Keymap.Up -> Model.ask_modal_move_cursor ~delta:(-1) modal
                | Keymap.Down -> Model.ask_modal_move_cursor ~delta:1 modal
                | Keymap.Page_up -> Model.ask_modal_move_cursor ~delta:(-5) modal
                | Keymap.Page_down -> Model.ask_modal_move_cursor ~delta:5 modal
                | Keymap.Home -> Model.ask_modal_set_cursor 0 modal
                | Keymap.End -> Model.ask_modal_set_cursor 100000 modal
                | Keymap.Left | Keymap.Right -> modal
            in
            ({ m with ask_modal = Some next_modal }, []))
    | Some (Nav.Queue_context tab) -> (
        match dir with
        | Keymap.Left | Keymap.Right -> (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End ->
            let delta = scroll_delta dir in
            let max_scroll = queue_context_max_scroll m tab in
            let queue_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (m.nav.queue_scroll_offset + delta)
            in
            ({ m with nav = { m.nav with queue_scroll_offset } }, []))
    | Some Nav.Account ->
        let delta = move_delta dir in
        ( {
            m with
            account = Operator_accounts.move ~delta m;
          }
        , [] )
    | Some Nav.Help ->
        let delta = scroll_delta dir in
        let max_scroll = help_max_scroll m in
        let help_scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll
            (m.nav.help_scroll_offset + delta)
        in
        ({ m with nav = { m.nav with help_scroll_offset } }, [])
    | Some (Nav.System_gate Nav.Media_viewer) -> (
        match dir with
        | Keymap.Left | Keymap.Right -> (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End ->
            let delta = scroll_delta dir in
            let max_scroll =
              let w = min (max 0 (m.viewport.cols - 4)) 78 in
              let h = min (max 0 (m.viewport.rows - 2)) 15 in
              if w < 2 || h < 2 then 0
              else
                let inner_w = max 0 (w - 2) in
                let inner_h = max 0 (h - 2) in
                let pad_x = if inner_w >= 48 then 2 else 1 in
                let content_w = max 1 (inner_w - (2 * pad_x)) in
                let content_h = inner_h in
                let body_h = max 0 (content_h - 3) in
                if body_h <= 0 then 0
                else
                  let total_lines =
                    match Model.focused_artifact m with
                    | None -> 0
                    | Some art -> (
                        let detail_opt =
                          Knowledge_store.artifact_detail_for_entry art
                            m.knowledge
                        in
                        let raw_body =
                          match detail_opt with
                          | Some d -> d.content
                          | None -> ""
                        in
                        if String.equal (String.trim raw_body) "" then 0
                        else
                          let theme = Theme.of_preset m.theme_preset in
                          match
                            ( m.knowledge.artifact_view_mode
                            , Wire_knowledge.artifact_format_of_entry art )
                          with
                          | `Document, `Html ->
                              List.length
                                (Masc_tui_ui.Html_doc.render_lines ~theme
                                   ~width:content_w ~lang:m.lang raw_body)
                          | `Document, `Markdown ->
                              let is_json = Knowledge_store.is_json_artifact art in
                              if is_json then
                                let pretty =
                                  match Yojson.Safe.from_string raw_body with
                                  | j -> Yojson.Safe.pretty_to_string j
                                  | exception Yojson.Json_error _ -> raw_body
                                in
                                List.length (String.split_on_char '\n' pretty)
                              else
                                List.length
                                  (Masc_tui_ui.Markdown.render_lines ~theme
                                     ~width:content_w raw_body)
                          | `Raw_source, (`Html | `Markdown) ->
                              List.length (String.split_on_char '\n' raw_body))
                  in
                  max 0 (total_lines - body_h)
            in
            let detail_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll
                (m.knowledge.detail_scroll_offset + delta)
            in
            ( { m with knowledge = { m.knowledge with detail_scroll_offset } }
            , [] ))
    | Some
        (Nav.System_gate
          (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport)) ->
        (m, [])
    | None ->
        if Model.sidebar_has_focus m then
          match dir with
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End ->
              move_sidebar m dir
          | Keymap.Right -> (
              match Nav.menu_item_of_index m.nav.sidebar_cursor with
              | Some it
                when (not (Nav.is_overlay_menu_target it.target))
                     && not
                          (Nav.equal_menu_target it.target
                             (Model.active_menu_target m)) ->
                  activate_sidebar_cursor m
              | Some it ->
                  let base = exit_sidebar_focus m in
                  let target_pane =
                    match it.target with
                    | Nav.Menu_keeper_tab _
                      when Option.is_none (Model.active_inspector base)
                           && (not base.nav.zoomed)
                           && Model.focusable_pane_count base >= 2 ->
                        if base.nav.pane_index >= 1 then base.nav.pane_index
                        else 0
                    | Nav.Menu_keeper_tab _
                    | Nav.Menu_pulse
                    | Nav.Menu_work _
                    | Nav.Menu_knowledge _
                    | Nav.Menu_keepers
                    | Nav.Menu_runtime _
                    | Nav.Menu_infra _
                    | Nav.Menu_account
                    | Nav.Menu_settings
                    | Nav.Menu_incidents
                    | Nav.Menu_queue_context
                    | Nav.Menu_help ->
                        0
                  in
                  ( clamp_for_pane
                      { base with nav = { base.nav with pane_index = target_pane } }
                  , [] )
              | None ->
                  let base = exit_sidebar_focus m in
                  ( clamp_for_pane
                      { base with nav = { base.nav with pane_index = 0 } }
                  , [] ))
          | Keymap.Left -> (m, [])
        else (
        let step_spatial_pane next_pane =
          let next =
            clamp_for_pane
              { m with nav = { m.nav with pane_index = next_pane } }
            |> sync_config_for_keeper_view
          in
          let cmds =
            if
              not
                (Config_store.equal_config_target m.config.target
                   next.config.target)
            then View_fetches.fetches_for_current_view next
            else []
          in
          (next, cmds)
        in
        match dir with
        | Keymap.Left ->
            if m.nav.pane_index > 0 then
              step_spatial_pane (m.nav.pane_index - 1)
            else if Model.sidebar_visible m then (enter_sidebar_focus m, [])
            else (m, [])
        | Keymap.Right ->
            let n = Model.focusable_pane_count m in
            if m.nav.pane_index + 1 < n then
              step_spatial_pane (m.nav.pane_index + 1)
            else (m, [])
        | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
        | Keymap.Home | Keymap.End -> (
            let move_keeper_context ~embedded ~name =
              let ks =
                Keeper_context_store.get_keeper ~keeper:name m.keeper_context
              in
              let cw, raw_ch =
                Chat_transcript.keeper_content_rect_size ~embedded ~model:m
              in
              let trace_hdr_h =
                if raw_ch >= 6 then 2 else if raw_ch >= 2 then 1 else 0
              in
              let ch = max 1 (raw_ch - trace_hdr_h) in
              let hdr_h = 2 + if ch >= 6 then 1 else 0 in
              let body_h = max 1 (ch - hdr_h) in
              let pad_x = Model.card_pad_x m ~width:cw in
              let inner_w = max 1 (cw - (2 * pad_x)) in
              let theme = Theme.of_preset m.theme_preset in
              let keeper_context =
                match ks.subtab with
                | Keeper_context_store.Ctx_exact_input ->
                    let scroll_part =
                      (if embedded then m.nav.pane_index = 2
                       else m.nav.pane_index = 1)
                      ||
                      match dir with
                      | Keymap.Page_up | Keymap.Page_down -> true
                      | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                      | Keymap.Home | Keymap.End ->
                          false
                    in
                    if scroll_part then
                      let max_scroll =
                        match
                          Keeper_context_store.part_content_for_selected ks
                        with
                        | None -> 0
                        | Some pc ->
                            let cache_rows =
                              match
                                Keeper_context_store.cache_outcome_for_selected_turn
                                  ks
                              with
                              | Some _ when body_h > 2 -> 4
                              | Some _ | None -> 0
                            in
                            let parts_h = max 1 (body_h - cache_rows) in
                            let parts_r =
                              Rect.make ~x:0 ~y:0 ~w:inner_w ~h:parts_h
                            in
                            let right_r =
                              if parts_r.w >= 72 then
                                match
                                  Masc_tui_ui.Layout.split_h ~gap:2 parts_r
                                    [
                                      Masc_tui_ui.Layout.Ratio 0.44;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; r ] -> r
                                | _ -> parts_r
                              else
                                match
                                  Masc_tui_ui.Layout.split_v ~gap:1 parts_r
                                    [
                                      Masc_tui_ui.Layout.Ratio 0.48;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; b ] -> b
                                | _ -> parts_r
                            in
                            let text_h = max 1 (right_r.h - 1) in
                            markdown_max_scroll ~theme ~width:(max 1 right_r.w)
                              ~height:text_h pc.text
                      in
                      Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                        ~delta:(scroll_delta dir) m.keeper_context
                    else
                      Keeper_context_store.move_part_selection ~keeper:name
                        ~delta:(move_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_prompt_blocks ->
                    let scroll_text =
                      (if embedded then m.nav.pane_index = 2
                       else m.nav.pane_index = 1)
                      ||
                      match dir with
                      | Keymap.Page_up | Keymap.Page_down -> true
                      | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                      | Keymap.Home | Keymap.End ->
                          false
                    in
                    if scroll_text then
                      let layout =
                        Keeper_context_store.prompt_blocks_layout
                          (Rect.make ~x:0 ~y:0 ~w:inner_w ~h:body_h)
                      in
                      let pane = layout.Keeper_context_store.pb_text in
                      let body_pane_h = max 1 (pane.h - 1) in
                      let max_scroll =
                        match ks.prompt_blocks_mode with
                        | Keeper_context_store.Prompt_mode_block_text -> (
                            match
                              ( Keeper_context_store.selected_turn_entry ks,
                                Keeper_context_store.selected_prompt_block ks,
                                Keeper_context_store.prompt_capture_for_selected_turn
                                  ks )
                            with
                            | Some entry, Some block, Some capture -> (
                                let block_text =
                                  Keeper_context_store.block_text_in_capture
                                    capture entry.record block
                                in
                                match block_text with
                                | Keeper_context_store.Block_text text
                                | Keeper_context_store.Block_text_rewritten text
                                  ->
                                    let text_r =
                                      Keeper_context_store.prompt_block_text_rect
                                        pane block_text
                                    in
                                    markdown_max_scroll ~theme
                                      ~width:(max 1 text_r.w)
                                      ~height:(max 1 text_r.h) text
                                | Keeper_context_store.Block_text_differs
                                | Keeper_context_store.Block_text_not_captured
                                  ->
                                    0)
                            | Some _, Some _, None
                            | Some _, None, _
                            | None, _, _ ->
                                0)
                        | Keeper_context_store.Prompt_mode_block_diff -> (
                            match
                              Keeper_context_store.prompt_diff_for_selected_turn
                                ks
                            with
                            | None -> 0
                            | Some diff ->
                                let selected_block =
                                  Option.map
                                    (fun (b : Turn_record.prompt_block) ->
                                      b.block)
                                    (Keeper_context_store.selected_prompt_block
                                       ks)
                                in
                                let rows =
                                  Chat_transcript.prompt_diff_rows ~width:pane.w
                                    ~lang:m.lang ~selected_block diff
                                in
                                max 0 (List.length rows - body_pane_h))
                        | Keeper_context_store.Prompt_mode_system_prompt -> (
                            match
                              Keeper_context_store.prompt_capture_for_selected_turn
                                ks
                            with
                            | Some { pc_system_prompt = Some text; _ } ->
                                markdown_max_scroll ~theme
                                  ~width:(max 1 pane.w) ~height:body_pane_h text
                            | Some { pc_system_prompt = None; _ } | None -> 0)
                        | Keeper_context_store.Prompt_mode_assembled -> (
                            match
                              Keeper_context_store.prompt_capture_for_selected_turn
                                ks
                            with
                            | Some { pc_assembled = Some text; _ } ->
                                markdown_max_scroll ~theme
                                  ~width:(max 1 pane.w) ~height:body_pane_h text
                            | Some { pc_assembled = None; _ } | None -> 0)
                      in
                      Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                        ~delta:(scroll_delta dir) m.keeper_context
                    else
                      Keeper_context_store.move_block_selection ~keeper:name
                        ~delta:(move_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_composition ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let used = ref 0 in
                          if body_h > 1 then
                            used := !used + if body_h >= 14 then 2 else 1;
                          if !used < body_h then incr used;
                          (match Observed.to_option ks.turn_records with
                          | Some page
                            when List.length page.entries >= 2 && !used < body_h
                            ->
                              incr used
                          | Some _ | None -> ());
                          if Option.is_some r.model_input_window && !used < body_h
                          then incr used;
                          let has_comp =
                            match r.input_components with
                            | Some cs ->
                                List.exists
                                  (fun (c : Turn_record.input_component) ->
                                    c.bytes > 0)
                                  cs
                            | None ->
                                List.exists
                                  (fun (b : Turn_record.prompt_block) ->
                                    b.bytes > 0)
                                  r.blocks
                          in
                          if has_comp && !used + 1 < body_h then
                            used := !used + 2;
                          (match entry.diff_vs_prev with
                          | Some d
                            when (d.added <> [] || d.removed <> []
                                 || d.changed <> [])
                                 && !used < body_h ->
                              incr used
                          | Some _ | None -> ());
                          if !used + 1 < body_h then incr used;
                          let avail = max 1 (body_h - !used) in
                          let forecast_rows =
                            match ks.next_request with
                            | Observed.Value { data = fc; _ } ->
                                1 + List.length fc.candidates
                            | Observed.Loading _
                            | Observed.Absent
                            | Observed.Unreported
                            | Observed.Failed _ ->
                                1
                          in
                          max 0 (forecast_rows - avail)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_flow ->
                    let max_scroll =
                      max 0
                        (Keeper_context_store.flow_estimated_rows ks
                        - max 1 body_h)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_input_map ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let n_rows =
                            match r.input_components with
                            | Some cs when cs <> [] -> List.length cs
                            | Some _ | None -> List.length r.blocks
                          in
                          let vis = max 1 (body_h - 2) in
                          max 0 (n_rows - vis)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
                | Keeper_context_store.Ctx_response ->
                    let max_scroll =
                      match Keeper_context_store.selected_turn_entry ks with
                      | None -> 0
                      | Some entry ->
                          let r = entry.record in
                          let wrap_w = max 12 (inner_w - 4) in
                          let tr_rows =
                            match
                              Keeper_context_store.transcript_for_selected_turn
                                ks
                            with
                            | Some tr when tr.found ->
                                let sum_lines xs =
                                  if xs = [] then 0
                                  else
                                    1
                                    + List.fold_left
                                        (fun acc
                                             (l :
                                               Wire_keeper_context.transcript_line) ->
                                          acc
                                          + List.length
                                              (Chat_transcript.wrap_plain_lines
                                                 ~width:wrap_w l.content))
                                        0 xs
                                in
                                sum_lines tr.user + sum_lines tr.assistant
                            | Some _ -> 1
                            | None -> (
                                match ks.turn_transcript with
                                | Observed.Loading _ | Observed.Failed _ -> 1
                                | Observed.Value _
                                | Observed.Absent
                                | Observed.Unreported ->
                                    0)
                          in
                          let ev_rows =
                            if r.execution_ids = [] then 0
                            else if ks.call_evidence_auth_denied then 2
                            else
                              let ev_tbl :
                                  ( string
                                  , Wire_keeper_context.tool_call_entry )
                                  Hashtbl.t =
                                Hashtbl.create 16
                              in
                              (match
                                 Keeper_context_store.call_evidence_for_selected_turn
                                   ks
                               with
                              | Some calls ->
                                  List.iter
                                    (fun (c :
                                           Wire_keeper_context.tool_call_entry) ->
                                      match c.execution_id with
                                      | Some eid -> Hashtbl.replace ev_tbl eid c
                                      | None -> ())
                                    calls
                              | None -> ());
                              1
                              + List.fold_left
                                  (fun acc eid_val ->
                                    let eid = Ids.Execution_id.to_string eid_val in
                                    match Hashtbl.find_opt ev_tbl eid with
                                    | Some c
                                      when not
                                             (String.equal (String.trim c.output)
                                                "") ->
                                        acc + 2
                                    | Some _ | None -> acc + 1)
                                  0 r.execution_ids
                          in
                          let total = 1 + tr_rows + ev_rows in
                          max 0 (total - body_h)
                    in
                    Keeper_context_store.move_scroll ~keeper:name ~max_scroll
                      ~delta:(scroll_delta dir) m.keeper_context
              in
              ({ m with keeper_context }, [])
            in
            let move_keeper_tool_calls ~embedded ~name =
              let ks =
                Keeper_context_store.get_keeper ~keeper:name m.keeper_context
              in
              let cw, raw_ch =
                Chat_transcript.keeper_content_rect_size ~embedded ~model:m
              in
              let trace_hdr_h =
                if raw_ch >= 6 then 2 else if raw_ch >= 2 then 1 else 0
              in
              let ch = max 1 (raw_ch - trace_hdr_h) in
              let hdr_h = 1 + if ch >= 6 then 1 else 0 in
              let body_r = Rect.make ~x:0 ~y:0 ~w:cw ~h:(max 1 (ch - hdr_h)) in
              let left_r, right_r =
                if body_r.w >= 76 then
                  match
                    Masc_tui_ui.Layout.split_h ~gap:2 body_r
                      [
                        Masc_tui_ui.Layout.Ratio 0.50;
                        Masc_tui_ui.Layout.Flex 1;
                      ]
                  with
                  | [ l; r ] -> (l, r)
                  | _ -> (body_r, Rect.empty)
                else
                  match
                    Masc_tui_ui.Layout.split_v ~gap:1 body_r
                      [
                        Masc_tui_ui.Layout.Ratio 0.46;
                        Masc_tui_ui.Layout.Flex 1;
                      ]
                  with
                  | [ t; b ] -> (t, b)
                  | _ -> (body_r, Rect.empty)
              in
              let scroll_detail =
                (if embedded then m.nav.pane_index = 2 else m.nav.pane_index = 1)
                ||
                match dir with
                | Keymap.Page_up | Keymap.Page_down -> true
                | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                | Keymap.Home | Keymap.End ->
                    false
              in
              let keeper_context =
                if scroll_detail then
                  let max_scroll =
                    match Keeper_context_store.selected_tool_call ks with
                    | None -> 0
                    | Some call ->
                        let lines =
                          Chat_transcript.flattened_tool_call_lines ks call
                        in
                        let header_rows =
                          if
                            Option.is_some call.execution_id
                            || Option.is_some call.original_bytes
                          then 3
                          else 2
                        in
                        let tree_h = max 1 (right_r.h - header_rows) in
                        max 0 (List.length lines - tree_h)
                  in
                  Keeper_context_store.move_call_detail_scroll ~keeper:name
                    ~max_scroll ~delta:(scroll_delta dir) m.keeper_context
                else
                  let list_vis = max 1 (left_r.h - 2) in
                  Keeper_context_store.move_call_selection ~keeper:name
                    ~viewport_rows:list_vis ~delta:(move_delta dir)
                    m.keeper_context
              in
              ({ m with keeper_context }, [])
            in
            match Model.active_inspector m with
            | Some (Nav.Verification_inspector _ as active) ->
                let sd = scroll_delta dir in
                if
                  Option.equal Int.equal (Model.dive_work_json_pane_index m)
                    (Some m.nav.pane_index)
                then
                  let max_scroll = dive_max_scroll m active in
                  let json_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.json_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with json_scroll_offset } }, [])
                else
                  let max_scroll = dive_max_scroll m active in
                  let inspector_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.inspector_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | Some (Nav.Tool_inspector tool_name as active) ->
                let sd = scroll_delta dir in
                if m.nav.pane_index = 1 then
                  let bp = ui_bp m in
                  let br = ui_body_rect m in
                  let top_h = Model.tool_inspector_top_height ~body_h:br.h in
                  let series_rect =
                    match
                      Masc_tui_ui.Layout.split_v_bp bp br
                        [
                          Masc_tui_ui.Layout.Fixed top_h;
                          Masc_tui_ui.Layout.Flex 1;
                        ]
                    with
                    | [ _; b ] -> b
                    | _ -> Rect.empty
                  in
                  let buckets_n =
                    match Observed.to_option m.runtime.tool_detail_series with
                    | Some (tn, s) when String.equal tn tool_name ->
                        List.length s.series.buckets
                    | Some _ | None -> 0
                  in
                  let max_scroll =
                    tool_series_buckets_max_scroll ~bp ~model:m
                      ~rect:series_rect ~buckets_n
                  in
                  let scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.runtime.scroll_offset + sd)
                  in
                  ({ m with runtime = { m.runtime with scroll_offset } }, [])
                else
                  let max_scroll = dive_max_scroll m active in
                  let inspector_scroll_offset =
                    Store_scroll.clamp_scroll ~max_scroll
                      (m.nav.inspector_scroll_offset + sd)
                  in
                  ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | Some
                ((Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) as active) ->
                let delta = scroll_delta dir in
                let max_scroll = dive_max_scroll m active in
                let inspector_scroll_offset =
                  Store_scroll.clamp_scroll ~max_scroll
                    (m.nav.inspector_scroll_offset + delta)
                in
                ({ m with nav = { m.nav with inspector_scroll_offset } }, [])
            | None -> (
                let delta = move_delta dir in
                let pane_index = m.nav.pane_index in
                match m.nav.workspace with
                | Nav.Pulse -> (
                    match Model.active_pulse_pane m with
                    | Model.Pulse_attention ->
                        let attention =
                          Attention.move_triage ~viewport_rows ~delta m.attention
                        in
                        ({ m with attention }, [])
                    | Model.Pulse_companies ->
                        let fleet =
                          Fleet_store.move_company_selection ~viewport_rows
                            ~delta m.fleet
                        in
                        let drafts =
                          match fleet.selected_keeper with
                          | Some name -> Drafts.set_active_keeper name m.drafts
                          | None -> m.drafts
                        in
                        ({ m with fleet; drafts }, [])
                    | Model.Pulse_goals ->
                        let work = Work_store.move_pulse_goal ~delta m.work in
                        ({ m with work }, [])
                    | Model.Pulse_world ->
                        let knowledge =
                          Knowledge_store.move_pulse_thread ~delta m.knowledge
                        in
                        ({ m with knowledge }, []))
                | Nav.Keepers ->
                    if Option.is_some (Memory_diagram.active_diagram m) then
                      let sd = scroll_delta dir in
                      let max_scroll = memory_diagram_max_scroll m in
                      let knowledge =
                        Knowledge_store.scroll_memory_diagram ~max_scroll
                          ~delta:sd m.knowledge
                      in
                      ({ m with knowledge }, [])
                    else
                    let zoomed_keeper =
                      Model.is_zoomed_active m
                    in
                    if pane_index >= 1 || zoomed_keeper then
                      let embedded = not zoomed_keeper in
                      match Model.selected_keeper_name m with
                      | None -> (m, [])
                      | Some name -> (
                          match m.fleet.keeper_dive_tab with
                          | Nav.Keeper_chat ->
                              let chat_delta = -(move_delta dir) in
                              let max_scroll =
                                Chat_transcript.max_scroll_for_model_in
                                  ~embedded ~model:m ~keeper:name
                              in
                              ( {
                                  m with
                                  fleet =
                                    Fleet_store.move_chat_scroll ~max_scroll
                                      ~delta:chat_delta m.fleet;
                                }
                              , [] )
                          | Nav.Keeper_trace -> (
                              let ks =
                                Keeper_context_store.get_keeper ~keeper:name
                                  m.keeper_context
                              in
                              match ks.trace_section with
                              | Keeper_context_store.Trace_context ->
                                  move_keeper_context ~embedded ~name
                              | Keeper_context_store.Trace_tool_calls ->
                                  move_keeper_tool_calls ~embedded ~name
                              | Keeper_context_store.Trace_metrics_logs ->
                                  let max_scroll =
                                    keeper_tab_max_scroll ~embedded m ~name
                                      ~tab:Nav.Keeper_trace
                                  in
                                  let keeper_context =
                                    Keeper_context_store.move_logs_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                  in
                                  ({ m with keeper_context }, [])
                              | Keeper_context_store.Trace_runtime ->
                                  let max_scroll =
                                    keeper_tab_max_scroll ~embedded m ~name
                                      ~tab:Nav.Keeper_trace
                                  in
                                  let keeper_context =
                                    Keeper_context_store.move_runtime_trace_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                  in
                                  ({ m with keeper_context }, []))
                          | Nav.Keeper_config ->
                              move_keeper_config_selection ~embedded
                                ~name ~delta:(move_delta dir) m
                          | Nav.Keeper_identity ->
                              let rows =
                                List.map identity_row_of_entry
                                  (keeper_identity_entries m ~name)
                              in
                              let max_scroll =
                                keeper_tab_max_scroll ~embedded m ~name
                                  ~tab:Nav.Keeper_identity
                              in
                              let keeper_context =
                                match dir with
                                | Keymap.Page_up | Keymap.Page_down ->
                                    Keeper_context_store.move_identity_scroll
                                      ~keeper:name ~max_scroll
                                      ~delta:(scroll_delta dir) m.keeper_context
                                | Keymap.Up | Keymap.Down | Keymap.Home
                                | Keymap.End | Keymap.Left | Keymap.Right ->
                                    (* From a row that went the move restarts at
                                       the top, scroll included; only a move from
                                       a row on the tab carries the scroll along. *)
                                    let from_a_row =
                                      Option.is_some (selected_identity_entry m ~name)
                                    in
                                    let moved =
                                      Keeper_context_store.move_identity_selection
                                        ~keeper:name ~rows ~delta:(move_delta dir)
                                        m.keeper_context
                                    in
                                    if from_a_row then
                                      Keeper_context_store.move_identity_scroll
                                        ~keeper:name ~max_scroll
                                        ~delta:(scroll_delta dir) moved
                                    else moved
                              in
                              ({ m with keeper_context }, [])
                          | Nav.Keeper_memory ->
                              if
                                not
                                  (Knowledge_store.equal_keeper_memory_subview
                                     m.knowledge.keeper_memory_subview
                                     Knowledge_store.Kmem_diff_flow)
                              then
                                let sd = scroll_delta dir in
                                let max_scroll =
                                  keeper_tab_max_scroll ~embedded m ~name
                                    ~tab:Nav.Keeper_memory
                                in
                                let knowledge =
                                  match m.knowledge.keeper_memory_subview with
                                  | Knowledge_store.Kmem_facts_tree -> (
                                      match
                                        Knowledge_store.memory_facts_for_keeper
                                          ~keeper:name m.knowledge
                                      with
                                      | Some facts ->
                                          let cnt =
                                            List.length
                                              (keeper_facts_categories facts)
                                          in
                                          Knowledge_store.move_facts_selection
                                            ~count:cnt ~delta:(move_delta dir)
                                            m.knowledge
                                      | None -> m.knowledge)
                                  | Knowledge_store.Kmem_diff_flow
                                  | Knowledge_store.Kmem_health
                                  | Knowledge_store.Kmem_journal ->
                                      m.knowledge
                                in
                                let keeper_detail_scroll_offset =
                                  Store_scroll.clamp_scroll ~max_scroll
                                    (m.nav.keeper_detail_scroll_offset + sd)
                                in
                                ( {
                                    m with
                                    nav = { m.nav with keeper_detail_scroll_offset };
                                    knowledge;
                                  }
                                , [] )
                              else
                                let has_matching_reading =
                                  match m.knowledge.memory_reading with
                                  | Some entry ->
                                      Knowledge_store.memory_reading_matches_scope
                                        ~keeper_opt:(Some name) entry
                                  | None -> false
                                in
                                if has_matching_reading then
                                  let sd = scroll_delta dir in
                                  let max_scroll = memory_reading_max_scroll m in
                                  let knowledge =
                                    Knowledge_store.scroll_memory_reading
                                      ~max_scroll ~delta:sd m.knowledge
                                  in
                                  ({ m with knowledge }, [])
                                else (
                                  match m.knowledge.memory_view_mode with
                                  | Knowledge_store.View_evolution ->
                                      let knowledge =
                                        Knowledge_store.move_memory_activity
                                          ~keeper:name ~viewport_rows
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ({ m with knowledge }, [])
                                  | Knowledge_store.View_facts ->
                                      let knowledge =
                                        Knowledge_store.move_memory_facts
                                          ~keeper:name ~viewport_rows
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ({ m with knowledge }, [])
                                  | Knowledge_store.View_diff ->
                                      let sd = scroll_delta dir in
                                      let max_scroll =
                                        keeper_tab_max_scroll ~embedded m
                                          ~name ~tab:Nav.Keeper_memory
                                      in
                                      let keeper_detail_scroll_offset =
                                        Store_scroll.clamp_scroll ~max_scroll
                                          (m.nav.keeper_detail_scroll_offset + sd)
                                      in
                                      let knowledge =
                                        Knowledge_store.move_memory_diff_cursor
                                          ~delta:(move_delta dir) m.knowledge
                                      in
                                      ( {
                                          m with
                                          nav = { m.nav with keeper_detail_scroll_offset };
                                          knowledge;
                                        }
                                      , [] ))
                          | Nav.Keeper_work_sandbox ->
                              let sd = scroll_delta dir in
                              let max_scroll =
                                keeper_tab_max_scroll ~embedded m ~name
                                  ~tab:Nav.Keeper_work_sandbox
                              in
                              let keeper_detail_scroll_offset =
                                Store_scroll.clamp_scroll ~max_scroll
                                  (m.nav.keeper_detail_scroll_offset + sd)
                              in
                              ( { m with nav = { m.nav with keeper_detail_scroll_offset } }
                              , [] ))
                    else
                      let prev_selected = m.fleet.selected_keeper in
                      let fleet =
                        Fleet_store.move_selection ~viewport_rows ~delta m.fleet
                      in
                      let drafts =
                        match fleet.selected_keeper with
                        | Some name -> Drafts.set_active_keeper name m.drafts
                        | None -> m.drafts
                      in
                      let selection_changed =
                        not
                          (Option.equal String.equal prev_selected
                             fleet.selected_keeper)
                      in
                      let nav =
                        if selection_changed then
                          { m.nav with keeper_detail_scroll_offset = 0 }
                        else m.nav
                      in
                      let knowledge =
                        if selection_changed then
                          Knowledge_store.unpin_memory_diff_revs m.knowledge
                        else m.knowledge
                      in
                      let next =
                        { m with nav; fleet; drafts; knowledge }
                        |> sync_config_for_keeper_view
                      in
                      let cmds =
                        if selection_changed then
                          View_fetches.fetches_for_current_view next
                        else []
                      in
                      (next, cmds)
                | Nav.Work -> (
                    let zoomed_work =
                      Model.is_zoomed_active m
                    in
                    match m.work.active_tab with
                    | Nav.Work_inbox ->
                        if pane_index = 1 || zoomed_work then
                          let sd = scroll_delta dir in
                          let max_detail_scroll = work_detail_max_scroll m in
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:1
                                  ~viewport_rows ~max_detail_scroll ~delta:sd
                                  m.work;
                            }
                          , [] )
                        else if
                          not
                            (Work_store.equal_inbox_subview m.work.inbox_subview
                               Work_store.Inbox_queue)
                        then
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:0
                                  ~viewport_rows ~delta m.work;
                            }
                          , [] )
                        else if
                          Attention.filtered_items ~query:m.work.filter_query
                            m.attention
                          <> []
                        then
                          let attention =
                            Attention.move_triage ~query:m.work.filter_query
                              ~viewport_rows ~delta m.attention
                          in
                          let work0 = Work_store.reset_detail_scroll m.work in
                          let work =
                            match
                              Attention.current_filtered_item
                                ~query:m.work.filter_query attention
                            with
                            | Some { payload = Attention.Payload_ask ask; _ } ->
                                let asks = Work_store.open_asks work0 in
                                let rec find i = function
                                  | [] -> None
                                  | (a : Wire_work.ask_row) :: rest ->
                                      if String.equal a.ask_id ask.ask_id then
                                        Some i
                                      else find (i + 1) rest
                                in
                                (match find 0 asks with
                                | Some idx -> { work0 with selected_index = idx }
                                | None -> work0)
                            | Some
                                {
                                  payload =
                                    ( Attention.Payload_tool_approval _
                                    | Attention.Payload_gate _
                                    | Attention.Payload_goal_confirmation _ );
                                  _;
                                }
                            | None ->
                                work0
                          in
                          ({ m with attention; work }, [])
                        else if
                          Attention.is_empty m.attention
                          && (m.work.recent_decisions_24h <> []
                              || match Observed.to_option m.work.gate_snapshot with
                                 | Some gs -> gs.recent_resolved <> []
                                 | None -> false)
                        then
                          let sd = scroll_delta dir in
                          let max_detail_scroll = work_detail_max_scroll m in
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:1
                                  ~viewport_rows ~max_detail_scroll ~delta:sd
                                  m.work;
                            }
                          , [] )
                        else
                          ( {
                              m with
                              work =
                                Work_store.move_selection ~pane_index:0
                                  ~viewport_rows ~delta m.work;
                            }
                          , [] )
                    | Nav.Work_tasks ->
                        if Model.is_work_task_zoomed m then (
                          let sd = scroll_delta dir in
                          if
                            Option.equal Int.equal
                              (Model.dive_work_json_pane_index m)
                              (Some pane_index)
                          then
                            let max_scroll =
                              match Work_store.selected_task m.work with
                              | None -> 0
                              | Some tk ->
                                  let bp = ui_bp m in
                                  let _, jr =
                                    split_dive_with_json_store ~bp ~model:m
                                      ~show_raw_json:true (ui_body_rect m)
                                  in
                                  if Rect.is_empty jr then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4 jr
                                      (Work_dive_content.json_of_task_store tk)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            match Work_store.selected_task m.work with
                            | None -> (m, [])
                            | Some tk ->
                                let desc_max, verif_max =
                                  task_dive_scroll_bounds m tk
                                in
                                let has_verif =
                                  Option.is_some
                                    (Work_store.verification_for_task
                                       ~task:tk m.work)
                                in
                                let two_main =
                                  Model.task_dive_has_two_main_panes m tk.id
                                in
                                let scroll_verif =
                                  has_verif
                                  && ((two_main && pane_index = 1)
                                     || ((not two_main) && pane_index = 0))
                                in
                                let work =
                                  if scroll_verif then
                                    Work_store.scroll_task_dive_verif
                                      ~max_scroll:verif_max ~delta:sd m.work
                                  else
                                    Work_store.scroll_task_dive_desc
                                      ~max_scroll:desc_max ~delta:sd m.work
                                in
                                ({ m with work }, []))
                        else if m.infra.show_raw_json && pane_index = 1 then
                          let sd = scroll_delta dir in
                          let max_scroll =
                            match Work_store.selected_task m.work with
                            | None -> 0
                            | Some tk ->
                                let bp = ui_bp m in
                                let br = ui_body_rect m in
                                let _, body_r = Rect.split_v br ~top_h:1 in
                                let detail_r =
                                  if body_r.w >= 96 then
                                    let ratio =
                                      Model.effective_split_ratio_for_width
                                        ~total_w:body_r.w ~base:0.54 m
                                    in
                                    match
                                      Masc_tui_ui.Layout.split_h_bp bp body_r
                                        [
                                          Masc_tui_ui.Layout.Ratio ratio;
                                          Masc_tui_ui.Layout.Flex 1;
                                        ]
                                    with
                                    | [ _; r ] -> r
                                    | _ -> Rect.empty
                                  else
                                    match
                                      Masc_tui_ui.Layout.split_v_bp bp body_r
                                        [
                                          Masc_tui_ui.Layout.Ratio 0.52;
                                          Masc_tui_ui.Layout.Flex 1;
                                        ]
                                    with
                                    | [ _; b ] -> b
                                    | _ -> Rect.empty
                                in
                                if Rect.is_empty detail_r then 0
                                else
                                  json_card_max_scroll ~bp ~max_depth:4 detail_r
                                    (Work_dive_content.json_of_task_store tk)
                          in
                          let json_scroll_offset =
                            Store_scroll.clamp_scroll ~max_scroll
                              (m.nav.json_scroll_offset + sd)
                          in
                          ({ m with nav = { m.nav with json_scroll_offset } }, [])
                        else
                          let eff_delta =
                            if pane_index = 1 then scroll_delta dir else delta
                          in
                          let max_detail_scroll =
                            if pane_index = 1 then Some (work_detail_max_scroll m)
                            else None
                          in
                          let work =
                            Work_store.move_selection ~pane_index
                              ~viewport_rows ?max_detail_scroll ~delta:eff_delta
                              m.work
                          in
                          let nav =
                            if
                              pane_index = 0
                              && not (Int.equal work.selected_index m.work.selected_index)
                            then { m.nav with json_scroll_offset = 0 }
                            else m.nav
                          in
                          ({ m with work; nav }, [])
                    | Nav.Work_schedules ->
                        let eff_pane = if zoomed_work then 1 else pane_index in
                        let page =
                          if eff_pane <> 0 then None
                          else
                            match dir with
                            | Keymap.Page_up when m.work.selected_index <= 0 ->
                                Work_store.step_schedule_page `Previous m.work
                            | Keymap.Page_down
                              when m.work.selected_index >= List.length (Work_store.filtered_schedules m.work) - 1 ->
                                Work_store.step_schedule_page `Next m.work
                            | Keymap.Page_up | Keymap.Page_down
                            | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right
                            | Keymap.Home | Keymap.End -> None
                        in
                        (match page with
                        | Some work ->
                            let next = { m with work } in
                            (next, View_fetches.fetches_for_current_view next)
                        | None ->
                            let eff_delta = if eff_pane = 1 then scroll_delta dir else delta in
                            let max_detail_scroll =
                              if eff_pane = 1 then Some (work_detail_max_scroll m) else None
                            in
                            let work =
                              Work_store.move_selection ~pane_index:eff_pane
                                ~viewport_rows ?max_detail_scroll ~delta:eff_delta m.work
                            in
                            ({ m with work }, []))
                    | Nav.Work_pipeline ->
                        if Model.is_work_goal_zoomed m then (
                          if
                            Option.equal Int.equal
                              (Model.dive_work_json_pane_index m)
                              (Some pane_index)
                          then
                            let sd = scroll_delta dir in
                            let max_scroll =
                              match Work_store.selected_goal m.work with
                              | None -> 0
                              | Some g ->
                                  let bp = ui_bp m in
                                  let _, jr =
                                    split_dive_with_json_store ~bp ~model:m
                                      ~show_raw_json:true (ui_body_rect m)
                                  in
                                  if Rect.is_empty jr then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4 jr
                                      (Work_dive_content.json_of_goal_store g)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            match Work_store.selected_goal m.work with
                            | None -> (m, [])
                            | Some g ->
                                let work =
                                  if pane_index = 1 then
                                    Work_store.move_goal_dive_verif ~goal_id:g.id
                                      ~viewport_rows ~delta m.work
                                  else
                                    Work_store.move_goal_dive_task ~goal_id:g.id
                                      ~viewport_rows ~delta m.work
                                in
                                ({ m with work }, []))
                        else
                          let has_linked_card =
                            Model.work_pipeline_has_linked_card m
                          in
                          let is_detail =
                            pane_index = 2
                            || (pane_index = 1 && not has_linked_card)
                          in
                          if m.infra.show_raw_json && is_detail then
                            let sd = scroll_delta dir in
                            let max_scroll =
                              match Work_store.selected_goal m.work with
                              | None -> 0
                              | Some g ->
                                  let bp = ui_bp m in
                                  let br = ui_body_rect m in
                                  let right_r =
                                    if br.w >= 96 then
                                      let ratio =
                                        Model.effective_split_ratio_for_width
                                          ~total_w:br.w ~base:0.46 m
                                      in
                                      match
                                        Masc_tui_ui.Layout.split_h_bp bp br
                                          [
                                            Masc_tui_ui.Layout.Ratio ratio;
                                            Masc_tui_ui.Layout.Flex 1;
                                          ]
                                      with
                                      | [ _; r ] -> r
                                      | _ -> Rect.empty
                                    else
                                      let goals_n =
                                        List.length
                                          (Work_store.filtered_goals m.work)
                                      in
                                      let top_h =
                                        min
                                          (max 5 (br.h / 2))
                                          (Masc_tui_ui.Layout.adaptive_list_height
                                             ~items:goals_n ~overhead:4 ~min_h:5
                                             ~max_h:10 ())
                                      in
                                      match
                                        Masc_tui_ui.Layout.split_v_bp bp br
                                          [
                                            Masc_tui_ui.Layout.Fixed top_h;
                                            Masc_tui_ui.Layout.Flex 1;
                                          ]
                                      with
                                      | [ _; b ] -> b
                                      | _ -> Rect.empty
                                  in
                                  if Rect.is_empty right_r then 0
                                  else
                                    json_card_max_scroll ~bp ~max_depth:4
                                      right_r (Work_dive_content.json_of_goal_store g)
                            in
                            let json_scroll_offset =
                              Store_scroll.clamp_scroll ~max_scroll
                                (m.nav.json_scroll_offset + sd)
                            in
                            ({ m with nav = { m.nav with json_scroll_offset } }, [])
                          else
                            let eff_delta =
                              if is_detail then scroll_delta dir else delta
                            in
                            let max_detail_scroll =
                              if is_detail then Some (work_detail_max_scroll m)
                              else None
                            in
                            let work =
                              Work_store.move_selection ~pane_index
                                ~has_linked_card ~viewport_rows
                                ?max_detail_scroll ~delta:eff_delta m.work
                            in
                            let nav =
                              if
                                pane_index = 0
                                && not
                                     (Int.equal work.selected_index
                                        m.work.selected_index)
                              then { m.nav with json_scroll_offset = 0 }
                              else m.nav
                            in
                            ({ m with work; nav }, [])
                    | Nav.Work_candle_scorecard ->
                        let eff_delta =
                          if pane_index = 1 then scroll_delta dir else delta
                        in
                        let max_detail_scroll =
                          if pane_index = 1 then Some (work_detail_max_scroll m)
                          else None
                        in
                        ( {
                            m with
                            work =
                              Work_store.move_selection ~pane_index
                                ~viewport_rows ?max_detail_scroll
                                ~delta:eff_delta m.work;
                          }
                        , [] )
                    | Nav.Work_harness ->
                        let eff_pane = if zoomed_work then 1 else pane_index in
                        let is_detail = eff_pane = 1 in
                        let eff_delta =
                          if is_detail then scroll_delta dir else delta
                        in
                        let max_detail_scroll =
                          if is_detail then Some (work_detail_max_scroll m)
                          else None
                        in
                        ( {
                            m with
                            work =
                              Work_store.move_selection ~pane_index:eff_pane
                                ~viewport_rows ?max_detail_scroll
                                ~delta:eff_delta m.work;
                          }
                        , [] ))
                | Nav.Knowledge ->
                    let eff_pane =
                      if Model.is_zoomed_active m then 1
                      else pane_index
                    in
                    let prev_mem_keeper = m.knowledge.memory_diff_keeper in
                    let has_matching_diagram =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      && Option.is_some (Memory_diagram.active_diagram m)
                    in
                    let has_matching_reading =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      &&
                      match m.knowledge.memory_reading with
                      | Some entry ->
                          Knowledge_store.memory_reading_matches_scope
                            ~keeper_opt:m.knowledge.memory_diff_keeper entry
                      | None -> false
                    in
                    let is_memory_list_cursor =
                      Nav.equal_knowledge_tab m.knowledge.active_tab
                        Nav.Knowledge_memory
                      && eff_pane = 1
                      && (not has_matching_diagram)
                      && (not has_matching_reading)
                      && Option.is_some m.knowledge.memory_diff_keeper
                      &&
                      match m.knowledge.memory_view_mode with
                      | Knowledge_store.View_evolution
                      | Knowledge_store.View_facts ->
                          true
                      | Knowledge_store.View_diff -> false
                    in
                    (* The Board post the detail shows: an uncached jump
                       target until the list selection moves off its row. *)
                    let prev_post_id =
                      Knowledge_store.board_detail_post_id m.knowledge
                    in
                    let prev_art_id =
                      match Knowledge_store.selected_artifact m.knowledge with
                      | Some a -> Some a.id
                      | None -> None
                    in
                    let eff_delta =
                      if eff_pane = 1 && not is_memory_list_cursor then
                        scroll_delta dir
                      else delta
                    in
                    let max_detail_scroll =
                      if eff_pane = 1 then
                        if has_matching_diagram then
                          Some (memory_diagram_max_scroll m)
                        else if has_matching_reading then
                          Some (memory_reading_max_scroll m)
                        else Some (knowledge_detail_max_scroll m)
                      else None
                    in
                    let knowledge =
                      if has_matching_diagram then
                        let max_scroll = memory_diagram_max_scroll m in
                        Knowledge_store.scroll_memory_diagram ~max_scroll
                          ~delta:(scroll_delta dir) m.knowledge
                      else if
                        Nav.equal_knowledge_tab m.knowledge.active_tab
                          Nav.Knowledge_board
                        && eff_pane = 1
                        && m.knowledge.thread_view
                           = Knowledge_store.Thread_comments
                      then
                        match Knowledge_store.board_detail_post_id m.knowledge with
                        | Some post_id -> (
                            match Observed.to_option m.knowledge.active_thread with
                            | Some (tp, _ :: _) when String.equal tp.id post_id ->
                                let max_scroll = knowledge_detail_max_scroll m in
                                let thread_comment_scroll =
                                  Store_scroll.clamp_scroll ~max_scroll
                                    (m.knowledge.thread_comment_scroll
                                   + scroll_delta dir)
                                in
                                { m.knowledge with thread_comment_scroll }
                            | Some _ | None -> m.knowledge)
                        | None -> m.knowledge
                      else if
                        Nav.equal_knowledge_tab m.knowledge.active_tab
                          Nav.Knowledge_memory
                        && eff_pane = 1
                        && not
                             (Knowledge_store.equal_memory_subview
                                m.knowledge.memory_subview
                                Knowledge_store.Mem_diff_flow)
                      then
                        let max_scroll = knowledge_detail_max_scroll m in
                        Knowledge_store.move_memory_subview_scroll ~max_scroll
                          ~delta:(scroll_delta dir) m.knowledge
                      else
                        Knowledge_store.move_selection ~pane_index:eff_pane
                          ~viewport_rows ?max_detail_scroll ~delta:eff_delta
                          m.knowledge
                    in
                    let next0 = { m with knowledge } in
                    let next, nav_cmds =
                      match knowledge.active_tab, eff_pane with
                      | Nav.Knowledge_wiki, 0 ->
                          (next0, View_fetches.selected_wiki_page_fetch next0)
                      | Nav.Knowledge_memory, 0 ->
                          let cmds =
                            if
                              not
                                (Option.equal String.equal prev_mem_keeper
                                   knowledge.memory_diff_keeper)
                            then View_fetches.fetches_for_current_view next0
                            else []
                          in
                          (next0, cmds)
                      | Nav.Knowledge_artifacts, 0 -> (
                          match Knowledge_store.selected_artifact knowledge with
                          | Some a ->
                              let loaded_matches =
                                Option.is_some
                                  (Knowledge_store.artifact_detail_for_entry a
                                     knowledge)
                              in
                              let cmds =
                                if
                                  (not
                                     (Option.equal String.equal prev_art_id
                                        (Some a.id)))
                                  || not loaded_matches
                                then
                                  [
                                    Cmd.Http_get
                                      {
                                        epoch = m.epoch;
                                        req =
                                          Cmd.Get_artifact_detail
                                            { id = a.id; revision = Some a.revision };
                                      };
                                  ]
                                else []
                              in
                              (next0, cmds)
                          | None -> (next0, []))
                      | Nav.Knowledge_board, 0 -> (
                          match Knowledge_store.board_detail_post_id knowledge with
                          | Some post_id ->
                              let thread_matches =
                                match knowledge.active_thread with
                                | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                                    String.equal tp.id post_id
                                | Observed.Failed { retryable = false; _ }
                                | Observed.Loading _ ->
                                    Option.equal String.equal
                                      knowledge.active_thread_target (Some post_id)
                                | Observed.Value { freshness = Observed.Stale; _ }
                                | Observed.Absent
                                | Observed.Unreported
                                | Observed.Failed { retryable = true; _ } ->
                                    false
                              in
                              if
                                (not
                                   (Option.equal String.equal prev_post_id
                                      (Some post_id)))
                                || not thread_matches
                              then
                                let req =
                                  Cmd.Get_board_thread { post_id; comment_limit = Some 100 }
                                in
                                let knowledge' =
                                  Knowledge_store.mark_thread_loading
                                    ~post_id
                                    ~read:
                                      (Cmd.read_of_get ~epoch:m.epoch
                                         ~now:m.freshness.last_mono req)
                                    knowledge
                                in
                                ( { next0 with knowledge = knowledge' }
                                , [ Cmd.Http_get { epoch = m.epoch; req } ] )
                              else (next0, [])
                          | None -> (next0, []))
                      | Nav.Knowledge_wiki, _
                      | Nav.Knowledge_artifacts, _
                      | Nav.Knowledge_board, _
                      | Nav.Knowledge_memory, _ ->
                          (next0, [])
                    in
                    (next, nav_cmds)
                | Nav.Runtime ->
                    let pane_index =
                      if Model.is_zoomed_active m then 1
                      else pane_index
                    in
                    let rt = sync_runtime_companies_if_needed m in
                    let prev_browser_cid =
                      Option.map
                        (fun (c : Wire_runtime.browser_client_row) -> c.client_id)
                        (Runtime_store.selected_browser_client rt)
                    in
                    let prev_fusion_id =
                      Option.map
                        (fun (r : Wire_runtime.fusion_run) -> r.run_id)
                        (Runtime_store.selected_fusion_run rt)
                    in
                    let prev_catalog_manifest =
                      match Runtime_store.selected_addon_catalog_entry rt with
                      | Some (Wire_runtime.Catalog_package { manifest_path; _ })
                        ->
                          Some manifest_path
                      | Some (Wire_runtime.Catalog_issue _)
                      | None ->
                          None
                    in
                    let prev_connector_id =
                      Option.map
                        (fun (c : Wire_runtime.connector_row) -> c.connector_id)
                        (Runtime_store.selected_connector rt)
                    in
                    let is_detail_scroll =
                      match rt.active_tab, pane_index with
                      | Nav.Runtime_quotas_credits, 0
                      | Nav.Runtime_failover_lanes, 1
                      | Nav.Runtime_fusion, 1 ->
                          true
                      | Nav.Runtime_addons_browser, 1 when rt.addon_catalog_mode
                        ->
                          true
                      | Nav.Runtime_tools_usage, _
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_usage_calls ->
                          true
                      | Nav.Runtime_tools_usage, 0
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_keeper_skills ->
                          true
                      | Nav.Runtime_tools_usage, (0 | 1)
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_quality_gate ->
                          true
                      | Nav.Runtime_tools_usage, 1
                        when Runtime_store.equal_tools_subview rt.tools_subview
                               Runtime_store.Tools_prompts_presets ->
                          true
                      | ( ( Nav.Runtime_quotas_credits
                          | Nav.Runtime_efficiency_spend
                          | Nav.Runtime_failover_lanes
                          | Nav.Runtime_fusion
                          | Nav.Runtime_tools_usage
                          | Nav.Runtime_connectors
                          | Nav.Runtime_addons_browser )
                        , _ ) ->
                          false
                    in
                    let eff_delta =
                      if is_detail_scroll then scroll_delta dir else delta
                    in
                    let max_detail_scroll =
                      if not is_detail_scroll then None
                      else Some (runtime_pane_max_scroll ~pane_index m)
                    in
                    let eff_viewport_rows =
                      match rt.active_tab, pane_index with
                      | Nav.Runtime_failover_lanes, 0 ->
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          let left_rect, _ =
                            let left_ratio =
                              Model.effective_split_ratio_for_width
                                ~total_w:body_rect.w ~base:0.56 m
                            in
                            Masc_tui_ui.Layout.adaptive_split_2
                              ~stack_on_compact:true ~left_ratio
                              ~top_ratio:0.54 bp body_rect
                          in
                          let inner = ui_card_inner left_rect in
                          let _, outside =
                            Runtime_store.active_and_outside_probes rt
                          in
                          let reserve_ext =
                            if rt.show_outside_lane_probes && outside <> [] then
                              min 5 (1 + List.length outside)
                            else 0
                          in
                          max 1 (inner.h - reserve_ext)
                      | Nav.Runtime_addons_browser, pane ->
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          let left_rect, right_rect =
                            let left_ratio =
                              Model.effective_split_ratio_for_width
                                ~total_w:body_rect.w ~base:0.52 m
                            in
                            Masc_tui_ui.Layout.adaptive_split_2
                              ~stack_on_compact:true ~left_ratio
                              ~top_ratio:0.50 bp body_rect
                          in
                          let table_data_rows ~(rect : Rect.t)
                              (columns : Masc_tui_ui.Table.column list) =
                            if rect.w <= 0 || rect.h <= 0 then 1
                            else
                              let col_gap =
                                Masc_tui_ui.Layout.table_col_gap bp
                              in
                              let _, dropped =
                                Masc_tui_ui.Table.resolve_columns ~col_gap
                                  ~avail_w:rect.w columns
                              in
                              let has_hidden_notice =
                                dropped <> [] && rect.h >= 3
                              in
                              let header_rows = if rect.h >= 2 then 1 else 0 in
                              let footer_rows =
                                if has_hidden_notice then 1 else 0
                              in
                              let sep_rows =
                                if
                                  header_rows = 1
                                  && rect.h - header_rows - footer_rows >= 3
                                then 1
                                else 0
                              in
                              max 1
                                (rect.h - header_rows - sep_rows - footer_rows)
                          in
                          let col ~id ~priority ~min_width ?max_width ~weight
                              ~align () : Masc_tui_ui.Table.column =
                            {
                              id;
                              header = Say.literal id;
                              priority;
                              min_width;
                              max_width;
                              weight;
                              align;
                            }
                          in
                          if pane = 0 then
                            let left_inner = ui_card_inner left_rect in
                            let detail_h =
                              if
                                left_inner.h >= 10
                                && Option.is_some
                                     (Runtime_store.selected_addon_instance rt)
                              then 4
                              else 0
                            in
                            let tbl_rect =
                              Rect.make ~x:left_inner.x ~y:left_inner.y
                                ~w:left_inner.w
                                ~h:(max 0 (left_inner.h - detail_h))
                            in
                            table_data_rows ~rect:tbl_rect
                              [
                                col ~id:"addon" ~priority:0 ~min_width:14
                                  ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"pres" ~priority:1 ~min_width:5
                                  ~max_width:8 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"phase" ~priority:1 ~min_width:5
                                  ~max_width:7 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"exec" ~priority:2 ~min_width:6
                                  ~max_width:10 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                                col ~id:"obs" ~priority:2 ~min_width:8
                                  ~max_width:12 ~weight:1
                                  ~align:Masc_tui_ui.Table.Right ();
                                col ~id:"decl" ~priority:3 ~min_width:7
                                  ~max_width:12 ~weight:1
                                  ~align:Masc_tui_ui.Table.Left ();
                              ]
                          else
                            let right_inner = ui_card_inner right_rect in
                            let browser_issues =
                              match Observed.to_option rt.browser_lane with
                              | Some bl -> bl.issues
                              | None -> []
                            in
                            let issues_h =
                              if browser_issues <> [] && right_inner.h >= 12
                              then min 3 (List.length browser_issues)
                              else 0
                            in
                            let main_h = max 0 (right_inner.h - issues_h) in
                            let clients_h =
                              if main_h <= 0 then 0
                              else min main_h (max 4 ((main_h * 45) / 100))
                            in
                            let tabs_h = max 0 (main_h - clients_h) in
                            (match rt.browser_right_focus with
                            | `Clients ->
                                let clients_rect =
                                  Rect.make ~x:right_inner.x ~y:right_inner.y
                                    ~w:right_inner.w ~h:clients_h
                                in
                                table_data_rows ~rect:clients_rect
                                  [
                                    col ~id:"client" ~priority:0 ~min_width:14
                                      ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"browser" ~priority:1 ~min_width:10
                                      ~max_width:18 ~weight:2
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"presence" ~priority:1 ~min_width:10
                                      ~max_width:16 ~weight:1
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"activity" ~priority:2 ~min_width:12
                                      ~weight:2 ~align:Masc_tui_ui.Table.Left ();
                                  ]
                            | `Tabs ->
                                let tabs_body =
                                  Rect.make ~x:right_inner.x
                                    ~y:(right_inner.y + clients_h + issues_h + 1)
                                    ~w:right_inner.w
                                    ~h:(max 0 (tabs_h - 1))
                                in
                                table_data_rows ~rect:tabs_body
                                  [
                                    col ~id:"id" ~priority:1 ~min_width:4
                                      ~max_width:6 ~weight:1
                                      ~align:Masc_tui_ui.Table.Right ();
                                    col ~id:"act" ~priority:1 ~min_width:2
                                      ~max_width:3 ~weight:1
                                      ~align:Masc_tui_ui.Table.Center ();
                                    col ~id:"origin" ~priority:2 ~min_width:5
                                      ~max_width:8 ~weight:1
                                      ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"title" ~priority:0 ~min_width:12
                                      ~weight:2 ~align:Masc_tui_ui.Table.Left ();
                                    col ~id:"url" ~priority:0 ~min_width:16
                                      ~weight:3 ~align:Masc_tui_ui.Table.Left ();
                                  ])
                      | Nav.Runtime_tools_usage, pane -> (
                          let bp = ui_bp m in
                          let br = ui_body_rect m in
                          let body_rect =
                            match
                              Masc_tui_ui.Layout.split_v br
                                [
                                  Masc_tui_ui.Layout.Fixed 1;
                                  Masc_tui_ui.Layout.Flex 1;
                                ]
                            with
                            | [ _; b ] -> b
                            | _ -> br
                          in
                          match rt.tools_subview with
                          | Runtime_store.Tools_usage_calls ->
                              let main_rect =
                                match
                                  Masc_tui_ui.Layout.split_v body_rect
                                    [
                                      Masc_tui_ui.Layout.Fixed 1;
                                      Masc_tui_ui.Layout.Flex 1;
                                    ]
                                with
                                | [ _; b ] -> b
                                | _ -> body_rect
                              in
                              let charts_h =
                                if main_rect.h >= 22 then 9
                                else if main_rect.h >= 14 then 6
                                else 0
                              in
                              let bottom_rect =
                                if charts_h > 0 then
                                  match
                                    Masc_tui_ui.Layout.split_v_bp bp main_rect
                                      [
                                        Masc_tui_ui.Layout.Fixed charts_h;
                                        Masc_tui_ui.Layout.Flex 1;
                                      ]
                                  with
                                  | [ _; b ] -> b
                                  | _ -> main_rect
                                else main_rect
                              in
                              let tbl_rect =
                                if bottom_rect.w >= 86 then
                                  let ratio =
                                    Model.effective_split_ratio_for_width
                                      ~total_w:bottom_rect.w ~base:0.62 m
                                  in
                                  match
                                    Masc_tui_ui.Layout.split_h_bp bp bottom_rect
                                      [
                                        Masc_tui_ui.Layout.Ratio ratio;
                                        Masc_tui_ui.Layout.Flex 1;
                                      ]
                                  with
                                  | l :: _ -> l
                                  | [] -> bottom_rect
                                else bottom_rect
                              in
                              let tbl_inner = ui_card_inner tbl_rect in
                              max 1 (tbl_inner.h - 2)
                          | Runtime_store.Tools_catalog_tree ->
                              let inner = ui_card_inner body_rect in
                              max 1 (inner.h - 2)
                          | Runtime_store.Tools_keeper_skills ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.52 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.50 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 (c.h - 5)
                          | Runtime_store.Tools_quality_gate ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.52 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.50 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 c.h
                          | Runtime_store.Tools_prompts_presets ->
                              let left_ratio =
                                Model.effective_split_ratio_for_width
                                  ~total_w:body_rect.w ~base:0.46 m
                              in
                              let left_rect, right_rect =
                                Masc_tui_ui.Layout.adaptive_split_2
                                  ~stack_on_compact:true ~left_ratio
                                  ~top_ratio:0.48 bp body_rect
                              in
                              let target_r =
                                if pane = 1 then right_rect else left_rect
                              in
                              let c =
                                ui_card_inner target_r |> ui_pad_content ~bp
                              in
                              max 1 (c.h - 2))
                      | ( ( Nav.Runtime_quotas_credits
                          | Nav.Runtime_efficiency_spend
                          | Nav.Runtime_failover_lanes
                          | Nav.Runtime_fusion
                          | Nav.Runtime_connectors )
                        , _ ) ->
                          viewport_rows
                    in
                    let next_rt =
                      Runtime_store.move_selection
                        ~now_unix:m.freshness.last_wall_unix ~pane_index
                        ~viewport_rows:eff_viewport_rows ?max_detail_scroll
                        ~delta:eff_delta rt
                    in
                    let tab_cmds =
                      if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_addons_browser
                        && (not next_rt.addon_catalog_mode)
                        && pane_index = 1
                        && next_rt.browser_right_focus = `Clients
                      then
                        match Runtime_store.selected_browser_client next_rt with
                        | Some cl
                          when not
                                 (Option.equal String.equal prev_browser_cid
                                    (Some cl.client_id)) -> (
                            match
                              Runtime_store.browser_tabs_for
                                ~client_id:cl.client_id next_rt
                            with
                            | Observed.Value { freshness = Observed.Fresh; _ }
                            | Observed.Failed { retryable = false; _ } ->
                                []
                            | Observed.Loading _
                            | Observed.Value { freshness = Observed.Stale; _ }
                            | Observed.Absent
                            | Observed.Unreported
                            | Observed.Failed { retryable = true; _ } ->
                                [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_browser_tabs
                                          { client_id = cl.client_id };
                                    };
                                ])
                        | Some _ | None -> []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_addons_browser
                        && next_rt.addon_catalog_mode && pane_index = 0
                      then
                        match
                          Runtime_store.selected_addon_catalog_entry next_rt
                        with
                        | Some
                            (Wire_runtime.Catalog_package { manifest_path; _ })
                          when not
                                 (Option.equal String.equal
                                    prev_catalog_manifest (Some manifest_path))
                          ->
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Get_addon_package_preview
                                      { manifest_path };
                                };
                            ]
                        | Some
                            ( Wire_runtime.Catalog_package _
                            | Wire_runtime.Catalog_issue _ )
                        | None ->
                            []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_fusion
                        && pane_index = 0
                      then
                        match Runtime_store.selected_fusion_run next_rt with
                        | Some run
                          when not
                                 (Option.equal String.equal prev_fusion_id
                                    (Some run.run_id)) ->
                            [
                              Cmd.Http_get
                                {
                                  epoch = m.epoch;
                                  req =
                                    Cmd.Get_fusion_run_detail
                                      { run_id = run.run_id };
                                };
                            ]
                        | Some _ | None -> []
                      else if
                        Nav.equal_runtime_tab next_rt.active_tab
                          Nav.Runtime_connectors
                        && pane_index = 0
                      then
                        match Runtime_store.selected_connector next_rt with
                        | Some conn
                          when not (Option.equal String.equal prev_connector_id
                                      (Some conn.connector_id)) ->
                            let scope = Wire_runtime.Channel_names in
                            (match Runtime_store.connector_name_page
                                     ~connector_id:conn.connector_id ~scope next_rt with
                            | Observed.Unreported | Observed.Absent | Observed.Failed _ ->
                                [ Cmd.Http_get { epoch = m.epoch;
                                    req = Cmd.Get_connector_names { connector = conn.connector_id; scope } } ]
                            | Observed.Loading _ | Observed.Value _ -> [])
                        | Some _ | None -> []
                      else []
                    in
                    ({ m with runtime = next_rt }, tab_cmds)
                | Nav.Infra ->
                    let pane_index =
                      if Model.is_zoomed_active m then
                        match m.infra.active_tab with
                        | Nav.Infra_repos_changes
                          when Infra_store.repo_changes m.infra <> [] ->
                            2
                        | Nav.Infra_sandboxes
                        | Nav.Infra_repos_changes
                        | Nav.Infra_activity_logs
                        | Nav.Infra_code ->
                            1
                      else pane_index
                    in
                    if
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_activity_logs
                      && m.infra.acting_rail_open && pane_index = 2
                    then
                      let count = List.length (acting_keepers m) in
                      let infra =
                        Infra_store.move_acting_selection ~count ~delta m.infra
                      in
                      ({ m with infra }, [])
                    else
                    let is_code_search_select =
                      Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
                      && pane_index = 1
                      && Infra_store.code_right_pane_selects m.infra
                    in
                    let is_repos_diff_pane =
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_repos_changes
                      &&
                      let has_ch = Infra_store.repo_changes m.infra <> [] in
                      if has_ch then pane_index = 2 else pane_index = 1
                    in
                    let is_repos_changes_pane =
                      Nav.equal_infra_tab m.infra.active_tab
                        Nav.Infra_repos_changes
                      && pane_index = 1
                      && Infra_store.repo_changes m.infra <> []
                    in
                    let is_infra_detail_scroll =
                      is_repos_diff_pane
                      || (pane_index = 1
                         && (not is_code_search_select)
                         && not is_repos_changes_pane)
                    in
                    let eff_delta =
                      if is_infra_detail_scroll then scroll_delta dir else delta
                    in
                    let max_detail_scroll =
                      if is_infra_detail_scroll then
                        Some (infra_detail_max_scroll m)
                      else None
                    in
                    let prev_code_path =
                      Infra_store.active_code_file_path m.infra
                    in
                    let prev_sandbox_keeper =
                      Infra_store.selected_sandbox_keeper m.infra
                    in
                    let infra0 =
                      Infra_store.move_selection ~pane_index ~viewport_rows
                        ?max_detail_scroll ~delta:eff_delta m.infra
                    in
                    if
                      Nav.equal_infra_tab infra0.active_tab Nav.Infra_code
                      && pane_index = 0
                      && not
                           (Option.equal String.equal prev_code_path
                              (Infra_store.active_code_file_path infra0))
                    then
                      let next_m = { m with infra = infra0 } in
                      (next_m, View_fetches.fetches_for_current_view next_m)
                    else if
                      Nav.equal_infra_tab infra0.active_tab Nav.Infra_sandboxes
                      && pane_index = 0
                      && not
                           (Option.equal String.equal prev_sandbox_keeper
                              (Infra_store.selected_sandbox_keeper infra0))
                    then
                      let next_m = { m with infra = infra0 } in
                      (next_m, View_fetches.fetches_for_current_view next_m)
                    else
                      follow_selected_repository { m with infra = infra0 })))
