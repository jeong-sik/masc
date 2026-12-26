open Masc_tui_core

type t = {
  title : Rect.t;
  body : Rect.t;
  keys : Rect.t;
}

let title_min_height = 8
let spaced_min_height = 14
let keys_min_height = 6

let make ~bp ~title_rows ~spaced (inner : Rect.t) =
  let title, rest =
    Rect.split_v inner
      ~top_h:(if inner.h >= title_min_height then title_rows else 0)
  in
  let _, rest =
    Rect.split_v rest
      ~top_h:(if spaced && inner.h >= spaced_min_height then 1 else 0)
  in
  let key_rows = if rest.h >= keys_min_height then 1 else 0 in
  let body, keys =
    Rect.split_v (Detail_text.ops_pad_content ~bp rest) ~top_h:(rest.h - key_rows)
  in
  { title; body; keys }
