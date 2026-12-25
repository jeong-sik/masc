open Masc_tui_core
module Layout = Masc_tui_ui.Layout

type t = {
  filters : Rect.t;
  entries : Rect.t;
  detail : Rect.t;
  acting : Rect.t option;
}

let acting_min_width = 104

let panes ~bp (rect : Rect.t) (m : Model.t) =
  let filters, body =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ filters; body ] -> (filters, body)
    | _ -> (Rect.empty, rect)
  in
  let two () =
    let left_ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w ~base:0.62 m
    in
    let entries, detail =
      Layout.adaptive_split_2 ~left_ratio ~top_ratio:0.56 bp body
    in
    { filters; entries; detail; acting = None }
  in
  if Model.is_zoomed_active m then
    { filters; entries = Rect.empty; detail = body; acting = None }
  else if m.infra.acting_rail_open && body.w >= acting_min_width then
    let left, middle =
      Sidebar_layout.activity_logs_three_pane_ratios ~total_w:body.w m
    in
    match
      Layout.split_h_bp bp body
        [ Layout.Ratio left; Layout.Ratio middle; Layout.Flex 1 ]
    with
    | [ entries; detail; acting ] -> { filters; entries; detail; acting = Some acting }
    | _ -> two ()
  else two ()

let detail_parts ~bp (inner : Rect.t) =
  let heading_h = if inner.h >= 6 then 2 else 1 in
  let rows =
    Rect.make ~x:inner.x ~y:(inner.y + heading_h) ~w:inner.w
      ~h:(Int.max 0 (inner.h - heading_h))
  in
  ( Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:heading_h
  , Masc_tui_ui.Card.pad_inner
      ~pad_x:(Layout.card_pad_x_for_width bp rows.w)
      rows )
