open Masc_tui_core
open Masc_tui_ui

let overlay (m : Model.t) =
  Rect.make ~x:0 ~y:1 ~w:m.viewport.cols ~h:(m.viewport.rows - 2)

let width (overlay : Rect.t) = Int.min (Int.max 0 (overlay.w - 4)) 84

let height (overlay : Rect.t) ~wanted =
  Int.min (Int.max 0 (overlay.h - 2)) wanted

let reply_height (overlay : Rect.t) =
  Int.min (Int.max 13 (overlay.h * 65 / 100)) (Int.max 7 (overlay.h - 4))

let pad_x (inner : Rect.t) = if inner.w >= 48 then 2 else 1

let text ~w ~h =
  let inner = Card.inner_rect (Rect.make ~x:0 ~y:0 ~w ~h) in
  Card.pad_inner ~pad_x:(pad_x inner) inner
