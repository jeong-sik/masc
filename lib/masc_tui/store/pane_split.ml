open Masc_tui_core
module Layout = Masc_tui_ui.Layout

type t = {
  bar : Rect.t;
  list : Rect.t;
  detail : Rect.t;
}

let under_bar rect = Rect.split_v rect ~top_h:1

let list_and_detail ~bp ~beside ~over (rect : Rect.t) m =
  if Model.is_zoomed_active m then (Rect.empty, rect)
  else
    let left_ratio =
      Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:beside m
    in
    Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio ~top_ratio:over bp rect

let tab ~bp ~beside ~over rect m =
  let bar, body = under_bar rect in
  let list, detail = list_and_detail ~bp ~beside ~over body m in
  { bar; list; detail }
