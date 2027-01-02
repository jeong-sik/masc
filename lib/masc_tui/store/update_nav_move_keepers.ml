open Masc_tui_core
open Masc_tui_keymap

(* A page key scrolls the detail whichever pane has the focus. *)
let scrolls_detail ~embedded (m : Model.t) dir =
  (if embedded then m.nav.pane_index = 2 else m.nav.pane_index = 1)
  ||
  match dir with
  | Keymap.Page_up | Keymap.Page_down -> true
  | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right | Keymap.Home | Keymap.End -> false

let rows_below_trace_header ~raw_ch =
  let trace_hdr_h = if raw_ch >= 6 then 2 else if raw_ch >= 2 then 1 else 0 in
  max 1 (raw_ch - trace_hdr_h)

let move_context ~delta ~embedded ~name (m : Model.t) (dir : Keymap.move_dir) =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let cw, raw_ch = Chat_transcript.keeper_content_rect_size ~embedded ~model:m in
  let ch = rows_below_trace_header ~raw_ch in
  let hdr_h = 2 + if ch >= 6 then 1 else 0 in
  let body_h = max 1 (ch - hdr_h) in
  let pad_x = Pane_layout.card_pad_x m ~width:cw in
  let inner_w = max 1 (cw - (2 * pad_x)) in
  let theme = Theme.of_preset m.theme_preset in
  let keeper_context =
    match ks.subtab with
    | Keeper_context_store.Ctx_exact_input ->
        if scrolls_detail ~embedded m dir then
          let max_scroll =
            Keeper_context_scroll_limits.exact_input ~body_h ~inner_w ~theme ks
          in
          Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
        else
          Keeper_context_store.move_part_selection ~keeper:name ~delta m.keeper_context
    | Keeper_context_store.Ctx_prompt_blocks ->
        if scrolls_detail ~embedded m dir then
          let layout =
            Keeper_context_store.prompt_blocks_layout
              (Rect.make ~x:0 ~y:0 ~w:inner_w ~h:body_h)
          in
          let pane = layout.Keeper_context_store.pb_text in
          let body_pane_h = max 1 (pane.h - 1) in
          let max_scroll =
            Keeper_context_scroll_limits.prompt_blocks ~body_pane_h ~pane ~theme ks m
          in
          Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
        else
          Keeper_context_store.move_block_selection ~keeper:name ~delta m.keeper_context
    | Keeper_context_store.Ctx_composition ->
        let max_scroll = Keeper_context_scroll_limits.composition ~body_h ks in
        Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
    | Keeper_context_store.Ctx_flow ->
        let max_scroll =
          max 0 (Keeper_context_store.flow_estimated_rows ks - max 1 body_h)
        in
        Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
    | Keeper_context_store.Ctx_input_map ->
        let max_scroll = Keeper_context_scroll_limits.input_map ~body_h ks in
        Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
    | Keeper_context_store.Ctx_response ->
        let max_scroll = Keeper_context_scroll_limits.response ~body_h ~inner_w ks in
        Keeper_context_store.move_scroll ~keeper:name ~max_scroll ~delta m.keeper_context
  in
  ({ m with keeper_context }, [])

let move_tool_calls ~delta ~embedded ~name (m : Model.t) (dir : Keymap.move_dir) =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  let cw, raw_ch = Chat_transcript.keeper_content_rect_size ~embedded ~model:m in
  let ch = rows_below_trace_header ~raw_ch in
  let hdr_h = 1 + if ch >= 6 then 1 else 0 in
  let body_r = Rect.make ~x:0 ~y:0 ~w:cw ~h:(max 1 (ch - hdr_h)) in
  let left_r, right_r =
    if body_r.w >= 76 then
      match
        Masc_tui_ui.Layout.split_h ~gap:2 body_r
          [ Masc_tui_ui.Layout.Ratio 0.50; Masc_tui_ui.Layout.Flex 1 ]
      with
      | [ l; r ] -> (l, r)
      | _ -> (body_r, Rect.empty)
    else
      match
        Masc_tui_ui.Layout.split_v ~gap:1 body_r
          [ Masc_tui_ui.Layout.Ratio 0.46; Masc_tui_ui.Layout.Flex 1 ]
      with
      | [ t; b ] -> (t, b)
      | _ -> (body_r, Rect.empty)
  in
  let keeper_context =
    if scrolls_detail ~embedded m dir then
      let max_scroll = Keeper_context_scroll_limits.tool_call_detail ~right_r ks in
      Keeper_context_store.move_call_detail_scroll ~keeper:name
        ~max_scroll ~delta m.keeper_context
    else
      let list_vis = max 1 (left_r.h - 2) in
      Keeper_context_store.move_call_selection ~keeper:name
        ~viewport_rows:list_vis ~delta
        m.keeper_context
  in
  ({ m with keeper_context }, [])

