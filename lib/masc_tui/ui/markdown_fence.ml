module Cell_grid = Masc_tui_term.Cell_grid
module Color = Masc_tui_term.Color
module Glyph = Masc_tui_core.Glyph
module Grapheme = Masc_tui_term.Grapheme
module Style = Masc_tui_term.Style
module Line = Markdown_line
module Page = Markdown_page
module Source = Markdown_source

(* ------------------------------------------------------------------ *)
(* Diagrams drawn with text *)

let is_line_cluster = function
  | "\xe2\x94\x80" (* ─ *) | "\xe2\x94\x82" (* │ *) | "\xe2\x94\x8c" (* ┌ *)
  | "\xe2\x94\x90" (* ┐ *) | "\xe2\x94\x94" (* └ *) | "\xe2\x94\x98" (* ┘ *)
  | "\xe2\x94\x9c" (* ├ *) | "\xe2\x94\xa4" (* ┤ *) | "\xe2\x94\xac" (* ┬ *)
  | "\xe2\x94\xb4" (* ┴ *) | "\xe2\x94\xbc" (* ┼ *) | "\xe2\x95\xad" (* ╭ *)
  | "\xe2\x95\xae" (* ╮ *) | "\xe2\x95\xaf" (* ╯ *) | "\xe2\x95\xb0" (* ╰ *)
  | "\xe2\x95\x90" (* ═ *) | "\xe2\x95\x91" (* ║ *) | "\xe2\x95\x94" (* ╔ *)
  | "\xe2\x95\x97" (* ╗ *) | "\xe2\x95\x9a" (* ╚ *) | "\xe2\x95\x9d" (* ╝ *)
  | "\xe2\x95\xa0" (* ╠ *) | "\xe2\x95\xa3" (* ╣ *) | "\xe2\x95\xa6" (* ╦ *)
  | "\xe2\x95\xa9" (* ╩ *) | "\xe2\x95\xac" (* ╬ *) | "\xe2\x95\x93" (* ╓ *)
  | "\xe2\x95\x96" (* ╖ *) | "\xe2\x95\x99" (* ╙ *) | "\xe2\x95\x9c" (* ╜ *)
  | "\xe2\x95\x9f" (* ╟ *) | "\xe2\x95\xa2" (* ╢ *) | "\xe2\x94\x84" (* ┄ *)
  | "\xe2\x94\x86" (* ┆ *) | "\xe2\x94\x81" (* ━ *) | "\xe2\x94\x83" (* ┃ *)
  | "\xe2\x96\xbc" (* ▼ *) | "\xe2\x96\xb2" (* ▲ *) | "\xe2\x96\xb6" (* ▶ *)
  | "\xe2\x97\x80" (* ◀ *) | "\xe2\x96\xba" (* ► *) | "\xe2\x97\x84" (* ◄ *) ->
      true
  | _ -> false

(* The boxes and arrows in one style, the words in another. *)
let diagram_spans ~line ~label row =
  let spans = ref [] in
  let run = Buffer.create (String.length row) and run_is_line = ref false in
  let end_run () =
    if Buffer.length run > 0 then begin
      let style = if !run_is_line then line else label in
      spans := Line.span style (Buffer.contents run) :: !spans;
      Buffer.clear run
    end
  in
  Grapheme.iter_clusters row (fun ~text ~start_offset ~end_offset ~cell_width:_ ->
      let cluster = String.sub text start_offset (end_offset - start_offset) in
      let is_line = is_line_cluster cluster in
      if not (Bool.equal is_line !run_is_line) then begin
        end_run ();
        run_is_line := is_line
      end;
      Buffer.add_string run cluster);
  end_run ();
  List.rev !spans

let least_diagram_width = 8

let mermaid_rows ~width source =
  if width < least_diagram_width then None
  else
    match Mermaid.render_adaptive ~cols:width source with
    | Ok (_ :: _ as rows) -> Some (List.map (Grapheme.truncate_to_width ~max_width:width) rows)
    | Ok [] | Error _ -> None

(* ------------------------------------------------------------------ *)

let max_picture_bytes = 32768
let max_picture_lines = 200

(* What a picture gets to cover while its text is its source. *)
let least_picture_rows = 8

(* [Some source]: a picture that is small enough to draw inline. *)
let picture_source (fence : Source.fence) =
  if not fence.closed || List.compare_length_with fence.body max_picture_lines > 0 then None
  else
    let source = String.concat "\n" fence.body in
    if String.length source > max_picture_bytes || String.equal (String.trim source) ""
    then None
    else Some source

let draw (page : Page.t) layout code =
  let theme = page.theme in
  let fence = Source.fence code in
  let bg = Color.of_rgb theme.surface_0 in
  let text = Typography.primary ~bg theme and quiet = Typography.whisper ~bg theme in
  let gutter =
    Line.span (Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg ())
      (Glyph.to_utf8 Glyph.Left_rail ^ " ")
  in
  let layout = Page.inset page layout ~first:gutter ~rest:gutter in
  let width = Page.room page layout in
  let draw_row spans =
    Page.wrap page layout spans
    |> List.map (fun (row : Line.t) ->
           Line.of_spans (Line.pad ~width:page.width text row.spans))
    |> Page.push page
  in
  let draw_source () =
    Code_lexer.rows_of_source ~language:(Code_lexer.language_of_tag fence.tag)
      (String.concat "\n" fence.body)
    |> List.iter (fun segments ->
           draw_row
             (List.map
                (fun (segment : Code_lexer.segment) ->
                  Line.span (Code_lexer.style_of_token ~theme ~bg segment.kind) segment.text)
                segments))
  in
  if not (String.equal fence.tag "") then draw_row [ Line.span quiet fence.tag ];
  let from = page.height in
  let cover image =
    if page.height - from >= 2 then Page.cover page layout image ~from
  in
  let draw_picture format source =
    let rows =
      match format with
      | Cell_grid.Pele_mermaid -> mermaid_rows ~width source
      | Cell_grid.Pele_chart | Cell_grid.Pele_svg | Cell_grid.Pele_graph -> None
    in
    match rows with
    | Some rows ->
        let line = Style.make ~fg:(Color.of_rgb theme.status_active) ~bg ()
        and label = Style.make ~fg:(Color.of_rgb theme.text_bright) ~bg () in
        List.iter (fun row -> draw_row (diagram_spans ~line ~label row)) rows;
        cover (Cell_grid.Mermaid source)
    | None ->
        draw_source ();
        for _ = page.height - from to least_picture_rows - 1 do
          draw_row []
        done;
        cover (Cell_grid.Pele_scene { format; source })
  in
  let draw_score ~rhythm =
    match Alphatex.render_tab ~rhythm ~max_width:width (String.concat "\n" fence.body) with
    | Ok rows -> List.iter (fun row -> draw_row [ Line.span text row ]) rows
    | Error failure ->
        draw_row
          [
            Line.span quiet
              (Alphatex.failure_text failure
               ^ " · /score to open graphical sheet & audio (악보·오디오 열기)");
          ];
        draw_source ()
  in
  match fence.kind with
  | Source.Picture format -> (
      match picture_source fence with
      | Some source -> draw_picture format source
      | None -> draw_source ())
  | Source.Score { rhythm } when fence.closed -> draw_score ~rhythm
  | Source.Score _ | Source.Code -> draw_source ()
