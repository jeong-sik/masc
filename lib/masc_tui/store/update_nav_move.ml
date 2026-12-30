open Masc_tui_core
open Masc_tui_keymap

let move_sidebar (m : Model.t) (dir : Keymap.move_dir) =
  let n = List.length Nav.all_menu_items in
  if n <= 0 then (m, [])
  else
    let next_cursor =
      match dir with
      | Keymap.Up -> Text_util.clamp_index n (m.nav.sidebar_cursor - 1)
      | Keymap.Down -> Text_util.clamp_index n (m.nav.sidebar_cursor + 1)
      | Keymap.Page_up -> Text_util.clamp_index n (m.nav.sidebar_cursor - 6)
      | Keymap.Page_down -> Text_util.clamp_index n (m.nav.sidebar_cursor + 6)
      | Keymap.Home -> 0
      | Keymap.End -> n - 1
      | Keymap.Left | Keymap.Right -> Text_util.clamp_index n m.nav.sidebar_cursor
    in
    let inner_h = Nav_sidebar.sidebar_inner_height m in
    let rows =
      Sidebar_layout.sidebar_visual_rows_for
        ~collapsed:m.nav.collapsed_sidebar_sections
    in
    let scroll =
      Sidebar_layout.sidebar_viewport_start_for ~rows ~inner_h
        ~scroll:m.nav.sidebar_scroll ~cursor:next_cursor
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

(* Home and End go past either end; what moves holds itself to its own range. *)
let move_delta = function
  | Keymap.Up -> -1
  | Keymap.Down -> 1
  | Keymap.Page_up -> -10
  | Keymap.Page_down -> 10
  | Keymap.Home -> -Store_scroll.past_the_end
  | Keymap.End -> Store_scroll.past_the_end
  | Keymap.Left | Keymap.Right -> 0

let move_pulse ~delta ~viewport_rows (m : Model.t) =
  match Model.active_pulse_pane m with
  | Model.Pulse_attention ->
      let attention = Attention.move_triage ~viewport_rows ~delta m.attention in
      ({ m with attention }, [])
  | Model.Pulse_companies ->
      let fleet = Fleet_roster.move_company_selection ~viewport_rows ~delta m.fleet in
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
      let knowledge = Knowledge_board_store.move_pulse_thread ~delta m.knowledge in
      ({ m with knowledge }, [])

(* The draft takes the keys that move along a line; a page key scrolls the
   Keeper chat behind it when that is what is shown. *)
let move_in_composer (m : Model.t) dir =
  let is_page_scroll =
    match dir with
    | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Up | Keymap.Down | Keymap.Left | Keymap.Right | Keymap.Home | Keymap.End -> false
  in
  if not is_page_scroll then
    let drafts =
      match dir with
      | Keymap.Left -> Drafts.edit (Move Left) m.drafts
      | Keymap.Right -> Drafts.edit (Move Right) m.drafts
      | Keymap.Home -> Drafts.edit (Move Line_start) m.drafts
      | Keymap.End -> Drafts.edit (Move Line_end) m.drafts
      | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down -> m.drafts
    in
    ({ m with drafts }, [])
  else
    let chat_delta = -(move_delta dir) in
    match Model.active_inspector m with
    | None
      when Nav.equal_workspace m.nav.workspace Nav.Keepers
           && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
           && (Pane_layout.focusable_pane_count m >= 2 || Model.is_zoomed_active m) -> (
        let embedded = not (Model.is_zoomed_active m) in
        match Model.selected_keeper_name m with
        | Some name ->
            let max_scroll =
              Chat_transcript.max_scroll_for_model_in ~embedded ~model:m ~keeper:name
            in
            ( { m with
                fleet =
                  Fleet_transcript_view.move_chat_scroll ~max_scroll ~delta:chat_delta m.fleet }
            , [] )
        | None -> (m, []))
    | Some _ | None -> (m, [])

(* Right on the sidebar opens the item under the cursor, or steps into its
   panes when that is the surface already shown. *)
let enter_from_sidebar (m : Model.t) =
  match Nav.menu_item_of_index m.nav.sidebar_cursor with
  | Some it
    when (not (Nav.is_overlay_menu_target it.target))
         && not (Nav.equal_menu_target it.target (Sidebar_layout.active_menu_target m)) ->
      Nav_open.activate_sidebar_cursor m
  | Some it ->
      let base = Nav_sidebar.exit_sidebar_focus m in
      let target_pane =
        match it.target with
        | Nav.Menu_keeper_tab _
          when Option.is_none (Model.active_inspector base)
               && (not base.nav.zoomed)
               && Pane_layout.focusable_pane_count base >= 2 ->
            if base.nav.pane_index >= 1 then base.nav.pane_index else 0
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
      ( Nav_clamp.clamp_for_pane
          { base with nav = { base.nav with pane_index = target_pane } }
      , [] )
  | None ->
      let base = Nav_sidebar.exit_sidebar_focus m in
      (Nav_clamp.clamp_for_pane { base with nav = { base.nav with pane_index = 0 } }, [])

let step_spatial_pane (m : Model.t) next_pane =
  let next =
    Nav_clamp.clamp_for_pane { m with nav = { m.nav with pane_index = next_pane } }
    |> Nav_jump.sync_config_for_keeper_view
  in
  let cmds =
    if not (Config_store.equal_config_target m.config.target next.config.target) then
      View_fetches.fetches_for_current_view next
    else []
  in
  (next, cmds)