let move_trace ~delta ~embedded ~name (m : Model.t) (dir : Keymap.move_dir) =
  let ks = Keeper_context_store.get_keeper ~keeper:name m.keeper_context in
  match ks.trace_section with
  | Keeper_context_store.Trace_context ->
      move_context ~delta ~embedded ~name m dir
  | Keeper_context_store.Trace_tool_calls ->
      move_tool_calls ~delta ~embedded ~name m dir
  | Keeper_context_store.Trace_metrics_logs ->
      let max_scroll =
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
          ~tab:Nav.Keeper_trace
      in
      let keeper_context =
        Keeper_context_store.move_logs_scroll
          ~keeper:name ~max_scroll
          ~delta m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Keeper_context_store.Trace_runtime ->
      let max_scroll =
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
          ~tab:Nav.Keeper_trace
      in
      let keeper_context =
        Keeper_context_store.move_runtime_trace_scroll
          ~keeper:name ~max_scroll
          ~delta m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Keeper_context_store.Trace_causal ->
      let max_scroll =
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
          ~tab:Nav.Keeper_trace
      in
      let keeper_context =
        Keeper_context_store.move_causal_waterfall_scroll
          ~keeper:name ~max_scroll
          ~delta m.keeper_context
      in
      ({ m with keeper_context }, [])

let identity_rows (m : Model.t) ~name =
  List.map Keeper_identity_rows.identity_row_of_entry
    (Keeper_identity_rows.keeper_identity_entries m ~name)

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
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded:(not (Model.is_zoomed_active m)) m ~name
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

let move_config ~name ~delta (m : Model.t) =
  let fallback_count =
    if Option.is_some (Fleet_state.find_keeper ~name m.fleet) then 5 else 0
  in
  let config =
    Config_store.move_keeper_selection ~lang:m.lang ~fallback_count ~delta m.config
  in
  ({ m with nav = { m.nav with keeper_detail_scroll_offset = 0 }; config }, [])

let move_identity ~delta ~embedded ~name (m : Model.t) (dir : Keymap.move_dir) =
  let rows = identity_rows m ~name in
  let max_scroll =
    Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
      ~tab:Nav.Keeper_identity
  in
  let keeper_context =
    match dir with
    | Keymap.Page_up | Keymap.Page_down ->
        Keeper_context_store.move_identity_scroll
          ~keeper:name ~max_scroll
          ~delta m.keeper_context
    | Keymap.Up | Keymap.Down | Keymap.Home
    | Keymap.End | Keymap.Left | Keymap.Right ->
        Keeper_context_store.move_identity_selection
          ~keeper:name ~rows ~max_scroll
          ~delta m.keeper_context
  in
  ({ m with keeper_context }, [])

(* The width the Facts Tree wraps at, and how many of its rows show. *)
let facts_tree_box ~embedded (m : Model.t) =
  let content_w, content_h =
    Chat_transcript.keeper_content_rect_size ~embedded ~model:m
  in
  let subbar_h = if content_h >= 4 then 1 else 0 in
  let pad_x = Pane_layout.card_pad_x m ~width:content_w in
  (max 1 (content_w - (2 * pad_x)), max 1 (content_h - subbar_h))

(* Moves the view and leaves the selected category. *)
let scroll_facts_tree ~delta ~embedded ~name (m : Model.t) =
  let width, body_h = facts_tree_box ~embedded m in
  let total =
    List.length
      (Memory_detail_lines.keeper_memory_subview_lines ~width ~name m.knowledge)
  in
  let keeper_detail_scroll_offset =
    Store_scroll.clamp_scroll
      ~max_scroll:(max 0 (total - body_h))
      (m.nav.keeper_detail_scroll_offset + delta)
  in
  { m with nav = { m.nav with keeper_detail_scroll_offset } }

(* [Up] and [Down] select the next category whose row is in view, and scroll a
   row at a time while none is: the facts of a category longer than the pane
   are read on the way to the next one. *)
