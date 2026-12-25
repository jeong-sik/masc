open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
module T = Screen_models_text

type view = {
  settings : Wire_models.t;
  folds : Models_rows.folds;
  refused : (Models_rows.t * Say.t) list;
  clock : Models_words.clock;
  lang : Say.lang;
  width : int;
  airy : bool;
}

type line = { row : Models_rows.t option; text : T.t }

let margin = 1
let number_width = 2
let indent = margin + number_width + 2

let wide = 104
let is_wide view = view.width >= wide
let say view ~ko ~en = Say.resolve view.lang (Say.make ~ko ~en)
let blank = { row = None; text = T.line [] }
let between view = if view.airy then [ blank ] else []

(* A width that fits what is there, inside bounds that keep the line whole. *)
let column ~least ~most texts =
  let widest = List.fold_left (fun w text -> Int.max w (Grapheme.display_width text)) 0 texts in
  Int.max least (Int.min most widest)

(* The whole list, then without its last item, and so on down to one. *)
let rec shorter = function
  | [] -> []
  | _ :: _ as items -> items :: shorter (List.take (List.length items - 1) items)

let rec roomiest view ?(right = []) before = function
  | [] -> T.line ~right before
  | after :: rest ->
      let line = T.line ~right (before @ after) in
      if T.fits ~width:view.width line then line else roomiest view ~right before rest

let title ?row ?right view ~ko ~en ~about =
  let name = [ T.gap margin; T.text Title (say view ~ko ~en) ] in
  let says = String.concat " " (List.map (fun (ko, en) -> say view ~ko ~en) about) in
  let beside = T.line ?right (name @ [ T.gap 2; T.text Faint says ]) in
  if String.equal says "" then [ { row; text = T.line ?right name } ]
  else if T.fits ~width:view.width beside then [ { row; text = beside } ]
  else
    { row; text = T.line ?right name }
    :: List.map
         (fun words -> { row = None; text = T.line [ T.gap margin; T.text Faint words ] })
         (T.wrap ~width:(view.width - margin) says)

let note view says =
  List.map
    (fun words -> { row = None; text = T.line [ T.gap indent; T.text Resting words ] })
    (T.wrap ~width:(view.width - indent) (Say.resolve view.lang says))

let selectable view row text =
  { row = Some row; text }
  :: List.concat_map
       (fun (at, says) -> if Models_rows.equal at row then note view says else [])
       view.refused

let fold view row ~is_open ~open_ ~closed ~holds =
  let glyph = if is_open then Glyph.Expand_open else Expand_closed in
  let line =
    [
      T.gap margin;
      T.text Faint (Glyph.to_utf8 glyph);
      T.gap 1;
      T.text Soft (if is_open then open_ else closed);
    ]
  in
  (* As many of the names as there is room for. *)
  let some names =
    let is_all = List.length names = List.length holds in
    [ T.gap 2; T.text Faint (String.concat ", " names ^ if is_all then "" else ", …") ]
  in
  selectable view row
    (if is_open then T.line line else roomiest view line (List.map some (shorter holds)))

let spaced view groups =
  match groups with
  | [] -> []
  | first :: rest -> List.concat (first :: List.map (fun group -> between view @ group) rest)
