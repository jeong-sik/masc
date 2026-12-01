module Glyph = Masc_tui_core.Glyph
module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Grapheme = Masc_tui_term.Grapheme
module Graphics = Masc_tui_term.Graphics
module Cell_grid = Masc_tui_term.Cell_grid

type styled_span = {
  text : string;
  style : Style.t;
  hyperlink : string option;
}

type rendered_line = {
  spans : styled_span list;
  image_part : Cell_grid.document_image_part option;
}

(* [wrap_styled_spans] never wraps narrower than this many cells. *)
let min_wrap_width = 4

type callout_kind =
  | Callout_note
  | Callout_tip
  | Callout_important
  | Callout_warning
  | Callout_caution

let equal_callout_kind a b =
  match (a, b) with
  | Callout_note, Callout_note
  | Callout_tip, Callout_tip
  | Callout_important, Callout_important
  | Callout_warning, Callout_warning
  | Callout_caution, Callout_caution ->
      true
  | ( ( Callout_note
      | Callout_tip
      | Callout_important
      | Callout_warning
      | Callout_caution ),
      _ ) ->
      false

let parse_callout_marker raw =
  match String.lowercase_ascii (String.trim raw) with
  | "[!note]" -> Some Callout_note
  | "[!tip]" -> Some Callout_tip
  | "[!important]" -> Some Callout_important
  | "[!warning]" -> Some Callout_warning
  | "[!caution]" -> Some Callout_caution
  | _ -> None

type embed_image = { label : string; path : string; rows : int; fallback : string }

type embed_shown =
  | Embed_link of { label : string; uri : string }
  | Embed_image of embed_image
  | Embed_audio of { label : string; attachment : string }
  | Embed_video of { label : string; attachment : string; poster : embed_image option }
  | Embed_midi of { label : string; attachment : string }
  | Embed_youtube of { video_id : string; start_s : int option; label : string option }
  | Embed_document of {
      label : string;
      attachment : string;
      format_badge : string;
      preview : embed_image option;
    }
  | Embed_note of string

type embed = { raw : string; shown : embed_shown }

let wrap_styled_spans ~width ~prefix ~continuation spans =
  let width = Int.max min_wrap_width width in
  let lines = ref [] in
  let cur = ref (List.rev prefix) in
  let cur_w =
    ref
      (List.fold_left
         (fun a (sp : styled_span) -> a + Grapheme.display_width sp.text)
         0 prefix)
  in
  let cont_w =
    List.fold_left
      (fun a (sp : styled_span) -> a + Grapheme.display_width sp.text)
      0 continuation
  in
  let flush_line () =
    lines := { spans = List.rev !cur; image_part = None } :: !lines;
    cur := List.rev continuation;
    cur_w := cont_w
  in
  let append_span (sp : styled_span) =
    if String.length sp.text > 0 then begin
      cur := sp :: !cur;
      cur_w := !cur_w + Grapheme.display_width sp.text
    end
  in
  (* Break each span on spaces and grapheme boundaries for CJK-safe wrapping. *)
  let emit_word ~style ~hyperlink word =
    let ww = Grapheme.display_width word in
    if !cur_w > cont_w && !cur_w + ww > width then flush_line ();
    if !cur_w + ww <= width then append_span { text = word; style; hyperlink }
    else
      (* Hard-wrap long token on grapheme cluster boundaries. *)
      let buf = Buffer.create (String.length word) in
      let buf_w = ref 0 in
      let flush_buf () =
        if Buffer.length buf > 0 then begin
          append_span { text = Buffer.contents buf; style; hyperlink };
          Buffer.clear buf;
          buf_w := 0
        end
      in
      Grapheme.iter_clusters word (fun ~text ~start_offset ~end_offset ~cell_width ->
          if !cur_w + !buf_w + cell_width > width && (!cur_w > cont_w || !buf_w > 0)
          then begin
            flush_buf ();
            flush_line ()
          end;
          Buffer.add_substring buf text start_offset (end_offset - start_offset);
          buf_w := !buf_w + cell_width);
      flush_buf ()
  in
  List.iter
    (fun (sp : styled_span) ->
      let s = sp.text in
      let len = String.length s in
      let rec scan i =
        if i >= len then ()
        else if Char.equal s.[i] ' ' then begin
          let rec end_sp j =
            if j < len && Char.equal s.[j] ' ' then end_sp (j + 1) else j
          in
          let j = end_sp i in
          let spaces = String.sub s i (j - i) in
          let sw = j - i in
          if !cur_w + sw <= width then
            append_span { text = spaces; style = sp.style; hyperlink = sp.hyperlink }
          else if !cur_w > cont_w then flush_line ();
          scan j
        end
        else begin
          let rec end_word j =
            if j < len && not (Char.equal s.[j] ' ') then end_word (j + 1) else j
          in
          let j = end_word i in
          emit_word ~style:sp.style ~hyperlink:sp.hyperlink (String.sub s i (j - i));
          scan j
        end
      in
      scan 0)
    spans;
  lines := { spans = List.rev !cur; image_part = None } :: !lines;
  List.rev !lines

let pad_line_to_width ~width ~pad_style (line : rendered_line) =
  let used =
    List.fold_left (fun acc (sp : styled_span) -> acc + Grapheme.display_width sp.text) 0 line.spans
  in
  let rem = width - used in
  if rem <= 0 then line
  else
    {
      line with
      spans =
        line.spans
        @ [ { text = String.make rem ' '; style = pad_style; hyperlink = None } ];
    }

let max_inline_mermaid_bytes = 32768
let max_inline_mermaid_lines = 200
let min_pele_placeholder_rows = 8

let is_diagram_line_cluster = function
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

let style_mermaid_row ~line_style ~label_style ~max_width row =
  let clipped =
    if Grapheme.display_width row <= max_width then row
    else Grapheme.truncate_to_width ~max_width row
  in
  let spans = ref [] in
  let cur_buf = Buffer.create (String.length clipped) in
  let cur_is_line = ref None in
  let flush () =
    if Buffer.length cur_buf > 0 then begin
      let style =
        match !cur_is_line with
        | Some true -> line_style
        | Some false | None -> label_style
      in
      spans := { text = Buffer.contents cur_buf; style; hyperlink = None } :: !spans;
      Buffer.clear cur_buf
    end
  in
  Grapheme.iter_clusters clipped (fun ~text ~start_offset ~end_offset ~cell_width:_ ->
      let cluster = String.sub text start_offset (end_offset - start_offset) in
      let is_line = is_diagram_line_cluster cluster in
      (match !cur_is_line with
      | Some prev when Bool.equal prev is_line -> ()
      | Some _ | None ->
          flush ();
          cur_is_line := Some is_line);
      Buffer.add_string cur_buf cluster);
  flush ();
  List.rev !spans

