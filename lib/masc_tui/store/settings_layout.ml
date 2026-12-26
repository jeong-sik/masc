open Masc_tui_core

type panes =
  | Tree_beside_fields of {
      heading : Rect.t;
      tree : Rect.t;
      rule_x : int;
      fields : Rect.t;
    }
  | Fields_alone of { crumb : Rect.t; fields : Rect.t }

type t = {
  bar : Rect.t;
  rule : Rect.t;
  panes : panes;
}

let view (overlay : Rect.t) =
  let bar, rest = Rect.split_v (Masc_tui_ui.Card.inner_rect overlay) ~top_h:1 in
  let rule, body = Rect.split_v rest ~top_h:1 in
  let panes =
    if Config_store.is_two_pane_width ~cols:overlay.w then
      let pane = { body with w = (if body.w >= 100 then 32 else 24) } in
      let heading, tree = Rect.split_v pane ~top_h:(if pane.h >= 4 then 1 else 0) in
      let rule_x = Rect.right pane in
      Tree_beside_fields
        { heading; tree; rule_x; fields = Rect.inset ~left:(pane.w + 1) body }
    else
      let crumb, fields = Rect.split_v body ~top_h:1 in
      Fields_alone { crumb; fields }
  in
  { bar; rule; panes }

let tree_rows m =
  match (view (Surface_frame.overlay_rect m)).panes with
  | Tree_beside_fields { tree; _ } -> tree.h
  | Fields_alone _ -> 0
