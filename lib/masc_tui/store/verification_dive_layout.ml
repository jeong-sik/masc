open Masc_tui_core
open Masc_tui_protocol
module Layout = Masc_tui_ui.Layout

type part = {
  heading : Rect.t;
  rows : Rect.t;
}

type body =
  | Lines of Rect.t
  | Evidence_over_rejection of part * part

type t = {
  notices : Rect.t;
  title : Rect.t;
  task : Rect.t;
  verdict : Rect.t;
  tabs : Rect.t;
  body : body;
  keys : Rect.t;
}

let gap_min_height = 10
let take rows rect = Rect.split_v rect ~top_h:rows

let part_in area =
  let heading, rows = take 1 area in
  { heading; rows }

let body_in (rect : Rect.t) : Work_store.verification_dive_tab -> body = function
  | Verif_tab_summary | Verif_tab_rocq -> Lines rect
  | Verif_tab_evidence -> (
      match
        Layout.split_v
          ~gap:(if rect.h >= gap_min_height then 1 else 0)
          rect
          [ Layout.Ratio 0.56; Layout.Flex 1 ]
      with
      | [ evidence; rejection ] ->
          Evidence_over_rejection (part_in evidence, part_in rejection)
      | _ -> Lines rect)

let notices_and_rest (inner : Rect.t) work =
  take
    (Work_store.verification_notice_rows ~max_rows:(Int.min 3 inner.h) work)
    inner

let of_request ~bp inner (work : Work_store.t)
    (request : Wire_verification.verification_request) =
  let notices, rest = notices_and_rest inner work in
  let { Dive_frame.title; body; keys } =
    Dive_frame.make ~bp ~title_rows:2 ~spaced:false rest
  in
  let task, rest = take (if Rect.is_empty title then 1 else 0) body in
  let verdict, rest =
    take (if Option.is_some request.review_observation then 1 else 0) rest
  in
  let tabs, rest = take 1 rest in
  {
    notices = Detail_text.ops_pad_content ~bp notices;
    title;
    task;
    verdict;
    tabs;
    body = body_in rest work.verification_dive_tab;
    keys;
  }

let lines_rect { body; _ } =
  match body with
  | Lines rect -> rect
  | Evidence_over_rejection (evidence, _) -> evidence.rows

let max_scroll ~lines ~rejection_rows t =
  let own = Detail_text.rows_max_scroll (lines_rect t) lines in
  match t.body with
  | Lines _ -> own
  | Evidence_over_rejection (_, rejection) ->
      Int.max own (Detail_text.rows_max_scroll rejection.rows rejection_rows)
