open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

let two rect = function [ a; b ] -> (a, b) | _ -> (rect, Rect.empty)

let addons ~bp = Pane_split.tab ~bp ~beside:0.52 ~over:0.50

let addon_instances (inner : Rect.t) rt =
  let detail_rows =
    if Option.is_none (Runtime_addons_store.selected_addon_instance rt) then 0
    else if inner.h >= 12 then 5
    else if inner.h >= 10 then 4
    else 0
  in
  Rect.split_v inner ~top_h:(inner.h - detail_rows)

type browser = {
  clients : Rect.t;
  issues : Rect.t;
  heading : Rect.t;
  tabs : Rect.t;
}

let browser (inner : Rect.t) (rt : Runtime_state.t) =
  let found =
    match Observed.to_option rt.browser_lane with
    | Some lane -> List.length lane.issues
    | None -> 0
  in
  let issue_rows = if inner.h >= 12 then Int.min 3 found else 0 in
  let table_rows = Int.max 0 (inner.h - issue_rows) in
  let clients, below =
    Rect.split_v inner ~top_h:(Int.min table_rows (Int.max 4 (table_rows * 45 / 100)))
  in
  let issues, below = Rect.split_v below ~top_h:issue_rows in
  let heading, tabs = Rect.split_v below ~top_h:1 in
  { clients; issues; heading; tabs }

type connectors = {
  list : Rect.t;
  bindings : Rect.t;
  detail : Rect.t;
}

let connector_card_min_h = 5

let connectors ~bp rect (m : Model.t) =
  let left, detail = Pane_split.list_and_detail ~bp ~beside:0.50 ~over:0.52 rect m in
  let fits_both = left.h > 2 * connector_card_min_h in
  let list, bindings =
    if fits_both then
      let items = List.length (Runtime_connectors_store.filtered_connectors m.runtime) in
      let list_h =
        Layout.adaptive_list_height ~items ~min_h:connector_card_min_h
          ~max_h:(Int.max connector_card_min_h (left.h / 2))
          ()
      in
      two left (Layout.split_v_bp bp left [ Layout.Fixed list_h; Layout.Flex 1 ])
    else if m.nav.pane_index = 1 then (Rect.empty, left)
    else (left, Rect.empty)
  in
  { list; bindings; detail }

type bindings = {
  gateway : Rect.t;
  body : Rect.t;
  id : Rect.t;
  stance : Rect.t;
}

(* The header of the table, the rule under it and one row. *)
let bindings_min_rows = 3

let connector_bindings (inner : Rect.t) connector =
  let gateway, (rest : Rect.t) =
    let lines = List.length (Runtime_connectors_store.gateway_lines connector) in
    Rect.split_v inner ~top_h:(Int.min lines (inner.h - bindings_min_rows))
  in
  let about_rows =
    match Runtime_connectors_store.connector_bindings connector with
    | _ :: _ when rest.h >= bindings_min_rows + 2 -> 2
    | _ :: _ | [] -> 0
  in
  let body, about = Rect.split_v rest ~top_h:(rest.h - about_rows) in
  let id, stance = Rect.split_v about ~top_h:1 in
  { gateway; body; id; stance }

let mcp_clients (inner : Rect.t) =
  let summary_rows = if inner.h >= 8 then 3 else 0 in
  Rect.split_v inner ~top_h:(inner.h - summary_rows)

let keeper_skills ~bp = Pane_split.tab ~bp ~beside:0.52 ~over:0.50

type skills = {
  state : Rect.t;
  rejected : Rect.t;
  shadowed : Rect.t;
  heading : Rect.t;
  list : Rect.t;
}

let skills (content : Rect.t) (found : Wire_skills.skills_snapshot) =
  let row_if shown rect = Rect.split_v rect ~top_h:(if shown then 1 else 0) in
  let state, rest = row_if true content in
  let rejected, rest = row_if (found.rejections <> []) rest in
  let shadowed, rest = row_if (found.shadows <> []) rest in
  let _, rest = row_if (content.h >= 8) rest in
  let heading, list = row_if true rest in
  { state; rejected; shadowed; heading; list }

let quality_gate ~bp = Pane_split.tab ~bp ~beside:0.52 ~over:0.50
let prompts_presets ~bp = Pane_split.tab ~bp ~beside:0.46 ~over:0.48

type usage = {
  totals : Rect.t;
  charts : Rect.t;
  buckets : Rect.t;
  failures : Rect.t;
}

let usage ~bp rect m =
  let totals, (body : Rect.t) = Pane_split.under_bar rect in
  let charts, (tables : Rect.t) =
    let over_tables h =
      two body (Layout.split_v_bp bp body [ Layout.Fixed h; Layout.Flex 1 ])
    in
    if body.h >= 22 then over_tables 9
    else if body.h >= 14 then over_tables 6
    else (Rect.empty, body)
  in
  let buckets, failures =
    if tables.w >= 86 then
      let ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:tables.w ~base:0.62 m
      in
      two tables
        (Layout.split_h_bp bp tables [ Layout.Ratio ratio; Layout.Flex 1 ])
    else (tables, Rect.empty)
  in
  { totals; charts; buckets; failures }

type spend = {
  totals : Rect.t;
  charts : Rect.t;
  table : Rect.t;
}

let spend ~bp (rect : Rect.t) =
  let totals_h = if rect.h >= 24 then 4 else 3 in
  let charts_ratio = if rect.h >= 34 then 0.48 else 0.44 in
  match
    Layout.split_v_bp bp rect
      [ Layout.Fixed totals_h; Layout.Ratio charts_ratio; Layout.Flex 1 ]
  with
  | [ totals; charts; table ] -> { totals; charts; table }
  | _ -> { totals = Rect.empty; charts = rect; table = Rect.empty }

let inspected_tool ~bp (rect : Rect.t) =
  let about_h =
    if rect.h >= 24 then Int.min 14 (rect.h * 45 / 100)
    else if rect.h >= 20 then 9
    else 6
  in
  two rect (Layout.split_v_bp bp rect [ Layout.Fixed about_h; Layout.Flex 1 ])

let in_focus_order ~bp rect (m : Model.t) =
  let both (panes : Pane_split.t) = [ panes.list; panes.detail ] in
  match m.runtime.active_tab with
  | Nav.Runtime_models | Nav.Runtime_efficiency_spend | Nav.Runtime_job_runs ->
      [ rect ]
  | Nav.Runtime_connectors ->
      let { list; bindings; detail } = connectors ~bp rect m in
      [ list; bindings; detail ]
  | Nav.Runtime_addons_browser -> both (addons ~bp rect m)
  | Nav.Runtime_tools_usage -> (
      match m.runtime.tools_subview with
      | Runtime_state.Tools_keeper_skills -> both (keeper_skills ~bp rect m)
      | Runtime_state.Tools_quality_gate -> both (quality_gate ~bp rect m)
      | Runtime_state.Tools_prompts_presets -> both (prompts_presets ~bp rect m)
      | Runtime_state.Tools_usage_calls | Runtime_state.Tools_catalog_tree ->
          [ rect ])