let try_render_mermaid_fence ~inner_w body_lines =
  if inner_w < 8 || List.length body_lines > max_inline_mermaid_lines then None
  else
    let code = String.concat "\n" body_lines in
    if
      String.length code > max_inline_mermaid_bytes
      || String.equal (String.trim code) ""
    then None
    else
      match Mermaid.render_adaptive ~cols:inner_w code with
      | Ok (_ :: _ as rows) -> Some rows
      | Ok [] | Error _ -> None

type fence_kind =
  | Pele_mermaid
  | Pele_chart
  | Pele_svg
  | Pele_graph
  | Score of { rhythm : bool }
  | Code

let fence_kind tag rest =
  match String.lowercase_ascii tag with
  | "mermaid" | "pele" | "xychart" | "xychart-beta" | "pie"
  | "quadrantchart" | "radar-beta" | "sankey-beta" | "treemap-beta"
  | "gantt" | "timeline" | "kanban" | "mindmap" | "venn-beta"
  | "gitgraph" | "wardley" | "ishikawa" | "cynefin" | "agentflow"
  | "eventmodeling" | "swimlane" | "railroad" | "c4" | "architecture"
  | "treeview" | "usecase" ->
      Pele_mermaid
  | "chart" -> Pele_chart
  | "svg" -> Pele_svg
  | "graph" -> Pele_graph
  | "alphatex" | "atex" -> Score { rhythm = String.equal rest "rhythm" }
  | _ -> Code

let span style text = { text; style; hyperlink = None }

let spans_width =
  List.fold_left (fun width s -> width + Grapheme.display_width s.text) 0

module Inline = Cmarkit.Inline
module Block = Cmarkit.Block

let[@inline] starts_at_exact text index prefix =
  let plen = String.length prefix in
  index + plen <= String.length text
  &&
  let rec loop k =
    k >= plen
    || (Char.equal (String.unsafe_get text (index + k)) (String.unsafe_get prefix k)
        && loop (k + 1))
  in
  loop 0

let bare_url text index =
  if index >= String.length text then false
  else
    match String.unsafe_get text index with
    | 'h' ->
        starts_at_exact text index "https://"
        || starts_at_exact text index "http://"
    | 'f' -> starts_at_exact text index "file://"
    | _ -> false

let bare_url_end text start =
  let rec scan index parens =
    if index >= String.length text then index
    else
      match text.[index] with
      | ' ' | '\t' | '\n' | '\r' | '<' | '>' | '"' | ']' -> index
      | '(' -> scan (index + 1) (parens + 1)
      | ')' when parens = 0 -> index
      | ')' -> scan (index + 1) (parens - 1)
      | _ -> scan (index + 1) parens
  in
  let rec trim stop =
    if stop <= start then start
    else
      match text.[stop - 1] with
      | '.' | ',' | ';' | ':' | '!' | '?' -> trim (stop - 1)
      | _ -> stop
  in
  trim (scan start 0)

let has_scheme ~name target =
  let length = String.length name in
  String.length target >= length
  &&
  let rec loop k =
    k >= length
    || (Char.equal
          (Char.lowercase_ascii (String.unsafe_get target k))
          (String.unsafe_get name k)
        && loop (k + 1))
  in
  loop 0

let safe_target target =
  not (String.equal target "")
  && not (has_scheme ~name:"data:" target)
  && String.equal (String.trim target) target
  && String.equal (Grapheme.sanitize_controls target) target
  && (not (Inline.Link.is_unsafe target)
      || has_scheme ~name:"file:" target)

let inline_image_def defs inline =
  let image =
    match inline with
    | Inline.Link (node, _) -> Inline.Link.text node
    | other -> other
  in
  match image with
  | Inline.Image (node, _) -> (
      match Inline.Link.reference_definition defs node with
      | Some (Cmarkit.Link_definition.Def (definition, _)) ->
          Option.bind (Cmarkit.Link_definition.dest definition)
            (fun (data_uri, _) -> Graphics.embedded_png_of_uri data_uri)
      | _ -> None)
  | _ -> None

