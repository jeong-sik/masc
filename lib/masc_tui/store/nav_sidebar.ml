open Masc_tui_core

let clear_btw_if_leaving (m : Model.t) drafts =
  if Option.exists (Nav.equal_overlay (Nav.Inline_action Nav.Btw_query)) m.nav.overlay then
    Drafts.clear_btw drafts
  else drafts

let close_drawer_if_floating (m : Model.t) =
  if Sidebar_layout.sidebar_drawer_open m then None else m.nav.sidebar_open

let exit_sidebar_focus (m : Model.t) =
  {
    m with
    nav =
      {
        m.nav with
        sidebar_focused = false;
        sidebar_open = close_drawer_if_floating m;
      };
  }

let sidebar_inner_height (m : Model.t) =
  match Pane_layout.sidebar_rect m with
  | Some sr -> Int.max 1 (sr.h - 2)
  | None -> Int.max 1 (Pane_layout.inner_body_height m - 2)

let enter_sidebar_focus (m : Model.t) =
  let cursor = Nav.menu_item_index (Sidebar_layout.active_menu_target m) in
  let inner_h = sidebar_inner_height m in
  let rows =
    Sidebar_layout.sidebar_visual_rows_for
      ~collapsed:m.nav.collapsed_sidebar_sections
  in
  let scroll =
    Sidebar_layout.sidebar_viewport_start_for ~rows ~inner_h
      ~scroll:m.nav.sidebar_scroll ~cursor
  in
  {
    m with
    nav =
      {
        m.nav with
        overlay = None;
        filter_focused = false;
        sidebar_focused = true;
        sidebar_cursor = cursor;
        sidebar_scroll = scroll;
      };
    drafts = m.drafts |> Drafts.set_focus false |> clear_btw_if_leaving m;
    config = Config_store.cancel_edit_field m.config;
    inline_modal = None;
    ask_modal =
      (if Pane_layout.has_preserved_ask_return m.nav then m.ask_modal else None);
  }
