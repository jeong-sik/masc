open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_ui

let card (screen : Rect.t) =
  let w = Int.min (Int.max 0 (screen.w - 2)) (Int.max 76 (screen.w * 3 / 4)) in
  let h = Int.min (Int.max 0 (screen.h - 2)) 24 in
  Rect.centered ~outer:screen ~w ~h

type inside = { tabs : Rect.t; body : Rect.t; pad_x : int }

let inside (inner : Rect.t) =
  let pad_x = if inner.w >= 56 then 2 else 1 in
  let tabs, below = Rect.split_v inner ~top_h:1 in
  let _line, body = Rect.split_v below ~top_h:1 in
  { tabs; body = Card.pad_inner ~pad_x body; pad_x }

let body_on_screen m =
  (inside (Card.inner_rect (card (Surface_frame.overlay_rect m)))).body

type tone =
  | Heading
  | Body
  | Label
  | Quiet
  | Accent
  | Status of Theme.status_token

type row =
  | Blank
  | Text of tone * string
  | Activity of (Glyph.t * Theme.status_token * Say.t)
  | Turn of { title : string; keys : string }
  | Chart of { rows : int; spec : Chart.Spec.t }
  | Fills of Chart.Series.sample array
  | Schedule of Wire_schedules.schedule_row

let height = function
  | Chart { rows; _ } -> rows
  | Blank | Text _ | Activity _ | Turn _ | Fills _ | Schedule _ -> 1

let total_height rows = List.fold_left (fun total row -> total + height row) 0 rows
