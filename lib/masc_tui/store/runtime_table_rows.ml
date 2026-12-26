open Masc_tui_core

let table_data_rows ~bp ~rect columns =
  max 1
    (Masc_tui_ui.Table.data_rows
       ~col_gap:(Masc_tui_ui.Layout.table_col_gap bp)
       ~rect columns)

let column ~id ~priority ~min_width ?max_width ~weight ~align () : Masc_tui_ui.Table.column =
  { id; header = Say.literal id; priority; min_width; max_width; weight; align }

(* What a two-card screen draws inside the card of [pane]. *)
let card_content ~bp ~pane (panes : Pane_split.t) =
  Surface_frame.ui_card_inner (if pane = 1 then panes.detail else panes.list)
  |> Surface_frame.ui_pad_content ~bp

let addons_browser ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let panes = Runtime_panes.addons ~bp (Surface_frame.ui_body_rect m) m in
  if pane = 0 then
    let left_inner = Surface_frame.ui_card_inner panes.list in
    let detail_h =
      if
        left_inner.h >= 10
        && Option.is_some (Runtime_addons_store.selected_addon_instance rt)
      then 4
      else 0
    in
    let tbl_rect =
      Rect.make ~x:left_inner.x ~y:left_inner.y
        ~w:left_inner.w
        ~h:(max 0 (left_inner.h - detail_h))
    in
    table_data_rows ~bp ~rect:tbl_rect
      [
        column ~id:"addon" ~priority:0 ~min_width:14
          ~weight:3 ~align:Masc_tui_ui.Table.Left ();
        column ~id:"pres" ~priority:1 ~min_width:5
          ~max_width:8 ~weight:1
          ~align:Masc_tui_ui.Table.Left ();
        column ~id:"phase" ~priority:1 ~min_width:5
          ~max_width:7 ~weight:1
          ~align:Masc_tui_ui.Table.Left ();
        column ~id:"exec" ~priority:2 ~min_width:6
          ~max_width:10 ~weight:1
          ~align:Masc_tui_ui.Table.Left ();
        column ~id:"obs" ~priority:2 ~min_width:8
          ~max_width:12 ~weight:1
          ~align:Masc_tui_ui.Table.Right ();
        column ~id:"decl" ~priority:3 ~min_width:7
          ~max_width:12 ~weight:1
          ~align:Masc_tui_ui.Table.Left ();
      ]
  else
    let { Runtime_panes.clients; tabs; issues = _ } =
      Runtime_panes.browser (Surface_frame.ui_card_inner panes.detail) rt
    in
    (match rt.browser_right_focus with
    | `Clients ->
        table_data_rows ~bp ~rect:clients
          [
            column ~id:"client" ~priority:0 ~min_width:14
              ~weight:3 ~align:Masc_tui_ui.Table.Left ();
            column ~id:"browser" ~priority:1 ~min_width:10
              ~max_width:18 ~weight:2
              ~align:Masc_tui_ui.Table.Left ();
            column ~id:"presence" ~priority:1 ~min_width:10
              ~max_width:16 ~weight:1
              ~align:Masc_tui_ui.Table.Left ();
            column ~id:"activity" ~priority:2 ~min_width:12
              ~weight:2 ~align:Masc_tui_ui.Table.Left ();
          ]
    | `Tabs ->
        let _, tabs_body = Rect.split_v tabs ~top_h:1 in
        table_data_rows ~bp ~rect:tabs_body
          [
            column ~id:"id" ~priority:1 ~min_width:4
              ~max_width:6 ~weight:1
              ~align:Masc_tui_ui.Table.Right ();
            column ~id:"act" ~priority:1 ~min_width:2
              ~max_width:3 ~weight:1
              ~align:Masc_tui_ui.Table.Center ();
            column ~id:"origin" ~priority:2 ~min_width:5
              ~max_width:8 ~weight:1
              ~align:Masc_tui_ui.Table.Left ();
            column ~id:"title" ~priority:0 ~min_width:12
              ~weight:2 ~align:Masc_tui_ui.Table.Left ();
            column ~id:"url" ~priority:0 ~min_width:16
              ~weight:3 ~align:Masc_tui_ui.Table.Left ();
          ])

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
