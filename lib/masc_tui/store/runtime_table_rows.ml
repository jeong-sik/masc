open Masc_tui_core

let table_data_rows ~bp ~(rect : Rect.t) (columns : Masc_tui_ui.Table.column list) =
  if rect.w <= 0 || rect.h <= 0 then 1
  else
    let col_gap = Masc_tui_ui.Layout.table_col_gap bp in
    let _, dropped = Masc_tui_ui.Table.resolve_columns ~col_gap ~avail_w:rect.w columns in
    let has_hidden_notice = dropped <> [] && rect.h >= 3 in
    let header_rows = if rect.h >= 2 then 1 else 0 in
    let footer_rows = if has_hidden_notice then 1 else 0 in
    let sep_rows =
      if header_rows = 1 && rect.h - header_rows - footer_rows >= 3
      then 1
      else 0
    in
    max 1 (rect.h - header_rows - sep_rows - footer_rows)

let column ~id ~priority ~min_width ?max_width ~weight ~align () : Masc_tui_ui.Table.column =
  { id; header = Say.literal id; priority; min_width; max_width; weight; align }

let below_subtab_row ~(br : Rect.t) =
  match
    Masc_tui_ui.Layout.split_v br [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
  with
  | [ _; b ] -> b
  | _ -> br

(* What a two-card screen draws inside the card of [pane]. *)
let card_content ~base ~top_ratio ~bp ~(body_rect : Rect.t) ~pane (m : Model.t) =
  let left_ratio =
    Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base m
  in
  let left_rect, right_rect =
    Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio ~top_ratio bp body_rect
  in
  let target_r = if pane = 1 then right_rect else left_rect in
  Surface_frame.ui_card_inner target_r |> Surface_frame.ui_pad_content ~bp

let addons_browser ~pane (rt : Runtime_state.t) (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let body_rect = below_subtab_row ~br in
  let left_rect, right_rect =
    let left_ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.52 m
    in
    Masc_tui_ui.Layout.adaptive_split_2
      ~stack_on_compact:true ~left_ratio
      ~top_ratio:0.50 bp body_rect
  in
  if pane = 0 then
    let left_inner = Surface_frame.ui_card_inner left_rect in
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
    let right_inner = Surface_frame.ui_card_inner right_rect in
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
          Rect.make ~x:right_inner.x ~y:right_inner.y ~w:right_inner.w ~h:clients_h
        in
        table_data_rows ~bp ~rect:clients_rect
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
        let tabs_body =
          Rect.make ~x:right_inner.x
            ~y:(right_inner.y + clients_h + issues_h + 1)
            ~w:right_inner.w
            ~h:(max 0 (tabs_h - 1))
        in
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
  let body_rect = below_subtab_row ~br in
  match rt.tools_subview with
  | Runtime_state.Tools_usage_calls ->
      let main_rect =
        match
          Masc_tui_ui.Layout.split_v body_rect
            [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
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
              [ Masc_tui_ui.Layout.Fixed charts_h; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; b ] -> b
          | _ -> main_rect
        else main_rect
      in
      let tbl_rect =
        if bottom_rect.w >= 86 then
          let ratio =
            Sidebar_layout.effective_split_ratio_for_width
              ~total_w:bottom_rect.w ~base:0.62 m
          in
          match
            Masc_tui_ui.Layout.split_h_bp bp bottom_rect
              [ Masc_tui_ui.Layout.Ratio ratio; Masc_tui_ui.Layout.Flex 1 ]
          with
          | l :: _ -> l
          | [] -> bottom_rect
        else bottom_rect
      in
      let tbl_inner = Surface_frame.ui_card_inner tbl_rect in
      max 1 (tbl_inner.h - 2)
  | Runtime_state.Tools_catalog_tree ->
      let inner = Surface_frame.ui_card_inner body_rect in
      max 1 (inner.h - 2)
  | Runtime_state.Tools_keeper_skills ->
      let c = card_content ~base:0.52 ~top_ratio:0.50 ~bp ~body_rect ~pane m in
      max 1 (c.h - 5)
  | Runtime_state.Tools_quality_gate ->
      let c = card_content ~base:0.52 ~top_ratio:0.50 ~bp ~body_rect ~pane m in
      max 1 c.h
  | Runtime_state.Tools_prompts_presets ->
      let c = card_content ~base:0.46 ~top_ratio:0.48 ~bp ~body_rect ~pane m in
      max 1 (c.h - 2)