let inline_rows ~(theme : Theme.t) ~defs ~osc8 ~embeds ~(base : Style.t) inline =
  let rows = ref [] and spans = ref [] in
  let emit style hyperlink text =
    if not (String.equal text "") then
      spans := { text; style; hyperlink } :: !spans
  in
  let newline () =
    rows := List.rev !spans :: !rows;
    spans := []
  in
  let link_style (style : Style.t) =
    Style.make ~fg:(Color.of_rgb theme.status_active) ~bg:style.bg
      ~attrs:Attr.(underline lor style.attrs) ()
  in
  let code_style (style : Style.t) =
    Style.make ~fg:(Color.of_rgb theme.text_bright)
      ~bg:(Color.of_rgb theme.surface_2) ~attrs:style.attrs ()
  in
  let note_style (style : Style.t) = Typography.whisper ~bg:style.bg theme in
  let embed_at text index =
    if Char.equal text.[index] '!' then
      List.find_opt (fun (embed : embed) -> starts_at_exact text index embed.raw) embeds
    else None
  in
  let render_text style link text =
    let length = String.length text in
    let rec scan start index =
      if index >= length then emit style link (String.sub text start (index - start))
      else
        match embed_at text index with
        | Some embed ->
            emit style link (String.sub text start (index - start));
            (match embed.shown with
            | Embed_link { label; uri } -> emit (link_style style) (Some uri) label
            | Embed_image { label; _ } | Embed_note label ->
                emit (note_style style) link label
            | Embed_audio { label; attachment } ->
                let shown =
                  if String.equal (String.trim label) "" then attachment else label
                in
                emit (Typography.accent ~bg:style.bg ~bold:true theme) link "[AUDIO] ";
                emit (note_style style) link shown
            | Embed_video { label; attachment; poster = _ } ->
                let shown =
                  if String.equal (String.trim label) "" then attachment else label
                in
                emit (Typography.accent ~bg:style.bg ~bold:true theme) link "[VIDEO] ";
                emit (note_style style) link shown
            | Embed_midi { label; attachment } ->
                let shown =
                  if String.equal (String.trim label) "" then attachment else label
                in
                emit (Typography.accent ~bg:style.bg ~bold:true theme) link "[MIDI] ";
                emit (note_style style) link shown
            | Embed_youtube { video_id; start_s; label } ->
                let base_uri = "https://www.youtube.com/watch?v=" ^ video_id in
                let uri =
                  match start_s with
                  | Some s when s > 0 -> base_uri ^ "&t=" ^ Int.to_string s ^ "s"
                  | Some _ | None -> base_uri
                in
                let shown =
                  match label with
                  | Some l when not (String.equal (String.trim l) "") -> "[YT] " ^ l
                  | Some _ | None -> "[YT] " ^ video_id
                in
                emit (link_style style) (Some uri) shown
            | Embed_document { label; attachment; format_badge; preview = _ } ->
                let shown =
                  if String.equal (String.trim label) "" then attachment else label
                in
                let badge =
                  let b = String.trim format_badge in
                  if String.equal b "" then "DOC" else b
                in
                emit (Typography.structure ~bg:style.bg ~bold:true theme) link
                  ("[" ^ badge ^ "] ");
                emit (note_style style) link shown);
            let stop = index + String.length embed.raw in
            scan stop stop
        | None ->
            if
              Option.is_none link
              && (match text.[index] with 'h' | 'f' -> bare_url text index | _ -> false)
            then begin
              let stop = bare_url_end text index in
              let uri = String.sub text index (stop - index) in
              if safe_target uri then begin
                emit style link (String.sub text start (index - start));
                emit (link_style style) (Some uri) uri;
                scan stop stop
              end
              else scan start stop
            end
            else scan start (index + 1)
    in
    scan 0 0
  in
  let rec render (style : Style.t) link = function
    | Inline.Inlines (children, _) -> List.iter (render style link) children
    | Inline.Text (text, _) ->
        if String.contains text '\n' then
          List.iteri
            (fun index line ->
              if index > 0 then newline ();
              render_text style link line)
            (String.split_on_char '\n' text)
        else render_text style link text
    | Inline.Break _ -> newline ()
    | Inline.Emphasis (em, _) ->
        render (Style.add_attr Attr.italic style) link (Inline.Emphasis.inline em)
    | Inline.Strong_emphasis (em, _) ->
        let strong =
          Style.make ~fg:(Color.of_rgb theme.text_bright) ~bg:style.bg
            ~attrs:Attr.(bold lor style.attrs) ()
        in
        render strong link (Inline.Emphasis.inline em)
    | Inline.Ext_strikethrough (struck, _) ->
        render (Style.add_attr Attr.strike style) link
          (Inline.Strikethrough.inline struck)
    | Inline.Code_span (code, _) ->
        let text = Inline.Code_span.code code in
        let span_style =
          match Code_lexer.css_color_literal text with
          | Some rgb ->
              (* Inline code previews a color only when its whole text is one
                 CSS color literal, the rule GitHub uses for colors in backticks. *)
              Style.with_attrs style.attrs
                (Code_lexer.style_of_token ~theme ~bg:style.bg (Code_lexer.Color_literal rgb))
          | None -> code_style style
        in
        emit span_style link text
    | Inline.Ext_math_span (math, _) ->
        let delimiter = if Inline.Math_span.display math then "$$" else "$" in
        emit (code_style style) link (delimiter ^ Inline.Math_span.tex math ^ delimiter)
    | Inline.Autolink (auto, _) ->
        let label, _ = Inline.Autolink.link auto in
        let target = if Inline.Autolink.is_email auto then "mailto:" ^ label else label in
        if safe_target target then emit (link_style style) (Some target) label
        else emit style link label
    | Inline.Link (node, _) -> render_link style link ~image:false node
    | Inline.Image (node, _) -> render_link style link ~image:true node
    | Inline.Raw_html (lines, _) ->
        List.iteri
          (fun index line ->
            if index > 0 then newline ();
            emit style link (Cmarkit.Block_line.tight_to_string line))
          lines
    | _ -> ()
  and render_link (style : Style.t) enclosing ~image node =
    let label = Inline.Link.text node in
    let definition = Inline.Link.reference_definition defs node in
    let target =
      match definition with
      | Some (Cmarkit.Link_definition.Def (definition, _)) -> (
          match Cmarkit.Link_definition.dest definition with
          | Some (url, _) when safe_target url -> Some url
          | Some _ | None -> None)
      | _ -> None
    in
    let link =
      if image && Option.is_some enclosing then enclosing
      else Option.fold ~none:enclosing ~some:Option.some target
    in
    let styled = if Option.is_some link then link_style style else style in
    if image then
      emit styled link (if Inline.is_empty label then "▧" else "▧ ");
    (match definition with
    | Some (Block.Footnote.Def _) ->
        emit styled link "[";
        render styled link label;
        emit styled link "]"
    | _ -> render styled link label);
    if not osc8 then
      Option.iter
        (fun url -> emit (Typography.whisper ~bg:style.bg theme) None (" (" ^ url ^ ")"))
        target
  in
  render base None inline;
  newline ();
  List.rev !rows

type line_prefix = {
  first : styled_span;
  rest : styled_span;
  first_row : int;
}

type line_layout = {
  base : Style.t;
  prefixes : line_prefix list;
}

let fit_prefix ~width select layout =
  let rec fit remaining visible = function
    | [] -> visible
    | _ when remaining <= 0 -> visible
    | prefix :: rest ->
        let span = select prefix in
        let used = Grapheme.display_width span.text in
        if used <= remaining then fit (remaining - used) (span :: visible) rest
        else visible
  in
  fit width [] layout.prefixes

(* Cmarkit 0.4.0 reparses each nested link label while looking for a valid
   destination. Deep bracket runs have exponential cost, even when the text
   has no link. Bound that recursion before using it on a live UI frame. *)
let safe_link_depth raw =
  let max_link_depth = 8 in
  let length = String.length raw in
  let rec backtick_run_end i =
    if i < length && raw.[i] = '`' then backtick_run_end (i + 1) else i
  in
  (* The next equal-width run closes a code span. Index it once so many
     unmatched runs take linear time too. Table cells parse independently. *)
  let code_closers = lazy (
    let closers = Hashtbl.create 16 in
    let previous = Hashtbl.create 8 in
    let rec index i =
      if i < length then
        match raw.[i] with
        | '\n' | '\r' | '|' ->
            Hashtbl.reset previous;
            index (i + 1)
        | '`' ->
            let next = backtick_run_end (i + 1) in
            let width = next - i in
            Option.iter
              (fun opener -> Hashtbl.add closers opener next)
              (Hashtbl.find_opt previous width);
            Hashtbl.replace previous width i;
            index next
        | _ -> index (i + 1)
    in
    index 0;
    closers)
  in
  let rec skip_indent i =
    if i < length && (raw.[i] = ' ' || raw.[i] = '\t') then skip_indent (i + 1)
    else i
  in
  let starts_item i =
    (i = 0 || raw.[i - 1] = '\n' || raw.[i - 1] = '\r')
    && i + 1 < length && (raw.[i + 1] = ' ' || raw.[i + 1] = '\t')
    && let content = skip_indent (i + 1) in
       content < length && raw.[content] <> '\n' && raw.[content] <> '\r'
  in
  let rec scan i depth blank opaque =
    if i >= length then true
    else
      match raw.[i] with
      | ('-' | '+' | '*') when starts_item i ->
          (* An unindented nonempty bullet interrupts the previous paragraph.
             Even adjacent tight-list items use independent inline parse state. *)
          scan (i + 1) 0 false false
      | '[' -> depth < max_link_depth && scan (i + 1) (depth + 1) false opaque
      | ']' ->
          (* These inline atoms may contain a literal closer. Count conservatively
             until the paragraph ends instead of trying to lex them twice. *)
          let depth = if opaque then depth else Int.max 0 (depth - 1) in
          scan (i + 1) depth false opaque
      | '`' ->
          (match Hashtbl.find_opt (Lazy.force code_closers) i with
          | Some next -> scan next depth false opaque
          | None -> scan (backtick_run_end (i + 1)) depth false (opaque || depth > 0))
      | '<' | '$' -> scan (i + 1) depth false (opaque || depth > 0)
      | '\\' when i + 1 < length ->
          (match raw.[i + 1] with
          | '[' | ']' | '\\' -> scan (i + 2) depth false opaque
          | '`' ->
              let next = backtick_run_end (i + 2) in
              (* An escaped run may open with a different width. Keep the
                 conservative paragraph fallback for that case. *)
              scan next depth false (opaque || (next > i + 2 && depth > 0))
          | _ -> scan (i + 1) depth false opaque)
      | '\n' | '\r' ->
          let next =
            if raw.[i] = '\r' && i + 1 < length && raw.[i + 1] = '\n' then i + 2
            else i + 1
          in
          if blank then scan next 0 true false else scan next depth true opaque
      | ' ' | '\t' -> scan (i + 1) depth blank opaque
      | _ -> scan (i + 1) depth false opaque
  in
  scan 0 0 true false

