module Style = Masc_tui_term.Style
module Cell_grid = Masc_tui_term.Cell_grid
module Grapheme = Masc_tui_term.Grapheme

type span = { text : string; style : Style.t; hyperlink : string option }

type t = {
  spans : span list;
  image_part : Cell_grid.document_image_part option;
}

let span style text = { text; style; hyperlink = None }
let of_spans spans = { spans; image_part = None }

let width_of spans =
  List.fold_left (fun width span -> width + Grapheme.display_width span.text) 0 spans

let pad ~width style spans =
  let missing = width - width_of spans in
  if missing <= 0 then spans else spans @ [ span style (String.make missing ' ') ]

let least_width = 4

(* The text in runs: only blanks, or none. *)
let iter_runs text ~blanks ~word =
  let length = String.length text in
  let is_blank at = Char.equal text.[at] ' ' in
  let rec from start =
    if start < length then begin
      let blank = is_blank start in
      let rec end_of_run at =
        if at < length && Bool.equal (is_blank at) blank then end_of_run (at + 1)
        else at
      in
      let stop = end_of_run (start + 1) in
      (if blank then blanks else word) (String.sub text start (stop - start));
      from stop
    end
  in
  from 0

let wrap ~width ~prefix ~continuation spans =
  let width = Int.max least_width width in
  let indent = width_of continuation in
  let lines = ref [] in
  let row = ref (List.rev prefix) and used = ref (width_of prefix) in
  let end_row () = lines := of_spans (List.rev !row) :: !lines in
  let next_row () =
    end_row ();
    row := List.rev continuation;
    used := indent
  in
  let has_text () = !used > indent in
  let put span =
    if not (String.equal span.text "") then begin
      row := span :: !row;
      used := !used + Grapheme.display_width span.text
    end
  in
  (* A word longer than a row breaks between grapheme clusters. *)
  let break_word like text =
    let part = Buffer.create (String.length text) and part_width = ref 0 in
    let put_part () =
      put { like with text = Buffer.contents part };
      Buffer.clear part;
      part_width := 0
    in
    Grapheme.iter_clusters text (fun ~text ~start_offset ~end_offset ~cell_width ->
        if
          !used + !part_width + cell_width > width
          && (has_text () || !part_width > 0)
        then begin
          put_part ();
          next_row ()
        end;
        Buffer.add_substring part text start_offset (end_offset - start_offset);
        part_width := !part_width + cell_width);
    put_part ()
  in
  let word like text =
    let word_width = Grapheme.display_width text in
    if has_text () && !used + word_width > width then next_row ();
    if !used + word_width <= width then put { like with text }
    else break_word like text
  in
  let blanks like text =
    if !used + String.length text <= width then put { like with text }
    else if has_text () then next_row ()
  in
  List.iter
    (fun span -> iter_runs span.text ~blanks:(blanks span) ~word:(word span))
    spans;
  end_row ();
  List.rev !lines

let literal ~width ~base_style raw =
  let width = Int.max least_width width in
  String.split_on_char '\n' raw
  |> List.concat_map (Grapheme.wrap_line ~width)
  |> List.map (fun text -> of_spans [ span base_style text ])