let move_facts_tree ~delta ~embedded ~name (m : Model.t) (dir : Keymap.move_dir) =
  let scrolled () = scroll_facts_tree ~delta ~embedded ~name m in
  let width, body_h = facts_tree_box ~embedded m in
  let category_lines =
    Memory_detail_lines.facts_category_lines ~width ~name m.knowledge
  in
  let count = List.length category_lines in
  let select index (m : Model.t) =
    {
      m with
      knowledge =
        Knowledge_memory_store.move_facts_selection ~count
          ~delta:(index - m.knowledge.facts_selected_index)
          m.knowledge;
    }
  in
  let in_view () =
    let top =
      (scroll_facts_tree ~delta:0 ~embedded ~name m).nav.keeper_detail_scroll_offset
    in
    List.mapi (fun index line -> (index, line)) category_lines
    |> List.filter (fun (_, line) -> top <= line && line < top + body_h)
    |> List.map fst
  in
  let selected = Text_util.clamp_index count m.knowledge.facts_selected_index in
  let select_or_scroll = function
    | Some index -> select index m
    | None -> scrolled ()
  in
  let next =
    match dir with
    | Keymap.Page_up | Keymap.Page_down | Keymap.Left | Keymap.Right ->
        scrolled ()
    | (Keymap.Up | Keymap.Down | Keymap.Home | Keymap.End) when count = 0 ->
        scrolled ()
    | Keymap.Home -> select 0 (scrolled ())
    | Keymap.End -> select (count - 1) (scrolled ())
    | Keymap.Down ->
        select_or_scroll (List.find_opt (fun i -> i > selected) (in_view ()))
    | Keymap.Up ->
        select_or_scroll
          (List.find_opt (fun i -> i < selected) (List.rev (in_view ())))
  in
  (next, [])

let move_memory ~delta ~embedded ~name ~viewport_rows (m : Model.t)
    (dir : Keymap.move_dir) =
  match m.knowledge.keeper_memory_subview with
  | Knowledge_state.Kmem_facts_tree ->
      move_facts_tree ~delta ~embedded ~name m dir
  | Knowledge_state.Kmem_health | Knowledge_state.Kmem_journal ->
      let max_scroll =
        Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
          ~tab:Nav.Keeper_memory
      in
      let keeper_detail_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll
          (m.nav.keeper_detail_scroll_offset + delta)
      in
      ({ m with nav = { m.nav with keeper_detail_scroll_offset } }, [])
  | Knowledge_state.Kmem_diff_flow ->
    let has_matching_reading =
      match m.knowledge.memory_reading with
      | Some entry ->
          Knowledge_memory_reading.memory_reading_matches_scope
            ~keeper_opt:(Some name) entry
      | None -> false
    in
    if has_matching_reading then
      let max_scroll = Knowledge_scroll_limits.memory_reading_max_scroll m in
      let knowledge =
        Knowledge_memory_store.scroll_memory_reading ~max_scroll ~delta m.knowledge
      in
      ({ m with knowledge }, [])
    else (
      match m.knowledge.memory_view_mode with
      | Knowledge_state.View_evolution ->
          let knowledge =
            Knowledge_memory_store.move_memory_activity
              ~keeper:name ~viewport_rows
              ~delta m.knowledge
          in
          ({ m with knowledge }, [])
      | Knowledge_state.View_facts ->
          let knowledge =
            Knowledge_memory_store.move_memory_facts
              ~keeper:name ~viewport_rows
              ~delta m.knowledge
          in
          ({ m with knowledge }, [])
      | Knowledge_state.View_diff ->
          let max_scroll =
            Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m
              ~name ~tab:Nav.Keeper_memory
          in
          let keeper_detail_scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll
              (m.nav.keeper_detail_scroll_offset + delta)
          in
          let knowledge =
            Knowledge_memory_store.move_memory_diff_cursor ~delta m.knowledge
          in
          ( {
              m with
              nav = { m.nav with keeper_detail_scroll_offset };
              knowledge;
            }
          , [] ))