let render_literal ~width ~base_style raw =
  let width = Int.max 4 width in
  String.split_on_char '\n' raw
  |> List.concat_map (Grapheme.wrap_line ~width)
  |> List.map (fun text -> { spans = [ span base_style text ]; image_part = None })

let source_lines raw meta =
  let loc = Cmarkit.Meta.textloc meta in
  if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc then []
  else
    let first = Cmarkit.Textloc.first_byte loc in
    let last = Cmarkit.Textloc.last_byte loc in
    String.sub raw first (last - first + 1)
    |> String.split_on_char '\n'
    |> List.map (fun line ->
           if String.ends_with ~suffix:"\r" line then
             String.sub line 0 (String.length line - 1)
           else line)

(* Cmarkit's table extension requires both outer pipes. Preserve tables with
   optional outer pipes by retrying just the paragraph, outside code/HTML. *)
let table_without_outer_pipes ~defs raw meta =
  let has_pipe line = String.contains line '|' in
  let full_row line =
    String.starts_with ~prefix:"|" line && String.ends_with ~suffix:"|" line
  in
  let is_rule line =
    String.contains line '-'
    && String.for_all (function '|' | '-' | ':' | ' ' | '\t' -> true | _ -> false) line
  in
  let normalize line =
    let line = String.trim line in
    let line = if String.starts_with ~prefix:"|" line then line else "| " ^ line in
    if String.ends_with ~suffix:"|" line then line else line ^ " |"
  in
  match List.map String.trim (source_lines raw meta) with
  | header :: rule :: rest when has_pipe header && is_rule rule
      && not (full_row header && full_row rule) ->
      let rec table_rows = function
        | row :: tail when has_pipe row -> normalize row :: table_rows tail
        | lines -> lines
      in
      let source = String.concat "\n" (normalize header :: normalize rule :: table_rows rest) in
      let parsed = Cmarkit.Doc.of_string ~defs ~strict:false source |> Cmarkit.Doc.block in
      (match parsed with
      | Block.Ext_table _ | Block.Blocks (Block.Ext_table _ :: _, _) -> Some parsed
      | _ -> None)
  | _ -> None

let referenced_labels doc =
  let module Folder = Cmarkit.Folder in
  let module Labels = Cmarkit.Label.Map in
  let inline folder used = function
    | Inline.Link (node, _) | Inline.Image (node, _) ->
        let used =
          match Inline.Link.referenced_label node with
          | None -> used
          | Some label -> Labels.add (Cmarkit.Label.key label) () used
        in
        Folder.ret (Folder.fold_inline folder used (Inline.Link.text node))
    | _ -> Folder.default
  in
  Folder.fold_doc (Folder.make ~inline ()) Labels.empty doc

let alphatex_code_blocks raw =
  let module Folder = Cmarkit.Folder in
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:false raw in
  let block _folder acc = function
    | Block.Code_block (code, _) ->
        let closed =
          match Block.Code_block.layout code with
          | `Fenced { closing_fence; _ } -> Option.is_some closing_fence
          | `Indented -> false
        in
        let lang_tag, info_tail =
          Option.bind (Block.Code_block.info_string code) (fun (info, _) ->
              Block.Code_block.language_of_info_string info)
          |> Option.value ~default:("", "")
        in
        let acc =
          match fence_kind lang_tag info_tail, closed with
          | Score _, true ->
              let body =
                Block.Code_block.code code
                |> List.map Cmarkit.Block_line.to_string
                |> String.concat "\n"
              in
              body :: acc
          | Score _, false
          | (Pele_mermaid | Pele_chart | Pele_svg | Pele_graph | Code), (true | false) ->
              acc
        in
        Folder.ret acc
    | _ -> Folder.default
  in
  Folder.fold_doc (Folder.make ~block ()) [] doc |> List.rev

let code_blocks raw =
  let module Folder = Cmarkit.Folder in
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:false raw in
  let block _folder acc = function
    | Block.Code_block (code, _) ->
        let closed =
          match Block.Code_block.layout code with
          | `Fenced { closing_fence; _ } -> Option.is_some closing_fence
          | `Indented -> false
        in
        if not closed then Folder.ret acc
        else
          let lang_tag =
            Option.bind (Block.Code_block.info_string code) (fun (info, _) ->
                Block.Code_block.language_of_info_string info)
            |> Option.fold ~none:"" ~some:fst
          in
          let body =
            Block.Code_block.code code
            |> List.map Cmarkit.Block_line.to_string
            |> String.concat "\n"
          in
          Folder.ret ((lang_tag, body) :: acc)
    | _ -> Folder.default
  in
  Folder.fold_doc (Folder.make ~block ()) [] doc |> List.rev

type heading = { level : int; text : string }

let headings raw =
  let module Folder = Cmarkit.Folder in
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs:false raw in
  (* Block.t is extensible, so the cases other than a heading fold as usual
     and reach the headings nested in quotes and lists. *)
  let block _folder acc = function
    | Block.Heading (heading, _) ->
        let text =
          Inline.to_plain_text ~break_on_soft:false (Block.Heading.inline heading)
          |> List.map (String.concat "")
          |> String.concat " " |> String.trim
        in
        Folder.ret ({ level = Block.Heading.level heading; text } :: acc)
    | _ -> Folder.default
  in
  Folder.fold_doc (Folder.make ~block ()) [] doc |> List.rev

let image_dest_of_node defs node =
  match Inline.Link.reference_definition defs node with
  | Some (Cmarkit.Link_definition.Def (definition, _)) ->
      Option.map fst (Cmarkit.Link_definition.dest definition)
  | _ -> None

