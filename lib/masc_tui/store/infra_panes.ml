open Masc_tui_core
module Layout = Masc_tui_ui.Layout
module Card = Masc_tui_ui.Card

let sandbox_cards_fit_beside ~width = width >= 100

type sandboxes = {
  summary : Rect.t;
  list : Rect.t;
  detail : Rect.t;
}

let sandboxes ~bp (rect : Rect.t) (m : Model.t) =
  if Model.is_zoomed_active m then
    { summary = Rect.empty; list = Rect.empty; detail = rect }
  else
    let beside = sandbox_cards_fit_beside ~width:rect.w in
    let summary, (body : Rect.t) =
      let h = Sandbox_inspection.summary_height ~wide:beside m.infra in
      match Layout.split_v_bp bp rect [ Layout.Fixed h; Layout.Flex 1 ] with
      | [ summary; body ] -> (summary, body)
      | _ -> (Rect.empty, rect)
    in
    let list, detail =
      if beside then
        let ratio =
          Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w ~base:0.60 m
        in
        match Layout.split_h_bp bp body [ Layout.Ratio ratio; Layout.Flex 1 ] with
        | [ list; detail ] -> (list, detail)
        | _ -> (body, Rect.empty)
      else (body, Rect.empty)
    in
    { summary; list; detail }

type repos = {
  repositories : Rect.t;
  changes : Rect.t;
  change : Rect.t;
}

let repos ~bp rect m =
  let left, change = Pane_split.list_and_detail ~bp ~beside:0.42 ~over:0.46 rect m in
  let repositories, changes =
    match Layout.split_v_bp bp left [ Layout.Ratio 0.50; Layout.Flex 1 ] with
    | [ repositories; changes ] -> (repositories, changes)
    | _ -> (left, Rect.empty)
  in
  { repositories; changes; change }

let code ~bp = Pane_split.tab ~bp ~beside:0.32 ~over:0.42

let code_text ~bp card =
  let inner = Card.inner_rect card in
  Rect.split_v ~top_h:1
    (Card.pad_inner ~pad_x:(Layout.card_pad_x_for_width bp inner.w) inner)
