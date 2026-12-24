open Masc_tui_core
open Masc_tui_term
module Standing = Masc_tui_store.Models_standing

type ink = Title | Bright | Plain | Soft | Faint | Accent | Good | Resting | Bad
type piece = { ink : ink; text : string; opens : string option }

let raw ink text = { ink; text; opens = None }
let text ink text = raw ink (Text_util.sanitize_single_line text)
let spaced ink text = raw ink (Text_util.sanitize_literal_line text)
let link ink address = { (text ink address) with opens = Some address }
let cell ink width content = raw ink (Grapheme.pad_right ~width (text ink content).text)

let number ink width content =
  let piece = text ink content in
  let short = Int.max 0 (width - Grapheme.display_width piece.text) in
  { piece with text = String.make short ' ' ^ piece.text }

let gap width = raw Plain (String.make (Int.max 0 width) ' ')
let then_ = raw Faint Masc_tui_ui.Typography.sep_dot

let dot (tone : Standing.tone) =
  let ink, glyph =
    match tone with
    | Ready -> (Good, Glyph.Live_healthy)
    | Resting -> (Resting, Glyph.Live_idle)
    | Needs_person -> (Bad, Glyph.Live_failing)
    | Off -> (Faint, Glyph.Separator_dot)
  in
  raw ink (Glyph.to_utf8 glyph)

let repeated glyph count =
  String.concat "" (List.init (Int.max 0 count) (fun _ -> Glyph.to_utf8 glyph))

(* A part that is not nothing shows at least one cell. *)
let bar ink width part =
  let cells = Float.to_int (Float.round (part *. Float.of_int width)) in
  let filled = Int.max (if part > 0.0 then 1 else 0) (Int.min width cells) in
  [
    raw ink (repeated Glyph.Box_heavy_h filled);
    raw Faint (repeated Glyph.Box_h (width - filled));
  ]

let caret = raw Accent "▏"
let width pieces =
  List.fold_left (fun sum piece -> sum + Grapheme.display_width piece.text) 0 pieces

type t = { left : piece list; right : piece list }

let line ?(right = []) left = { left; right }

let wrap ~width text =
  if width <= 0 then [] else Masc_tui_ui.Memory_lineage.wrap_full_lines ~max_cells:width text

let ellipsis = "…"

let with_ellipsis ~width line =
  let room = width - Grapheme.display_width ellipsis in
  Grapheme.truncate_to_width ~ellipsis:"" ~max_width:room line ^ ellipsis

let cut_off most shortened lines =
  if List.length lines <= most then lines
  else
    List.mapi
      (fun index line -> if index < most - 1 then line else shortened line)
      (List.take most lines)

let whole_sentences ?left_out most ~width sentences =
  let every = List.length sentences in
  let rec first count =
    let said = List.take count sentences in
    let after =
      match left_out with
      | Some says when count < every -> [ says (every - count) ]
      | Some _ | None -> []
    in
    let lines = wrap ~width (String.concat " " (said @ after)) in
    if List.length lines <= most then lines
    else if count <= 1 then cut_off most (with_ellipsis ~width) lines
    else first (count - 1)
  in
  if sentences = [] then [] else first every

(* {1 Painting} *)

let style (theme : Theme.t) ~bg ink =
  let of_ink fg attrs = Style.make ~fg:(Color.of_rgb fg) ~bg:(Color.of_rgb bg) ~attrs () in
  match ink with
  | Title -> of_ink theme.text_bright Attr.bold
  | Bright -> of_ink theme.text_bright Attr.none
  | Plain -> of_ink theme.text_primary Attr.none
  | Soft -> of_ink theme.text_secondary Attr.none
  | Faint -> of_ink theme.text_muted Attr.none
  | Accent -> of_ink theme.accent Attr.none
  | Good -> of_ink theme.status_ok Attr.none
  | Resting -> of_ink theme.status_attention Attr.none
  | Bad -> of_ink theme.status_critical Attr.none

(* The name on the left keeps at least this much. *)
let shortest_left = 24
let between = 2

let fits ~width:room { left; right } =
  let taken = match right with [] -> 0 | _ :: _ -> between + width right in
  width left + taken <= room

let rec fitting ~room ~left_width right =
  let taken = width right in
  let left_keeps = Int.min left_width shortest_left in
  match right with
  | [] -> []
  | _ :: _ when left_keeps + between + taken <= room -> right
  | _ :: rest -> fitting ~room ~left_width rest

let without_blanks_after text =
  let rec last index =
    if index > 0 && Char.equal text.[index - 1] ' ' then last (index - 1) else index
  in
  String.sub text 0 (last (String.length text))

let paint grid ~(rect : Rect.t) ~theme ~bg { left; right } =
  let right = fitting ~room:rect.w ~left_width:(width left) right in
  let taken = width right in
  (* Nothing follows a piece that was cut. Blanks at its end are not missed. *)
  let put ~until x piece =
    let room = until - x in
    if room <= 0 then until
    else
      let style =
        let plain = style theme ~bg piece.ink in
        match piece.opens with
        | None -> plain
        | Some address ->
            Style.with_hyperlink (Cell_grid.intern_hyperlink grid address) plain
      in
      let write text = Cell_grid.put_text ~clip:rect grid ~x ~y:rect.y ~style text in
      if Grapheme.display_width piece.text <= room then x + write piece.text
      else
        let words = without_blanks_after piece.text in
        let (_ : int) = write (Grapheme.truncate_to_width ~max_width:room words) in
        until
  in
  let left_until = if taken = 0 then Rect.right rect else Rect.right rect - taken - between in
  ignore (List.fold_left (put ~until:left_until) rect.x left);
  ignore (List.fold_left (put ~until:(Rect.right rect)) (Rect.right rect - taken) right)