let strip_callout_inline (inline : Cmarkit.Inline.t) =
  let drop_leading_break = function
    | Inline.Break _ :: rest -> rest
    | xs -> xs
  in
  let split_first_line text =
    match String.index_opt text '\n' with
    | None -> (text, None)
    | Some idx ->
        let first = String.sub text 0 idx in
        let rest = String.sub text (idx + 1) (String.length text - idx - 1) in
        (first, if String.equal rest "" then None else Some rest)
  in
  match inline with
  | Inline.Text (text, meta) -> (
      let first, rest = split_first_line text in
      match parse_callout_marker first with
      | None -> None
      | Some kind ->
          let rem = Option.map (fun r -> Inline.Text (r, meta)) rest in
          Some (kind, rem))
  | Inline.Inlines (Inline.Text (text, tmeta) :: tail, meta) -> (
      let first, rest = split_first_line text in
      match parse_callout_marker first with
      | None -> None
      | Some kind ->
          let rem_nodes =
            match rest with
            | Some r -> Inline.Text (r, tmeta) :: tail
            | None -> drop_leading_break tail
          in
          let rem =
            match rem_nodes with
            | [] -> None
            | nodes -> Some (Inline.Inlines (nodes, meta))
          in
          Some (kind, rem))
  | _ -> None

let callout_of_quote inner_block =
  match inner_block with
  | Block.Paragraph (p, _) -> (
      match strip_callout_inline (Block.Paragraph.inline p) with
      | Some (kind, rem) -> Some (kind, rem, [])
      | None -> None)
  | Block.Blocks (Block.Paragraph (p, _) :: rest, _) -> (
      match strip_callout_inline (Block.Paragraph.inline p) with
      | Some (kind, rem) -> Some (kind, rem, rest)
      | None -> None)
  | _ -> None

