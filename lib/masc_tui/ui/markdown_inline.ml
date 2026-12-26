module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Theme = Masc_tui_core.Theme
module Block = Cmarkit.Block
module Inline = Cmarkit.Inline
module Line = Markdown_line
module Source = Markdown_source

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

(* ------------------------------------------------------------------ *)
(* Links written without any mark *)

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
  match text.[index] with
  | 'h' -> starts_at_exact text index "https://" || starts_at_exact text index "http://"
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

(* ------------------------------------------------------------------ *)
(* The rows being written *)

type writer = {
  source : Source.t;
  theme : Theme.t;
  osc8 : bool;
  embeds : embed list;
  mutable ended : Line.span list list;  (* rows, newest first, as in [spans] *)
  mutable spans : Line.span list;
}

let emit w style hyperlink text =
  if not (String.equal text "") then
    w.spans <- { Line.text; style; hyperlink } :: w.spans

let newline w =
  w.ended <- List.rev w.spans :: w.ended;
  w.spans <- []

let link_style w (style : Style.t) =
  Style.make ~fg:(Color.of_rgb w.theme.status_active) ~bg:style.bg
    ~attrs:Attr.(underline lor style.attrs) ()

let code_style w (style : Style.t) =
  Style.make ~fg:(Color.of_rgb w.theme.text_bright)
    ~bg:(Color.of_rgb w.theme.surface_2) ~attrs:style.attrs ()

let named name ~otherwise =
  if String.equal (String.trim name) "" then otherwise else name

let emit_embed w (style : Style.t) link shown =
  let quiet = Typography.whisper ~bg:style.bg w.theme in
  let attached kind ~label ~attachment =
    emit w (Typography.accent ~bg:style.bg ~bold:true w.theme) link ("[" ^ kind ^ "] ");
    emit w quiet link (named label ~otherwise:attachment)
  in
  match shown with
  | Embed_link { label; uri } -> emit w (link_style w style) (Some uri) label
  | Embed_image { label; _ } | Embed_note label -> emit w quiet link label
  | Embed_audio { label; attachment } -> attached "AUDIO" ~label ~attachment
  | Embed_video { label; attachment; poster = _ } -> attached "VIDEO" ~label ~attachment
  | Embed_midi { label; attachment } -> attached "MIDI" ~label ~attachment
  | Embed_youtube { video_id; start_s; label } ->
      let start =
        match start_s with
        | Some seconds when seconds > 0 -> Printf.sprintf "&t=%ds" seconds
        | Some _ | None -> ""
      in
      emit w (link_style w style)
        (Some ("https://www.youtube.com/watch?v=" ^ video_id ^ start))
        ("[YT] " ^ named (Option.value label ~default:"") ~otherwise:video_id)
  | Embed_document { label; attachment; format_badge; preview = _ } ->
      let badge = named (String.trim format_badge) ~otherwise:"DOC" in
      emit w (Typography.structure ~bg:style.bg ~bold:true w.theme) link ("[" ^ badge ^ "] ");
      emit w quiet link (named label ~otherwise:attachment)

(* A run of plain text. An embed is drawn wherever it is written, a bare URL
   only outside a link. *)
let emit_text w style link text =
  let length = String.length text in
  let embed_at index =
    if Char.equal text.[index] '!' then
      List.find_opt (fun embed -> starts_at_exact text index embed.raw) w.embeds
    else None
  in
  let rec scan start index =
    let before () = emit w style link (String.sub text start (index - start)) in
    if index >= length then before ()
    else
      match embed_at index with
      | Some embed ->
          before ();
          emit_embed w style link embed.shown;
          let stop = index + String.length embed.raw in
          scan stop stop
      | None when Option.is_none link && bare_url text index ->
          let stop = bare_url_end text index in
          let uri = String.sub text index (stop - index) in
          if Source.safe_target uri then begin
            before ();
            emit w (link_style w style) (Some uri) uri;
            scan stop stop
          end
          else scan start stop
      | None -> scan start (index + 1)
  in
  scan 0 0

let emit_lines w lines emit_line =
  List.iteri
    (fun index line ->
      if index > 0 then newline w;
      emit_line line)
    lines

let label_style w style link = if Option.is_some link then link_style w style else style

