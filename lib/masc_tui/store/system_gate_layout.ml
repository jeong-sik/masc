open Masc_tui_core
open Masc_tui_ui

let max_cols = 78
let max_rows = 15

let window ~(outer : Rect.t) =
  Rect.centered ~outer
    ~w:(Int.min (Int.max 0 (outer.w - 4)) max_cols)
    ~h:(Int.min (Int.max 0 (outer.h - 2)) max_rows)

let content ?(pad_y = 0) (inner : Rect.t) =
  Card.pad_inner ~pad_x:(if inner.w >= 48 then 2 else 1) ~pad_y inner

type viewer = { window : Rect.t; header : Rect.t; body : Rect.t }

let viewer_header_rows = 3

let viewer ~outer =
  let window = window ~outer in
  let content = content (Card.inner_rect window) in
  let header_h = Int.min viewer_header_rows content.h in
  {
    window;
    header = { content with h = header_h };
    body = { content with y = content.y + header_h; h = content.h - header_h };
  }

let viewer_rows ~theme viewer (m : Model.t) artifact =
  Artifact_body.rows ~theme ~lang:m.lang ~width:viewer.body.w m.knowledge artifact

let viewer_max_scroll (m : Model.t) =
  let viewer = viewer ~outer:(Surface_frame.overlay_rect m) in
  match Pane_focus.focused_artifact m with
  | Some artifact when viewer.body.h > 0 ->
      let theme = Theme.of_preset m.theme_preset in
      Int.max 0 (List.length (viewer_rows ~theme viewer m artifact) - viewer.body.h)
  | Some _ | None -> 0
