open Masc_tui_core

(* What a two-card screen draws inside the card of [pane]. *)
let card_content ~bp ~pane (panes : Pane_split.t) =
  Surface_frame.ui_card_inner (if pane = 1 then panes.detail else panes.list)
  |> Surface_frame.ui_pad_content ~bp

let connectors ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.connectors ~bp (Surface_frame.ui_body_rect m) m in
  let rows = Surface_frame.table_rows ~bp in
  if pane = 0 then
    rows (Surface_frame.ui_card_inner panes.list) Runtime_table_columns.connectors
  else if pane = 1 then
    match Runtime_connectors_store.selected_connector rt with
    | None -> 0
    | Some connector ->
        let card = Surface_frame.ui_card_inner panes.bindings in
        rows
          (Runtime_panes.connector_bindings card connector).body
          Runtime_table_columns.connector_bindings
  else
    let list, _ = Runtime_panes.mcp_clients (Surface_frame.ui_card_inner panes.detail) in
    rows list Runtime_table_columns.mcp_clients

let keeper_spend (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let { Runtime_panes.table; _ } = Runtime_panes.spend ~bp (Surface_frame.ui_body_rect m) in
  Surface_frame.table_rows ~bp
    (Surface_frame.ui_card_inner table)
    Runtime_table_columns.keeper_spend

let addons_browser ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.addons ~bp (Surface_frame.ui_body_rect m) m in
  let rows = Surface_frame.table_rows ~bp in
  match rt.addon_view with
  | Catalog -> rows (Surface_frame.ui_card_inner panes.list) Runtime_table_columns.addon_packages
  | Browser when pane = 1 ->
      let inside = Runtime_panes.browser (Surface_frame.ui_card_inner panes.detail) rt in
      (match rt.browser_right_focus with
       | `Clients -> rows inside.clients Runtime_table_columns.browser_clients
       | `Tabs -> rows inside.tabs Runtime_table_columns.browser_tabs)
  | Installations | Logs _ | History | Browser ->
      if pane = 0 then rows (Surface_frame.ui_card_inner panes.list) Runtime_table_columns.addon_instances
      else (card_content ~bp ~pane panes).h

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

let shown ~pane (rt : Runtime_state.t) m =
  match rt.active_tab with
  | Nav.Runtime_connectors -> connectors ~pane rt m
  | Nav.Runtime_efficiency_spend -> keeper_spend m
  | Nav.Runtime_addons_browser -> addons_browser ~pane rt m
  | Nav.Runtime_tools_usage -> tools_usage ~pane rt m
  (* No scroll of these follows a selection. *)
  | Nav.Runtime_models | Nav.Runtime_job_runs -> 0
