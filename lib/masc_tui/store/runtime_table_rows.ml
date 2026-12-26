open Masc_tui_core

(* What a two-card screen draws inside the card of [pane]. *)
let card_content ~bp ~pane (panes : Pane_split.t) =
  Surface_frame.ui_card_inner (if pane = 1 then panes.detail else panes.list)
  |> Surface_frame.ui_pad_content ~bp

let addons_browser ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.addons ~bp (Surface_frame.ui_body_rect m) m in
  let rows = Surface_frame.table_rows ~bp in
  if rt.addon_catalog_mode then
    rows
      (Surface_frame.ui_card_inner panes.list)
      Runtime_table_columns.addon_packages
  else if pane = 0 then
    let list, _ =
      Runtime_panes.addon_instances (Surface_frame.ui_card_inner panes.list) rt
    in
    rows list Runtime_table_columns.addon_instances
  else
    let inside = Runtime_panes.browser (Surface_frame.ui_card_inner panes.detail) rt in
    match rt.browser_right_focus with
    | `Clients -> rows inside.clients Runtime_table_columns.browser_clients
    | `Tabs -> rows inside.tabs Runtime_table_columns.browser_tabs

let tools_usage ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  match rt.tools_subview with
  (* These scroll without a selection. *)
  | Runtime_state.Tools_usage_calls | Runtime_state.Tools_quality_gate -> 0
  | Runtime_state.Tools_catalog_tree ->
      let _, body = Pane_split.under_bar br in
      max 1 ((Surface_frame.ui_card_inner body).h - 2)
  | Runtime_state.Tools_keeper_skills ->
      let content = card_content ~bp ~pane (Runtime_panes.keeper_skills ~bp br m) in
      Option.fold (Observed.to_option rt.skills) ~none:0 ~some:(fun found ->
          (Runtime_panes.skills content found).list.h)
  | Runtime_state.Tools_prompts_presets ->
      let c = card_content ~bp ~pane (Runtime_panes.prompts_presets ~bp br m) in
      max 1 (c.h - 2)