let move_roster ~delta ~viewport_rows (m : Model.t) =
  let prev_selected = m.fleet.selected_keeper in
  let fleet = Fleet_roster.move_selection ~viewport_rows ~delta m.fleet in
  let drafts =
    match fleet.selected_keeper with
    | Some name -> Drafts.set_active_keeper name m.drafts
    | None -> m.drafts
  in
  let selection_changed =
    not (Option.equal String.equal prev_selected fleet.selected_keeper)
  in
  let nav =
    if selection_changed then
      { m.nav with keeper_detail_scroll_offset = 0 }
    else m.nav
  in
  let knowledge =
    if selection_changed then
      Knowledge_memory_store.unpin_memory_diff_revs m.knowledge
    else m.knowledge
  in
  let keeper_context =
    if selection_changed then
      Keeper_context_store.clear_pinned_causal_turn_refs m.keeper_context
    else m.keeper_context
  in
  let next =
    { m with nav; fleet; drafts; knowledge; keeper_context }
    |> Nav_jump.sync_config_for_keeper_view
  in
  let cmds =
    if selection_changed then
      View_fetches.fetches_for_current_view next
    else []
  in
  (next, cmds)

let wheel_facts_tree ~delta ~pane_index (m : Model.t) =
  let zoomed_keeper = Model.is_zoomed_active m in
  let on_facts_tree =
    match m.knowledge.keeper_memory_subview with
    | Knowledge_state.Kmem_facts_tree -> true
    | Knowledge_state.Kmem_health | Knowledge_state.Kmem_journal
    | Knowledge_state.Kmem_diff_flow ->
        false
  in
  if
    on_facts_tree
    && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
    && (pane_index >= 1 || zoomed_keeper)
    && Option.is_none (Memory_diagram.active_diagram m)
  then
    Option.map
      (fun name -> scroll_facts_tree ~delta ~embedded:(not zoomed_keeper) ~name m)
      (Model.selected_keeper_name m)
  else None

let apply_move ~delta ~pane_index ~viewport_rows (m : Model.t) (dir : Keymap.move_dir) =
  if Option.is_some (Memory_diagram.active_diagram m) then
    let max_scroll = Knowledge_scroll_limits.memory_diagram_max_scroll m in
    let knowledge =
      Knowledge_memory_store.scroll_memory_diagram ~max_scroll ~delta m.knowledge
    in
    ({ m with knowledge }, [])
  else
    let zoomed_keeper = Model.is_zoomed_active m in
    if pane_index >= 1 || zoomed_keeper then
      let embedded = not zoomed_keeper in
      match Model.selected_keeper_name m with
      | None -> (m, [])
      | Some name -> (
          match m.fleet.keeper_dive_tab with
          | Nav.Keeper_chat ->
              let chat_delta = -delta in
              let max_scroll =
                Chat_transcript.max_scroll_for_model_in ~embedded ~model:m ~keeper:name
              in
              ( {
                  m with
                  fleet =
                    Fleet_transcript_view.move_chat_scroll ~max_scroll
                      ~delta:chat_delta m.fleet;
                }
              , [] )
          | Nav.Keeper_trace -> move_trace ~delta ~embedded ~name m dir
          | Nav.Keeper_config ->
              move_config ~name ~delta m
          | Nav.Keeper_identity ->
              move_identity ~delta ~embedded ~name m dir
          | Nav.Keeper_memory ->
              move_memory ~delta ~embedded ~name ~viewport_rows m dir
          | Nav.Keeper_work_sandbox ->
              let max_scroll =
                Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
                  ~tab:Nav.Keeper_work_sandbox
              in
              let keeper_detail_scroll_offset =
                Store_scroll.clamp_scroll ~max_scroll
                  (m.nav.keeper_detail_scroll_offset + delta)
              in
              ( { m with nav = { m.nav with keeper_detail_scroll_offset } }
              , [] )
          | Nav.Keeper_files ->
              let keeper_changes =
                Keeper_changes_store.move_selection ~keeper:name ~delta
                  m.keeper_changes
              in
              let max_scroll =
                Update_nav_scroll_limits.keeper_tab_max_scroll ~embedded m ~name
                  ~tab:Nav.Keeper_files
              in
              let sel =
                Keeper_changes_store.selected_index_for ~keeper:name
                  keeper_changes
              in
              let keeper_detail_scroll_offset =
                Store_scroll.clamp_scroll ~max_scroll
                  (if delta > 0 then
                     Int.max m.nav.keeper_detail_scroll_offset (sel - 4)
                   else Int.min m.nav.keeper_detail_scroll_offset sel)
              in
              ( {
                  m with
                  keeper_changes;
                  nav = { m.nav with keeper_detail_scroll_offset };
                }
              , [] ))
    else
      move_roster ~delta ~viewport_rows m
