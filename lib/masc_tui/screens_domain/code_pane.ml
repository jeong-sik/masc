open Masc_tui_core
open Masc_tui_term
open Masc_tui_store
module H = Domain_helpers

type t = {
  model : Model.t;
  grid : Cell_grid.t;
  theme : Theme.t;
  header : Rect.t;
  body : Rect.t;
  focused : bool;
}

let say t ~ko ~en = Say.resolve t.model.lang (Say.make ~ko ~en)

let headline { grid; theme; header; _ } ?style text =
  let style =
    match style with
    | Some style -> style
    | None -> H.accent_style ~theme ~attrs:Attr.bold ()
  in
  ignore
    (H.put_clipped ~grid ~clip:header ~x:header.x ~y:header.y ~max_w:header.w
       ~style text
      : int)

let notice { grid; theme; body; _ } text =
  H.draw_empty_notice ~grid ~rect:body ~theme text

let unanswered { model; grid; theme; body; _ } reading =
  H.draw_observed_placeholder ~grid ~rect:body ~theme ~lang:model.lang reading

let scrolled { model; body; _ } lines ~draw =
  let last_start = Int.max 0 (List.length lines - Int.max 1 body.h) in
  let start =
    Int.min last_start (Int.max 0 model.infra.code.git_scroll_offset)
  in
  List.iteri
    (fun i line -> draw ~y:(body.y + i) line)
    (List.take body.h (List.drop start lines))

let choices t ~none ~selected ~draw = function
  | [] -> notice t none
  | _ :: _ as choices ->
      H.draw_selectable_rows ~grid:t.grid ~rect:t.body ~theme:t.theme
        ~focused:t.focused ~scroll:t.model.infra.code.git_scroll_offset
        ~selected ~draw choices
