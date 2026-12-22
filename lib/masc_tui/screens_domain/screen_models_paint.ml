open Masc_tui_core
open Masc_tui_term
module T = Screen_models_text

let row_of (rect : Rect.t) y = Rect.make ~x:rect.x ~y ~w:rect.w ~h:1

let fill grid rect ~theme ~bg =
  Cell_grid.fill_rect ~clip:rect grid ~rect
    ~style:(Domain_helpers.text_style ~theme ~bg ()) ()

(* The first column is the selection rail's. *)
let beside_rail rect = Rect.inset ~left:1 rect

let lines grid ~(rect : Rect.t) ~theme ~bg lines =
  List.iteri
    (fun index text ->
      if index < rect.h then
        T.paint grid ~rect:(beside_rail (row_of rect (rect.y + index))) ~theme ~bg text)
    lines

let start_of ~count ~room ~part chosen =
  Int.max 0 (Int.min (count - room) (Int.max part (chosen - (room / 2))))

let list ?(part = 0) grid ~(rect : Rect.t) ~theme ~bg ~is_focused ~chosen lines =
  let count = List.length lines in
  let start = start_of ~count ~room:rect.h ~part (Option.value ~default:0 chosen) in
  List.iteri
    (fun index text ->
      let y = rect.y + index - start in
      if index >= start && y < Rect.bottom rect then begin
        let row = row_of rect y in
        let is_chosen = Option.equal Int.equal chosen (Some index) in
        if is_chosen then
          Domain_helpers.paint_selected_row_bg ~grid ~clip:rect ~row_rect:row ~theme
            ~focused:is_focused ();
        let bg =
          if is_chosen then Domain_helpers.selected_row_bg ~theme ~focused:is_focused else bg
        in
        T.paint grid ~rect:(beside_rail row) ~theme ~bg text
      end)
    lines