let move_inspector ~delta (active : Nav.inspector) (m : Model.t) =
  match active with
  | Nav.Verification_inspector _ -> Update_nav_move_work.move_focused_dive ~delta m
  | Nav.Tool_inspector tool_name ->
      if m.nav.pane_index = 1 then
        let bp = Surface_frame.ui_bp m in
        let br = Surface_frame.ui_body_rect m in
        let _, series_rect = Runtime_panes.inspected_tool ~bp br in
        let buckets_n =
          Tool_usage.bucket_count (Runtime_tools_store.tool_detail ~name:tool_name m.runtime)
        in
        let max_scroll =
          Runtime_scroll_limits.tool_series_buckets_max_scroll ~bp ~model:m ~rect:series_rect
            ~buckets_n
        in
        let scroll_offset =
          Store_scroll.clamp_scroll ~max_scroll (m.runtime.scroll_offset + delta)
        in
        ({ m with runtime = { m.runtime with scroll_offset } }, [])
      else
        Nav_scroll.inspector ~delta m
          ~max_scroll:(Update_nav_scroll_limits.tool_inspector_max_scroll ~tool_name m)
  | Nav.Skill_inspector reference ->
      Nav_scroll.inspector ~delta m
        ~max_scroll:(Update_nav_scroll_limits.skill_inspector_max_scroll ~reference m)
  | Nav.Exact_run_inspector run_id ->
      Nav_scroll.inspector ~delta m
        ~max_scroll:(Update_nav_scroll_limits.exact_run_inspector_max_scroll ~run_id m)
  | Nav.File_inspector peek ->
      Nav_scroll.inspector ~delta m
        ~max_scroll:(Update_nav_scroll_limits.file_inspector_max_scroll peek m)

let move_workspace ~bypass_composer ~delta ~viewport_rows (m : Model.t) dir =
  match m.nav.workspace with
  | Nav.Pulse ->
      if
        bypass_composer
        && Drafts.is_focused m.drafts
        &&
        match Model.active_pulse_pane m with
        | Model.Pulse_companies -> true
        | Model.Pulse_attention | Model.Pulse_goals | Model.Pulse_world -> false
      then (m, [])
      else move_pulse ~delta ~viewport_rows m
  | Nav.Keepers ->
      if
        bypass_composer
        && Drafts.is_focused m.drafts
        && Option.is_none (Memory_diagram.active_diagram m)
        && (not (Model.is_zoomed_active m))
        && m.nav.pane_index <= 0
      then (m, [])
      else
        Update_nav_move_keepers.apply_move ~delta ~pane_index:m.nav.pane_index
          ~viewport_rows m dir
  | Nav.Work -> Update_nav_move_work.apply_move ~delta m dir
  | Nav.Knowledge -> Update_nav_move_knowledge.apply_move ~delta m
  | Nav.Runtime -> Update_nav_move_runtime.apply_move ~delta m
  | Nav.Infra -> Update_nav_move_infra.apply_move ~delta m

let apply_move ?(bypass_composer = false) (m : Model.t) dir =
  let allow_in_filter =
    match dir with
    | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down -> true
    | Keymap.Left | Keymap.Right | Keymap.Home | Keymap.End -> false
  in
  if m.nav.filter_focused && not allow_in_filter then (m, [])
  else if
    (not bypass_composer)
    && Option.is_none m.nav.overlay
    && Drafts.is_focused m.drafts
  then move_in_composer m dir
  else
    let delta = move_delta dir in
    match m.nav.overlay with
    | Some overlay -> Update_nav_move_overlay.apply_move ~delta overlay m dir
    | None ->
        if Sidebar_layout.sidebar_has_focus m then
          match dir with
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End ->
              move_sidebar m dir
          | Keymap.Right -> enter_from_sidebar m
          | Keymap.Left -> (m, [])
        else (
          match dir with
          | Keymap.Left ->
              if m.nav.pane_index > 0 then step_spatial_pane m (m.nav.pane_index - 1)
              else if Sidebar_layout.sidebar_visible m then
                (Nav_sidebar.enter_sidebar_focus m, [])
              else (m, [])
          | Keymap.Right ->
              let n = Pane_layout.focusable_pane_count m in
              if m.nav.pane_index + 1 < n then step_spatial_pane m (m.nav.pane_index + 1)
              else (m, [])
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
          | Keymap.Home | Keymap.End -> (
              match Model.active_inspector m with
              | Some active -> move_inspector ~delta active m
              | None ->
                  let viewport_rows = Surface_frame.estimated_viewport_rows m in
                  move_workspace ~bypass_composer ~delta ~viewport_rows m dir))

let apply_wheel (m : Model.t) dir =
  let reaches_keepers =
    Option.is_none m.nav.overlay
    && (not (Sidebar_layout.sidebar_has_focus m))
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && Option.is_none (Pane_focus.personal_memory_in_front m)
  in
  if reaches_keepers then
    Update_nav_move_keepers.wheel_facts_tree ~delta:(move_delta dir)
      ~pane_index:m.nav.pane_index m
  else None
