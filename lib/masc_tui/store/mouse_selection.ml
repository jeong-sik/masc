open Masc_tui_core

let equal_cell_pos (a : Model.cell_pos) (b : Model.cell_pos) =
  Int.equal a.Model.x b.Model.x && Int.equal a.Model.y b.Model.y

let equal_mouse_selection_state (a : Model.mouse_selection_state)
    (b : Model.mouse_selection_state) =
  match a, b with
  | Model.No_selection, Model.No_selection -> true
  | Model.Dragging r1, Model.Dragging r2 ->
      equal_cell_pos r1.anchor r2.anchor
      && equal_cell_pos r1.cursor r2.cursor
  | Model.Settled r1, Model.Settled r2 ->
      equal_cell_pos r1.anchor r2.anchor
      && equal_cell_pos r1.cursor r2.cursor
      && Bool.equal r1.copied r2.copied
  | Model.No_selection, (Model.Dragging _ | Model.Settled _)
  | Model.Dragging _, (Model.No_selection | Model.Settled _)
  | Model.Settled _, (Model.No_selection | Model.Dragging _) ->
      false

let clear_mouse_selection (m : Model.t) =
  match m.Model.mouse_selection with
  | Model.No_selection -> m
  | Model.Dragging _ | Model.Settled _ -> { m with Model.mouse_selection = Model.No_selection }

let clamp_cell ~cols ~rows ~x ~y : Model.cell_pos =
  let max_x = Int.max 0 (cols - 1) in
  let max_y = Int.max 0 (rows - 1) in
  { Model.x = Int.max 0 (Int.min max_x x); y = Int.max 0 (Int.min max_y y) }

let begin_mouse_selection ~x ~y (m : Model.t) =
  let pos = clamp_cell ~cols:m.Model.viewport.Model.cols ~rows:m.Model.viewport.Model.rows ~x ~y in
  { m with Model.mouse_selection = Model.Dragging { anchor = pos; cursor = pos } }

let extend_mouse_selection ~x ~y (m : Model.t) =
  match m.Model.mouse_selection with
  | Model.Dragging { anchor; _ } ->
      let cursor =
        clamp_cell ~cols:m.Model.viewport.Model.cols ~rows:m.Model.viewport.Model.rows ~x ~y
      in
      { m with Model.mouse_selection = Model.Dragging { anchor; cursor } }
  | Model.No_selection | Model.Settled _ -> m

let settle_mouse_selection (m : Model.t) =
  match m.Model.mouse_selection with
  | Model.Dragging { anchor; cursor } ->
      if equal_cell_pos anchor cursor then
        { m with Model.mouse_selection = Model.No_selection }
      else
        { m with Model.mouse_selection = Model.Settled { anchor; cursor; copied = false } }
  | Model.No_selection | Model.Settled _ -> m

let mark_mouse_selection_copied (m : Model.t) =
  match m.Model.mouse_selection with
  | Model.Settled { anchor; cursor; copied = false } ->
      { m with Model.mouse_selection = Model.Settled { anchor; cursor; copied = true } }
  | Model.No_selection | Model.Dragging _ | Model.Settled { copied = true; _ } -> m

let mouse_selection_rect (m : Model.t) : Rect.t option =
  let anchor_cursor =
    match m.Model.mouse_selection with
    | Model.Dragging { anchor; cursor } | Model.Settled { anchor; cursor; _ } ->
        Some (anchor, cursor)
    | Model.No_selection -> None
  in
  Option.bind anchor_cursor (fun (anchor, cursor) ->
      if equal_cell_pos anchor cursor then None
      else begin
        let x0 = Int.min anchor.Model.x cursor.Model.x in
        let y0 = Int.min anchor.Model.y cursor.Model.y in
        let x1 = Int.max anchor.Model.x cursor.Model.x in
        let y1 = Int.max anchor.Model.y cursor.Model.y in
        let rect =
          Rect.make ~x:x0 ~y:y0 ~w:(x1 - x0 + 1) ~h:(y1 - y0 + 1)
        in
        let viewport_rect =
          Rect.make ~x:0 ~y:0 ~w:m.Model.viewport.Model.cols ~h:m.Model.viewport.Model.rows
        in
        let clamped = Rect.intersect rect viewport_rect in
        if Rect.is_empty clamped then None else Some clamped
      end)

let mouse_selection_is_pending_copy (m : Model.t) =
  match m.Model.mouse_selection with
  | Model.Settled { anchor; cursor; copied } ->
      not copied && not (equal_cell_pos anchor cursor)
  | Model.No_selection | Model.Dragging _ -> false