let standalone_image_targets raw =
  if not (safe_link_depth raw) then []
  else
    let locs = String.contains raw '|' || String.contains raw '[' in
    let doc = Cmarkit.Doc.of_string ~strict:false ~locs raw in
    let defs = Cmarkit.Doc.defs doc in
    let rev_targets = ref [] in
    let rec walk = function
      | Block.Blocks (blocks, _) -> List.iter walk blocks
      | Block.Paragraph (p, meta) -> (
          match table_without_outer_pipes ~defs raw meta with
          | Some table -> walk table
          | None -> (
              match Block.Paragraph.inline p with
              | Inline.Image (node, _) ->
                  Option.iter
                    (fun dest -> rev_targets := dest :: !rev_targets)
                    (image_dest_of_node defs node)
              | _ -> ()))
      | Block.Block_quote (quote, _) -> (
          let inner_block = Block.Block_quote.block quote in
          match callout_of_quote inner_block with
          | Some (_, _, rest_blocks) -> List.iter walk rest_blocks
          | None -> walk inner_block)
      | Block.List (items, _) ->
          List.iter
            (fun (item, _) -> walk (Block.List_item.block item))
            (Block.List'.items items)
      | Block.Ext_footnote_definition (footnote, _) ->
          walk (Block.Footnote.block footnote)
      | _ -> ()
    in
    walk (Cmarkit.Doc.block doc);
    List.rev !rev_targets

let render_document ~(theme : Theme.t) ~width ~osc8 ~embeds ~(base_style : Style.t) raw =
  let bg = base_style.bg in
  let muted_style = Typography.whisper ~bg ~italic:false theme in
  let hairline_style = Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg () in
  let quote_rail_style = Style.make ~fg:(Color.of_rgb theme.border_inactive) ~bg () in
  let locs = String.contains raw '|' || String.contains raw '[' in
  let doc = Cmarkit.Doc.of_string ~strict:false ~locs raw in
  let defs = Cmarkit.Doc.defs doc in
  let used_labels =
    if Cmarkit.Label.Map.is_empty defs then Cmarkit.Label.Map.empty
    else referenced_labels doc
  in
  let out = ref [] and row_count = ref 0 in
  let push_lines lines =
    row_count := !row_count + List.length lines;
    out := List.rev_append lines !out
  in
  let inset layout ~first ~rest =
    { layout with prefixes = { first; rest; first_row = !row_count } :: layout.prefixes }
  in
  let fit = fit_prefix ~width:(width - 4) in
  let prefix layout =
    fit (fun p -> if p.first_row = !row_count then p.first else p.rest) layout
  in
  let continuation layout = fit (fun p -> p.rest) layout in
  let wrap layout spans =
    wrap_styled_spans ~width ~prefix:(prefix layout)
      ~continuation:(continuation layout) spans
  in
  let draw_rows layout rows = List.iter (fun row -> push_lines (wrap layout row)) rows in
  let draw_inlines layout inline =
    inline_rows ~theme ~defs ~osc8 ~embeds ~base:layout.base inline |> draw_rows layout
  in
  let attach_image ~source ~left_inset ~start =
    let count = !row_count - start in
    if count > 0 then begin
      let rows : Cell_grid.document_image_rows = { source; count } in
      let rec attach index = function
        | line :: tail when index >= 0 ->
            { line with image_part = Some { rows; index; left_inset } }
            :: attach (index - 1) tail
        | tail -> tail
      in
      out := attach (count - 1) !out
    end
  in
  let draw_embedded_image layout image =
    let left_inset = spans_width (continuation layout) in
    let cols = width - left_inset in
    let start = !row_count in
    let height =
      Int.min 8 (Int.max 3 ((cols * image.Graphics.height / image.width + 1) / 2))
    in
    let geometry =
      Printf.sprintf "%d×%d px" image.width image.height
      |> span (Typography.whisper ~bg theme)
    in
    draw_rows layout ([ geometry ] :: List.init (height - 1) (fun _ -> []));
    attach_image ~source:(Embedded_png image) ~left_inset ~start
  in
  (* A paragraph that holds only an image embed: its label, then rows the
     retained image covers once it loads. Until then, or when it cannot be
     drawn, the first of them shows [fallback]. *)
  let paragraph_image inline =
    List.find_map
      (fun (embed : embed) ->
        match (embed.shown, inline) with
        | ( Embed_image image
          | Embed_video { poster = Some image; _ }
          | Embed_document { preview = Some image; _ } ),
          Inline.Text (text, _)
          when image.rows > 0 && String.equal (String.trim text) embed.raw ->
            Some image
        | ( Embed_image image
          | Embed_video { poster = Some image; _ }
          | Embed_document { preview = Some image; _ } ),
          Inline.Image (node, _)
          when image.rows > 0 && Option.equal String.equal (image_dest_of_node defs node) (Some embed.raw) ->
            Some image
        | ( ( Embed_image _
            | Embed_video _
            | Embed_audio _
            | Embed_midi _
            | Embed_youtube _
            | Embed_document _
            | Embed_link _
            | Embed_note _ ),
            _ ) ->
            None)
      embeds
  in
  let draw_retained_image layout (image : embed_image) =
    let whisper = Typography.whisper ~bg theme in
    draw_rows layout [ [ span whisper image.label ] ];
    let start = !row_count in
    draw_rows layout ([ span whisper image.fallback ] :: List.init (image.rows - 1) (fun _ -> []));
    (* The embed list carries no MIME type, so the graphics layer asks the
       server for a PNG rendition where the terminal needs one. *)
    attach_image ~source:(Retained_image { path = image.path; mime_type = None })
      ~left_inset:(spans_width (continuation layout)) ~start
  in
  let draw_rule layout requested_width =
    let prefix = prefix layout in
    let count = Int.max 0 (Int.min requested_width (width - spans_width prefix)) in
    let rule =
      if count = 0 then ""
      else
        let seg = Glyph.to_utf8 Glyph.Box_h in
        let slen = String.length seg in
        let b = Bytes.create (count * slen) in
        for i = 0 to count - 1 do
          Bytes.blit_string seg 0 b (i * slen) slen
        done;
        Bytes.unsafe_to_string b
    in
    push_lines [ { spans = prefix @ [ span hairline_style rule ]; image_part = None } ]
  in
  let draw_code layout code =
    let lang_tag, info_tail =
      Option.bind (Block.Code_block.info_string code)
        (fun (info, _) -> Block.Code_block.language_of_info_string info)
      |> Option.value ~default:("", "")
    in
    let closed =
      match Block.Code_block.layout code with
      | `Fenced { closing_fence; _ } -> Option.is_some closing_fence
      | `Indented -> false
    in
    let body_lines = List.map Cmarkit.Block_line.to_string (Block.Code_block.code code) in
    let code_bg = Color.of_rgb theme.surface_0 in
    let code_pad = Typography.primary ~bg:code_bg theme in
    let gutter =
      span (Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg:code_bg ())
        (Glyph.to_utf8 Glyph.Left_rail ^ " ")
    in
    let layout = inset layout ~first:gutter ~rest:gutter in
    let inner_w = width - spans_width (continuation layout) in
    let draw rows =
      List.iter
        (fun spans ->
          wrap layout spans
          |> List.map (pad_line_to_width ~width ~pad_style:code_pad)
          |> push_lines)
        rows
    in
    if not (String.equal lang_tag "") then
      draw [ [ span (Typography.whisper ~bg:code_bg theme) lang_tag ] ];
    let body_start = !row_count in
    let kind = fence_kind lang_tag info_tail in
    let rendered =
      match kind, closed with
      | Pele_mermaid, true -> (
          match try_render_mermaid_fence ~inner_w body_lines with
          | None -> false
          | Some rows ->
              let line_style =
                Style.make ~fg:(Color.of_rgb theme.status_active) ~bg:code_bg ()
              in
              let label_style =
                Style.make ~fg:(Color.of_rgb theme.text_bright) ~bg:code_bg ()
              in
              draw (List.map (style_mermaid_row ~line_style ~label_style ~max_width:inner_w) rows);
              true)
      | Score { rhythm }, true -> (
          let source = String.concat "\n" body_lines in
          match Alphatex.render_tab ~rhythm ~max_width:inner_w source with
          | Ok rows ->
              draw (List.map (fun row -> [ span code_pad row ]) rows);
              true
          | Error failure ->
              let hint_style = Typography.whisper ~bg:code_bg theme in
              draw
                [
                  [
                    span hint_style
                      (Alphatex.failure_text failure
                       ^ " · /score to open graphical sheet & audio (악보·오디오 열기)");
                  ];
                ];
              false)
      | (Pele_chart | Pele_svg | Pele_graph), true
      | (Pele_mermaid | Pele_chart | Pele_svg | Pele_graph | Score _), false
      | Code, (true | false) ->
          false
    in
    if not rendered then begin
      Code_lexer.rows_of_source ~language:(Code_lexer.language_of_tag lang_tag)
        (String.concat "\n" body_lines)
      |> List.map
           (List.map (fun (seg : Code_lexer.segment) ->
                span (Code_lexer.style_of_token ~theme ~bg:code_bg seg.kind) seg.text))
      |> draw
    end;
    (match kind, closed with
    | (Pele_mermaid | Pele_chart | Pele_svg | Pele_graph), true
      when List.length body_lines <= max_inline_mermaid_lines ->
        let source = String.concat "\n" body_lines in
        let image_source_opt =
          match kind, rendered with
          | Pele_mermaid, true -> Some (Cell_grid.Mermaid source)
          | Pele_mermaid, false ->
              Some
                (Cell_grid.Pele_scene
                   { format = Cell_grid.Pele_mermaid; source })
          | Pele_chart, (true | false) ->
              Some
                (Cell_grid.Pele_scene
                   { format = Cell_grid.Pele_chart; source })
          | Pele_svg, (true | false) ->
              Some
                (Cell_grid.Pele_scene { format = Cell_grid.Pele_svg; source })
          | Pele_graph, (true | false) ->
              Some
                (Cell_grid.Pele_scene
                   { format = Cell_grid.Pele_graph; source })
          | (Score _ | Code), (true | false) -> None
        in
        (match image_source_opt with
        | Some image_source
          when String.length source <= max_inline_mermaid_bytes
               && not (String.equal (String.trim source) "") ->
            if
              (not rendered)
              && !row_count - body_start < min_pele_placeholder_rows
            then begin
              let need = min_pele_placeholder_rows - (!row_count - body_start) in
              draw (List.init need (fun _ -> []))
            end;
            if !row_count - body_start >= 2 then
              attach_image ~source:image_source ~left_inset:(width - inner_w)
                ~start:body_start
        | Some _ | None -> ())
    | (Pele_mermaid | Pele_chart | Pele_svg | Pele_graph | Score _ | Code), (true | false) ->
        ())
  in
  let draw_table layout table =
    let separator = span hairline_style (" " ^ Glyph.to_utf8 Glyph.Box_v ^ " ") in
    let separator_width = spans_width [ separator ] in
    let row_width = width - spans_width (continuation layout) in
    let columns = Block.Table.col_count table in
    let header_style =
      Typography.structure ~bg:(Color.of_rgb theme.surface_2) ~bold:true theme
    in
    let rows =
      List.map
        (fun ((row, _), _) ->
          match row with
          | `Header cells -> `Cells (header_style, List.map fst cells)
          | `Sep _ -> `Rule
          | `Data cells -> `Cells (layout.base, List.map fst cells))
        (Block.Table.rows table)
    in
    let equal_share = (row_width - (separator_width * (columns - 1))) / Int.max 1 columns in
    if equal_share < min_wrap_width then
      (* Too narrow for cells side by side: each cell gets its own rows. *)
      List.iter
        (function
          | `Rule -> ()
          | `Cells (style, cells) ->
              draw_rule layout row_width;
              List.iter
                (fun cell ->
                  let marker = span hairline_style (Glyph.to_utf8 Glyph.Box_v ^ " ") in
                  let padding = span style "  " in
                  let cell_layout = inset layout ~first:marker ~rest:padding in
                  draw_inlines { cell_layout with base = style } cell)
                cells)
        rows
    else begin
      (* Each cell's unwrapped lines, one entry per column. *)
      let rows =
        List.map
          (function
            | `Rule -> `Rule
            | `Cells (style, cells) ->
                let cells = List.filteri (fun i _ -> i < columns) cells in
                `Cells
                  ( style,
                    List.map (inline_rows ~theme ~defs ~osc8 ~embeds ~base:style) cells
                    @ List.init (columns - List.length cells) (fun _ -> []) ))
          rows
      in
      (* Size each column from its text, as [wrap_styled_spans] breaks it: at
         spaces inside a span and between spans. A column that has to wrap
         keeps the wrapper's minimum width, so its lines never spill into the
         next column. *)
      let min_content = Array.make columns 1 and max_content = Array.make columns 1 in
      let word_width (sp : styled_span) =
        String.split_on_char ' ' sp.text
        |> List.fold_left (fun acc word -> Int.max acc (Grapheme.display_width word)) 0
      in
      List.iter
        (function
          | `Rule -> ()
          | `Cells (_, cells) ->
              List.iteri
                (fun i lines ->
                  List.iter
                    (fun spans ->
                      max_content.(i) <- Int.max max_content.(i) (spans_width spans);
                      List.iter
                        (fun sp -> min_content.(i) <- Int.max min_content.(i) (word_width sp))
                        spans)
                    lines)
                cells)
        rows;
      let widths =
        Layout.fit_content ~total:row_width ~gap:separator_width
          (List.init columns (fun i ->
               {
                 Layout.min_content =
                   Int.max min_content.(i) (Int.min max_content.(i) min_wrap_width);
                 max_content = max_content.(i);
               }))
      in
      let table_width = List.fold_left ( + ) (separator_width * (columns - 1)) widths in
      let draw_cells style cells =
        let rec join = function
          | cells when List.for_all (function _, [] -> true | _, _ :: _ -> false) cells -> ()
          | cells ->
              let parts, remaining =
                List.split
                  (List.map
                     (fun (column_width, lines) ->
                       let line, rest =
                         match lines with
                         | [] -> ({ spans = []; image_part = None }, [])
                         | current :: rest -> (current, rest)
                       in
                       ( (pad_line_to_width ~width:column_width ~pad_style:style line).spans,
                         (column_width, rest) ))
                     cells)
              in
              let rec join_cells = function
                | [] -> []
                | [ cell ] -> cell
                | cell :: rest -> cell @ (separator :: join_cells rest)
              in
              push_lines [ { spans = prefix layout @ join_cells parts; image_part = None } ];
              join remaining
        in
        join
          (List.map2
             (fun column_width lines ->
               ( column_width,
                 List.concat_map
                   (wrap_styled_spans ~width:column_width ~prefix:[] ~continuation:[])
                   lines ))
             widths cells)
      in
      List.iter
        (function
          | `Rule -> draw_rule layout table_width
          | `Cells (style, cells) -> draw_cells style cells)
        rows
    end
  in
  let rec render layout = function
    | Block.Blocks (blocks, _) -> List.iter (render layout) blocks
    | Block.Blank_line _ -> draw_rows layout [ [] ]
    | Block.Paragraph (p, meta) -> (
        match table_without_outer_pipes ~defs raw meta with
        | Some table -> render layout table
        | None -> (
            let inline = Block.Paragraph.inline p in
            match paragraph_image inline with
            | Some image -> draw_retained_image layout image
            | None ->
                draw_inlines layout inline;
                Option.iter (draw_embedded_image layout) (inline_image_def defs inline)))
    | Block.Block_quote (quote, _) -> (
        let inner_block = Block.Block_quote.block quote in
        match callout_of_quote inner_block with
        | Some (kind, first_inline_opt, rest_blocks) ->
            let badge_style, badge_label =
              match kind with
              | Callout_note ->
                  (Typography.status ~bg ~bold:true theme Theme.Status_active, "ℹ Note")
              | Callout_tip ->
                  (Typography.status ~bg ~bold:true theme Theme.Status_ok, "✦ Tip")
              | Callout_important ->
                  (Typography.accent ~bg ~bold:true theme, "◈ Important")
              | Callout_warning ->
                  (Typography.status ~bg ~bold:true theme Theme.Status_attention, "⚠ Warning")
              | Callout_caution ->
                  (Typography.status ~bg ~bold:true theme Theme.Status_critical, "⛔ Caution")
            in
            let rail = span badge_style (Glyph.to_utf8 Glyph.Left_rail ^ " ") in
            let quoted = inset layout ~first:rail ~rest:rail in
            let body_layout = { quoted with base = Typography.primary ~bg theme } in
            draw_rows quoted [ [ span badge_style badge_label ] ];
            Option.iter (draw_inlines body_layout) first_inline_opt;
            List.iter (render body_layout) rest_blocks
        | None ->
            let rail = span quote_rail_style (Glyph.to_utf8 Glyph.Left_rail ^ " ") in
            let quoted = inset layout ~first:rail ~rest:rail in
            render { quoted with base = Typography.whisper ~bg theme } inner_block)
    | Block.Heading (h, _) ->
        let level = Block.Heading.level h in
        let inline = Block.Heading.inline h in
        let style =
          if level <= 2 then Typography.anchor ~bg theme
          else Typography.structure ~bg ~bold:true theme
        in
        draw_inlines { layout with base = style } inline;
        if level = 1 then begin
          let text = String.concat " " (Inline.to_plain_text ~break_on_soft:false inline |> List.map (String.concat "")) in
          draw_rule layout (Int.max 12 (Grapheme.display_width text + 2))
        end
    | Block.Thematic_break _ -> draw_rule layout width
    | Block.Code_block (code, _) | Block.Ext_math_block (code, _) -> draw_code layout code
    | Block.Html_block (lines, _) ->
        List.map (fun (text, _) -> [ span layout.base text ]) lines |> draw_rows layout
    | Block.List (items, _) -> List.iter (render_item layout) (Block.List'.items items)
    | Block.Ext_table (table, _) -> draw_table layout table
    | Block.Ext_footnote_definition (footnote, _) ->
        let label = "[" ^ Cmarkit.Label.text_to_string (Block.Footnote.label footnote) ^ "]: " in
        render (hanging layout (Typography.structure ~bg theme) label)
          (Block.Footnote.block footnote)
    | Block.Link_reference_definition (definition, meta) ->
        let referenced =
          Cmarkit.Link_definition.defined_label definition
          |> Option.exists (fun label ->
                 Cmarkit.Label.Map.mem (Cmarkit.Label.key label) used_labels)
        in
        (* Log lines such as "[ERROR]: timeout" also parse as definitions. *)
        if not referenced then
          source_lines raw meta
          |> List.map (fun text -> [ span layout.base text ])
          |> draw_rows layout
    | _ -> ()
  and hanging layout style text =
    let first = span style text in
    let rest = span layout.base (String.make (Grapheme.display_width text) ' ') in
    inset layout ~first ~rest
  and render_item layout (item, _) =
    let glyph marker = Glyph.to_utf8 marker in
    let marker, style =
      match Block.List_item.ext_task_marker item with
      | Some (codepoint, _) -> (
          match Block.List_item.task_status_of_task_marker codepoint with
          | `Checked -> glyph Glyph.Check_mark, Typography.status ~bg ~bold:true theme Theme.Status_ok
          | `Unchecked -> glyph Glyph.Live_idle, muted_style
          | `Cancelled -> "−", muted_style
          | `Other marker ->
              let text = Buffer.create 4 in
              Buffer.add_utf_8_uchar text marker;
              Buffer.contents text, muted_style)
      | None ->
          let marker, _ = Block.List_item.marker item in
          match marker with
          | "-" | "*" | "+" -> glyph Glyph.Separator_dot, Typography.accent ~bg ~bold:true theme
          | marker -> marker, Typography.structure ~bg theme
    in
    let inner = hanging layout style (marker ^ " ") in
    match Block.List_item.block item with
    | Block.Blocks ([], _) -> draw_rows inner [ [] ]
    | body -> render inner body
  in
  let layout = { base = base_style; prefixes = [] } in
  render layout (Cmarkit.Doc.block doc);
  match !out with
  | [] -> [ { spans = []; image_part = None } ]
  | rows -> List.rev rows

module Md_cache_key = struct
  type t = {
    theme : Theme.t;
    base_style : Style.t;
    width : int;
    osc8 : bool;
    embeds : embed list;
    raw : string;
  }

  let equal a b =
    Int.equal a.width b.width
    && Bool.equal a.osc8 b.osc8
    && (a.theme == b.theme || a.theme = b.theme)
    && Style.equal a.base_style b.base_style
    && a.embeds = b.embeds
    && (a.raw == b.raw || String.equal a.raw b.raw)

  let hash k =
    let h = Hashtbl.hash k.raw in
    let h = (h * 31) lxor k.width in
    let h = (h * 31) lxor (if k.osc8 then 1 else 0) in
    let h = (h * 31) lxor Hashtbl.hash k.embeds in
    let h = (h * 31) lxor (Hashtbl.hash k.theme.preset) in
    let h = (h * 31) lxor k.theme.surface_0 lxor k.theme.text_primary in
    (h * 31) lxor (Hashtbl.hash k.base_style)
end

module Md_cache_tbl = Hashtbl.Make (Md_cache_key)

let md_render_cache_mu = Stdlib.Mutex.create ()
let md_render_cache : rendered_line list Md_cache_tbl.t =
  Md_cache_tbl.create 128

let md_render_cache_bytes = ref 0
let max_md_render_cache_entries = 256
let max_md_render_cache_entry_bytes = 524_288
let max_md_render_cache_total_bytes = 4 * 1024 * 1024

let render_lines_uncached ~(theme : Theme.t) ~width ?(osc8 = true) ?(embeds = []) ?base_style raw =
  let width = Int.max 8 width in
  let base_style = Option.value base_style ~default:(Typography.primary theme) in
  if safe_link_depth raw then render_document ~theme ~width ~osc8 ~embeds ~base_style raw
  else render_literal ~width ~base_style raw

let render_lines ~(theme : Theme.t) ~width ?(osc8 = true) ?(embeds = []) ?base_style raw =
  let width = Int.max 8 width in
  let base_style = Option.value base_style ~default:(Typography.primary theme) in
  let raw_bytes = String.length raw in
  if raw_bytes > max_md_render_cache_entry_bytes then
    render_lines_uncached ~theme ~width ~osc8 ~embeds ~base_style raw
  else
    let key = { Md_cache_key.theme; base_style; width; osc8; embeds; raw } in
    match
      Stdlib.Mutex.protect md_render_cache_mu (fun () ->
          Md_cache_tbl.find_opt md_render_cache key)
    with
    | Some hit -> hit
    | None ->
        let rendered = render_lines_uncached ~theme ~width ~osc8 ~embeds ~base_style raw in
        Stdlib.Mutex.protect md_render_cache_mu (fun () ->
            if
              Md_cache_tbl.length md_render_cache >= max_md_render_cache_entries
              || !md_render_cache_bytes + raw_bytes > max_md_render_cache_total_bytes
            then begin
              Md_cache_tbl.clear md_render_cache;
              md_render_cache_bytes := 0
            end;
            if not (Md_cache_tbl.mem md_render_cache key) then
              md_render_cache_bytes := !md_render_cache_bytes + raw_bytes;
            Md_cache_tbl.replace md_render_cache key rendered);
        rendered

let draw_line grid ~(rect : Rect.t) ?(osc8 = true) (line : rendered_line) =
  let x = ref rect.x in
  List.iter
    (fun (span : styled_span) ->
      if !x < Rect.right rect && String.length span.text > 0 then begin
        let style =
          match (osc8, span.hyperlink) with
          | true, Some uri ->
              Style.with_hyperlink (Cell_grid.intern_hyperlink grid uri) span.style
          | _ -> span.style
        in
        x := !x + Cell_grid.put_text ~clip:rect grid ~x:!x ~y:rect.y ~style span.text
      end)
    line.spans;
  Option.iter (Cell_grid.register_document_image_part grid ~rect) line.image_part

let link_first_lines lines =
  let _, firsts =
    List.fold_left
      (fun (index, firsts) (line : rendered_line) ->
        let firsts =
          List.fold_left
            (fun firsts (span : styled_span) ->
              match span.hyperlink with
              | Some uri
                when not
                       (List.exists
                          (fun (seen, _) -> String.equal seen uri)
                          firsts) ->
                  (uri, index) :: firsts
              | Some _ | None -> firsts)
            firsts line.spans
        in
        (index + 1, firsts))
      (0, []) lines
  in
  List.rev firsts

let reverse_link uri (line : rendered_line) =
  {
    line with
    spans =
      List.map
        (fun (span : styled_span) ->
          if Option.equal String.equal span.hyperlink (Some uri) then
            { span with style = Style.add_attr Attr.reverse span.style }
          else span)
        line.spans;
  }

let draw grid ~(rect : Rect.t) ~(theme : Theme.t) ?(osc8 = true) ?(scroll = 0)
    ?selected_link ?embeds raw =
  if Rect.is_empty rect then 0
  else
    let lines = render_lines ~theme ~width:rect.w ~osc8 ?embeds raw in
    let lines =
      match selected_link with
      | Some uri -> List.map (reverse_link uri) lines
      | None -> lines
    in
    let total = List.length lines in
    let max_start = Int.max 0 (total - rect.h) in
    let start = Int.max 0 (Int.min max_start scroll) in
    let visible = Int.min rect.h (total - start) in
    if visible > 0 then begin
      let bg = Color.of_rgb theme.surface_1 in
      let clear_style = Typography.primary ~bg theme in
      let fill_rect = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:visible in
      Cell_grid.fill_rect ~clip:rect grid ~rect:fill_rect ~style:clear_style ();
      let rec drop k xs =
        if k <= 0 then xs
        else match xs with [] -> [] | _ :: rest -> drop (k - 1) rest
      in
      let rec paint i = function
        | [] -> ()
        | line :: rest ->
            if i < visible then begin
              let row_rect = Rect.make ~x:rect.x ~y:(rect.y + i) ~w:rect.w ~h:1 in
              draw_line grid ~rect:row_rect ~osc8 line;
              paint (i + 1) rest
            end
      in
      paint 0 (drop start lines)
    end;
    total
