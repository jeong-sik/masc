open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

(* A line this wide holds two cards; a narrower screen puts one over the other. *)
let two_cards_min_width = 96

(* The verification list needs this many rows beside the Goals above it. *)
let linked_card_min_height = 15

let two rect = function [ a; b ] -> (a, b) | _ -> (rect, Rect.empty)

let beside_or_over ~bp ~beside ~over (m : Model.t) (rect : Rect.t) =
  two rect
    (if rect.w >= two_cards_min_width then
       let ratio =
         Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:beside m
       in
       Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ]
     else Layout.split_v_bp bp rect [ over; Layout.Flex 1 ])

type goals = {
  list : Rect.t;
  linked : Rect.t;
  notices : Rect.t;
  detail : Rect.t;
}

let has_linked_card (rect : Rect.t) m =
  (not (Model.is_zoomed_active m))
  && rect.w >= two_cards_min_width
  && rect.h >= linked_card_min_height

let goals ~bp (rect : Rect.t) (m : Model.t) =
  let items = List.length (Work_store.filtered_goals m.work) in
  let list_height = Layout.adaptive_list_height ~items ~overhead:4 in
  let left, detail =
    let over = Int.min (Int.max 5 (rect.h / 2)) (list_height ~min_h:5 ~max_h:10 ()) in
    beside_or_over ~bp ~beside:0.46 ~over:(Layout.Fixed over) m rect
  in
  if has_linked_card rect m then
    let list, linked =
      let h = Int.min (list_height ~min_h:6 ~max_h:12 ()) (left.h - 6) in
      two left
        (Layout.split_v_bp bp left [ Layout.Fixed h; Layout.Flex 1 ])
    in
    { list; linked; notices = Rect.empty; detail }
  else
    (* The linked card says what is wrong with the verification read. Without
       it the detail does. *)
    let notice_rows =
      if Rect.is_empty detail then 0
      else
        Work_store.verification_notice_rows
          ~max_rows:(Int.min 3 (Int.max 1 (detail.h - 3)))
          m.work
    in
    let notices, detail = Rect.split_v detail ~top_h:notice_rows in
    { list = left; linked = Rect.empty; notices; detail }

type tasks = {
  chips : Rect.t;
  list : Rect.t;
  detail : Rect.t;
}

let tasks ~bp rect m =
  let chips, body = Rect.split_v rect ~top_h:1 in
  let list, detail =
    beside_or_over ~bp ~beside:0.54 ~over:(Layout.Ratio 0.52) m body
  in
  { chips; list; detail }

let unless_zoomed split (rect : Rect.t) m =
  if Model.is_zoomed_active m then (Rect.empty, rect) else split m rect

let schedules ~bp =
  unless_zoomed (beside_or_over ~bp ~beside:0.60 ~over:(Layout.Ratio 0.58))

let harness ~bp = Pane_split.list_and_detail ~bp ~beside:0.48 ~over:0.48

let inbox_rules ~bp =
  unless_zoomed (beside_or_over ~bp ~beside:0.56 ~over:(Layout.Ratio 0.52))

let inbox_queue ~bp =
  unless_zoomed (beside_or_over ~bp ~beside:0.42 ~over:(Layout.Ratio 0.38))

let inbox_empty ~bp (rect : Rect.t) =
  two rect (Layout.split_v_bp bp rect [ Layout.Fixed 1; Layout.Flex 1 ])

type candle = {
  summary : Rect.t;
  balances : Rect.t;
  events : Rect.t;
  board : Rect.t;
}

let candle_stop_lines ~bp (rect : Rect.t) (m : Model.t) =
  match
    Option.map
      (fun (l : Wire_candle.candle_ledger) -> l.policy_configuration)
      (Observed.to_option m.work.candle_ledger)
  with
  | Some (Wire_candle.Configuration_disabled { reason }) ->
      let content =
        Detail_text.ops_pad_content ~bp (Masc_tui_ui.Card.inner_rect rect)
      in
      Detail_text.wrap_lines ~width:content.w
        (Say.resolve m.lang
           (Say.make
              ~ko:("Candle이 멈췄습니다 · " ^ reason)
              ~en:("Candles are stopped · " ^ reason)))
  | Some (Wire_candle.Configuration_off | Wire_candle.Configuration_enabled)
  | None ->
      []

let candle ~bp (rect : Rect.t) m =
  let summary, body =
    if rect.h >= 14 then
      let stop_rows =
        Int.min (rect.h - 10) (List.length (candle_stop_lines ~bp rect m))
      in
      two rect
        (Layout.split_v_bp bp rect
           [ Layout.Fixed (4 + stop_rows); Layout.Flex 1 ])
    else (Rect.empty, rect)
  in
  let left, board =
    beside_or_over ~bp ~beside:0.56 ~over:(Layout.Ratio 0.55) m body
  in
  let balances, events =
    two left
      (Layout.split_v_bp bp left [ Layout.Ratio 0.54; Layout.Flex 1 ])
  in
  { summary; balances; events; board }

let in_focus_order ~bp (rect : Rect.t) (m : Model.t) =
  let both (a, b) = [ a; b ] in
  match m.work.active_tab with
  | Nav.Work_pipeline ->
      let { list; linked; notices = _; detail } = goals ~bp rect m in
      if Rect.is_empty linked then [ list; detail ] else [ list; linked; detail ]
  | Nav.Work_tasks ->
      let { chips = _; list; detail } = tasks ~bp rect m in
      [ list; detail ]
  | Nav.Work_schedules -> both (schedules ~bp rect m)
  | Nav.Work_harness -> both (harness ~bp rect m)
  | Nav.Work_candle_scorecard ->
      let { summary = _; balances; events; board = _ } = candle ~bp rect m in
      [ balances; events ]
  | Nav.Work_inbox -> (
      let _, body = Work_store.inbox_subview_rects rect in
      match m.work.inbox_subview with
      | Work_store.Inbox_rules -> both (inbox_rules ~bp body m)
      | Work_store.Inbox_history -> [ body ]
      | Work_store.Inbox_queue ->
          let _, queue = Work_store.inbox_queue_rects body m.work in
          both (inbox_queue ~bp queue m))
