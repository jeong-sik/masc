open Masc_tui_core
open Masc_tui_keymap

let apply_mouse ~now (m : Model.t) (ev : Keymap.Input.mouse_event) =
  let machine_view_active = Option.is_some (Model.active_machine_view m) in
  let m =
    let m =
      if m.account.clear_token_armed then
        { m with account = Account_store.disarm_clear_token m.account }
      else m
    in
    if Option.is_some m.personal_keepers.delete_armed_conv_id then
      {
        m with
        personal_keepers =
          Personal_keepers_store.disarm_delete m.personal_keepers;
      }
    else m
  in
  if
    Model.is_too_small_viewport m.viewport
    || (Model.equal_breakpoint m.breakpoint Model.Micro
        && Option.is_none m.nav.overlay)
  then (m, [])
  else
    let cancel_edit (m : Model.t) =
      if Config_store.is_editing_field m.config then
        { m with config = Config_store.cancel_edit_field m.config }
      else m
    in
    let apply_left_press (m : Model.t) (gx : int) (gy : int) =
      if
        Option.is_some m.nav.overlay
        || Model.equal_breakpoint m.breakpoint Model.Micro
      then (m, [])
      else
        let m = m |> cancel_edit |> Armed_actions.disarm_keeper_stop in
        (* 1. Top Rail clickable [b] Menu toggle at cols 1..4, row 0 *)
        if gy = 0 && gx >= 1 && gx <= 4 then
          Update_actions.execute_action ~now m Keymap.Toggle_sidebar
        else
          match Pane_layout.sidebar_rect m with
          | Some sr when Rect.contains sr ~x:gx ~y:gy ->
              let inner =
                Rect.make ~x:(sr.x + 1) ~y:(sr.y + 1)
                  ~w:(Int.max 0 (sr.w - 2))
                  ~h:(Int.max 0 (sr.h - 2))
              in
              if gy >= inner.y && gy < Rect.bottom inner then
                let effective_cursor =
                  if Sidebar_layout.sidebar_has_focus m then m.nav.sidebar_cursor
                  else Nav.menu_item_index (Sidebar_layout.active_menu_target m)
                in
                let start =
                  Sidebar_layout.sidebar_viewport_start ~inner_h:inner.h
                    ~scroll:m.nav.sidebar_scroll ~cursor:effective_cursor
                in
                if
                  Sidebar_layout.sidebar_has_below_overflow ~inner_h:inner.h ~start
                  && gy = Rect.bottom inner - 1
                then
                  let total_rows = List.length Sidebar_layout.sidebar_visual_rows in
                  let max_scroll = Int.max 0 (total_rows - inner.h) in
                  let step = Int.max 4 (inner.h / 2) in
                  let sidebar_scroll =
                    Store_scroll.clamp_scroll ~max_scroll (start + step)
                  in
                  let m_focused = Nav_sidebar.enter_sidebar_focus m in
                  let next_cursor =
                    if sidebar_scroll >= max_scroll then
                      let rec last_item acc = function
                        | [] -> acc
                        | Sidebar_layout.Sidebar_item { index; _ } :: rest ->
                            last_item index rest
                        | Sidebar_layout.Sidebar_section _ :: rest -> last_item acc rest
                      in
                      last_item m_focused.nav.sidebar_cursor
                        Sidebar_layout.sidebar_visual_rows
                    else
                      let min_vis_idx = sidebar_scroll + 1 in
                      let rec first_item_from idx = function
                        | [] -> m_focused.nav.sidebar_cursor
                        | Sidebar_layout.Sidebar_item { index; _ } :: _
                          when idx >= min_vis_idx ->
                            index
                        | (Sidebar_layout.Sidebar_section _ | Sidebar_layout.Sidebar_item _)
                          :: rest ->
                            first_item_from (idx + 1) rest
                      in
                      first_item_from 0 Sidebar_layout.sidebar_visual_rows
                  in
                  ( {
                      m_focused with
                      nav =
                        {
                          m_focused.nav with
                          sidebar_cursor = next_cursor;
                          sidebar_scroll;
                        };
                    }
                  , [] )
                else
                  let vis_idx = start + (gy - inner.y) in
                  match List.nth_opt Sidebar_layout.sidebar_visual_rows vis_idx with
                  | Some (Sidebar_layout.Sidebar_item { index; item }) ->
                      let m_sel =
                        {
                          m with
                          nav =
                            {
                              m.nav with
                              sidebar_cursor = index;
                              sidebar_scroll = start;
                            };
                        }
                      in
                      Nav_open.navigate_menu_target ~keep_sidebar_focus:false
                        m_sel item.target
                  | Some (Sidebar_layout.Sidebar_section _) | None ->
                      (Nav_sidebar.enter_sidebar_focus m, [])
              else (Nav_sidebar.enter_sidebar_focus m, [])
          | Some _ | None ->
              if Sidebar_layout.sidebar_drawer_open m then
                (Nav_sidebar.exit_sidebar_focus m, [])
              else
                let body_r = Pane_layout.body_rect m in
                if Rect.contains body_r ~x:gx ~y:gy then
                  let m0 =
                    let exited = Nav_sidebar.exit_sidebar_focus m in
                    {
                      exited with
                      nav = { exited.nav with filter_focused = false };
                      drafts = Drafts.set_focus false m.drafts;
                    }
                  in
                  let panes = Pane_layout.focusable_pane_count m0 in
                  let rects = Pane_layout.pane_rects m0 in
                  let hit_pane =
                    let rec find i = function
                      | [] -> None
                      | r :: rest ->
                          if Rect.contains r ~x:gx ~y:gy then Some i
                          else find (i + 1) rest
                    in
                    find 0 rects
                  in
                  let next_pane =
                    match hit_pane with
                    | Some idx -> Int.min (Int.max 0 (panes - 1)) idx
                    | None ->
                        if panes <= 1 || body_r.w <= 0 then 0
                        else if gx < body_r.x + (body_r.w / 2) then 0
                        else Int.min (panes - 1) 1
                  in
                  ( Nav_clamp.clamp_for_pane
                      { m0 with nav = { m0.nav with pane_index = next_pane } }
                  , [] )
                else
                  match Pane_layout.composer_rect m with
                  | Some cr when Rect.contains cr ~x:gx ~y:gy ->
                      let m0 = Nav_sidebar.exit_sidebar_focus m in
                      ( {
                          m0 with
                          nav = { m0.nav with filter_focused = false };
                          drafts = Drafts.set_focus true m0.drafts;
                        }
                      , [] )
                  | Some _ | None -> (m, [])
    in
    match ev with
    | (Keymap.Input.Left_press { col; row } | Keymap.Input.Wheel { col; row; _ })
      when machine_view_active
           && not
                (Option.fold ~none:false
                   ~some:(fun r -> Rect.contains r ~x:(col - 1) ~y:(row - 1))
                   (Pane_layout.sidebar_rect m)) ->
        (m, [])
    | (Keymap.Input.Left_drag _ | Keymap.Input.Left_release _) when machine_view_active ->
        (m, [])
    | Keymap.Input.Wheel { dir; col; row } -> (
        let m = m |> Armed_actions.disarm_keeper_stop |> Mouse_selection.clear_mouse_selection in
        let gx = col - 1 in
        let gy = row - 1 in
        let move_dir =
          match dir with
          | Keymap.Input.Wheel_up -> Keymap.Up
          | Keymap.Input.Wheel_down -> Keymap.Down
        in
        let over_sidebar =
          Option.is_none m.nav.overlay
          &&
          match Pane_layout.sidebar_rect m with
          | Some sr -> Rect.contains sr ~x:gx ~y:gy
          | None -> false
        in
        if over_sidebar then
          (* Sidebar mouse wheel only scrolls the sidebar viewport — never
             navigates workspaces or closes the active inspector. *)
          let inner_h =
            match Pane_layout.sidebar_rect m with
            | Some sr -> Int.max 1 (sr.h - 2)
            | None -> 10
          in
          let total_rows = List.length Sidebar_layout.sidebar_visual_rows in
          let max_scroll = Int.max 0 (total_rows - inner_h) in
          let delta =
            match dir with
            | Keymap.Input.Wheel_up -> -2
            | Keymap.Input.Wheel_down -> 2
          in
          let sidebar_scroll =
            Store_scroll.clamp_scroll ~max_scroll (m.nav.sidebar_scroll + delta)
          in
          ({ m with nav = { m.nav with sidebar_scroll } }, [])
        else
          let m_target =
            if Sidebar_layout.sidebar_has_focus m then Nav_sidebar.exit_sidebar_focus m
            else m
          in
          let m_base = cancel_edit m_target in
          let hit_pane =
            if Option.is_some m_base.nav.overlay then None
            else
              let rects = Pane_layout.pane_rects m_base in
              let n = Pane_layout.focusable_pane_count m_base in
              let rec find i = function
                | [] -> None
                | r :: rest ->
                    if i < n && Rect.contains r ~x:gx ~y:gy then Some i
                    else find (i + 1) rest
              in
              find 0 rects
          in
          match hit_pane with
          | Some idx when not (Int.equal idx m_base.nav.pane_index) ->
              let orig_pane = m_base.nav.pane_index in
              let m_scrolled, cmds =
                Update_actions.execute_action ~now
                  { m_base with nav = { m_base.nav with pane_index = idx } }
                  (Keymap.Move move_dir)
              in
              let same_view =
                Nav.equal_workspace m_scrolled.nav.workspace m_base.nav.workspace
                && Option.equal Nav.equal_overlay m_scrolled.nav.overlay
                     m_base.nav.overlay
                && Option.equal Nav.equal_inspector m_scrolled.nav.inspector
                     m_base.nav.inspector
              in
              let m_final =
                if same_view then
                  let max_p =
                    Int.max 0 (Pane_layout.focusable_pane_count m_scrolled - 1)
                  in
                  let restored = Int.max 0 (Int.min max_p orig_pane) in
                  {
                    m_scrolled with
                    nav = { m_scrolled.nav with pane_index = restored };
                  }
                else m_scrolled
              in
              (m_final, cmds)
          | Some _ | None ->
              Update_actions.execute_action ~now m_base (Keymap.Move move_dir))
    | Keymap.Input.Left_press { col; row } -> (
        if
          Option.is_some m.nav.overlay
          || Model.equal_breakpoint m.breakpoint Model.Micro
        then (m, [])
        else
          let gx = col - 1 in
          let gy = row - 1 in
          let same_view (m1 : Model.t) (m2 : Model.t) =
            Nav.equal_workspace m1.nav.workspace m2.nav.workspace
            && Option.equal Nav.equal_inspector m1.nav.inspector m2.nav.inspector
            && Option.equal Nav.equal_overlay m1.nav.overlay m2.nav.overlay
            && Option.equal Bool.equal m1.nav.sidebar_open m2.nav.sidebar_open
            && Bool.equal m1.nav.sidebar_focused m2.nav.sidebar_focused
            && Int.equal m1.nav.pane_index m2.nav.pane_index
          in
          let m_nav, cmds = apply_left_press m gx gy in
          (* Keep click semantics identical to before: the press navigates
             immediately. A drag then selects on top, unless the press
             itself switched views (stale coords would extract wrong text). *)
          if same_view m m_nav then
            (Mouse_selection.begin_mouse_selection ~x:gx ~y:gy m_nav, cmds)
          else (Mouse_selection.clear_mouse_selection m_nav, cmds))
    | Keymap.Input.Left_drag { col; row } -> (
        (Mouse_selection.extend_mouse_selection ~x:(col - 1) ~y:(row - 1) m, []))
    | Keymap.Input.Left_release { col; row } -> (
        match m.mouse_selection with
        | Model.Dragging _ ->
            let m1 =
              Mouse_selection.extend_mouse_selection ~x:(col - 1) ~y:(row - 1) m
            in
            (match m1.mouse_selection with
            | Model.Dragging { anchor; cursor } ->
                if Mouse_selection.equal_cell_pos anchor cursor then
                  (Mouse_selection.clear_mouse_selection m1, [])
                else (Mouse_selection.settle_mouse_selection m1, [])
            | Model.No_selection | Model.Settled _ -> (m1, []))
        | Model.Settled _ | Model.No_selection -> (m, []))