let safe_target w node =
  match Source.target w.source node with
  | Some target when Source.safe_target target -> Some target
  | Some _ | None -> None

let show_target w (style : Style.t) target =
  if not w.osc8 then
    Option.iter
      (fun url ->
        emit w (Typography.whisper ~bg:style.bg w.theme) None (" (" ^ url ^ ")"))
      target

let rec draw w (style : Style.t) link = function
  | Inline.Inlines (children, _) -> List.iter (draw w style link) children
  | Inline.Text (text, _) ->
      emit_lines w (String.split_on_char '\n' text) (emit_text w style link)
  | Inline.Break _ -> newline w
  | Inline.Emphasis (em, _) ->
      draw w (Style.add_attr Attr.italic style) link (Inline.Emphasis.inline em)
  | Inline.Strong_emphasis (em, _) ->
      let strong =
        Style.make ~fg:(Color.of_rgb w.theme.text_bright) ~bg:style.bg
          ~attrs:Attr.(bold lor style.attrs) ()
      in
      draw w strong link (Inline.Emphasis.inline em)
  | Inline.Ext_strikethrough (struck, _) ->
      draw w (Style.add_attr Attr.strike style) link (Inline.Strikethrough.inline struck)
  | Inline.Code_span (code, _) ->
      let text = Inline.Code_span.code code in
      let style =
        match Code_lexer.css_color_literal text with
        | Some rgb ->
            (* Inline code previews a color only when its whole text is one CSS
               color literal, the rule GitHub uses for colors in backticks. *)
            Style.with_attrs style.attrs
              (Code_lexer.style_of_token ~theme:w.theme ~bg:style.bg
                 (Code_lexer.Color_literal rgb))
        | None -> code_style w style
      in
      emit w style link text
  | Inline.Ext_math_span (math, _) ->
      let delimiter = if Inline.Math_span.display math then "$$" else "$" in
      emit w (code_style w style) link (delimiter ^ Inline.Math_span.tex math ^ delimiter)
  | Inline.Autolink (auto, _) ->
      let label, _ = Inline.Autolink.link auto in
      let target = if Inline.Autolink.is_email auto then "mailto:" ^ label else label in
      if Source.safe_target target then emit w (link_style w style) (Some target) label
      else emit w style link label
  | Inline.Link (node, _) -> draw_link w style link node
  | Inline.Image (node, _) -> draw_image w style link node
  | Inline.Raw_html (lines, _) ->
      emit_lines w lines (fun line ->
          emit w style link (Cmarkit.Block_line.tight_to_string line))
  | _ -> ()

and draw_link w style enclosing node =
  let target = safe_target w node in
  draw_label w style ~link:(if Option.is_some target then target else enclosing) node;
  show_target w style target

(* An image inside a link goes where the link goes. *)
and draw_image w style enclosing node =
  let target = safe_target w node in
  let link = if Option.is_some enclosing then enclosing else target in
  let mark = if Inline.is_empty (Inline.Link.text node) then "▧" else "▧ " in
  emit w (label_style w style link) link mark;
  draw_label w style ~link node;
  show_target w style target

and draw_label w style ~link node =
  let style = label_style w style link in
  let label = Inline.Link.text node in
  match Source.definition w.source node with
  | Some (Block.Footnote.Def _) ->
      emit w style link "[";
      draw w style link label;
      emit w style link "]"
  | _ -> draw w style link label

let rows ~source ~theme ~osc8 ~embeds ~base inline =
  let w = { source; theme; osc8; embeds; ended = []; spans = [] } in
  draw w base None inline;
  newline w;
  List.rev w.ended

let alone ~source ~embeds inline =
  let is_written_as raw =
    match inline with
    | Inline.Text (text, _) -> String.equal (String.trim text) raw
    | Inline.Image (node, _) ->
        Option.equal String.equal (Source.target source node) (Some raw)
    | _ -> false
  in
  List.find_map
    (fun { raw; shown } ->
      match shown with
      | Embed_image image
      | Embed_video { poster = Some image; _ }
      | Embed_document { preview = Some image; _ }
        when image.rows > 0 && is_written_as raw ->
          Some image
      | Embed_image _ | Embed_video _ | Embed_audio _ | Embed_midi _
      | Embed_youtube _ | Embed_document _ | Embed_link _ | Embed_note _ ->
          None)
    embeds
