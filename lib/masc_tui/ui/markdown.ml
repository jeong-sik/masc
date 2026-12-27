module Rect = Masc_tui_core.Rect
module Theme = Masc_tui_core.Theme
module Attr = Masc_tui_term.Attr
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style
module Cell_grid = Masc_tui_term.Cell_grid

type styled_span = Markdown_line.span = {
  text : string;
  style : Style.t;
  hyperlink : string option;
}

type rendered_line = Markdown_line.t = {
  spans : styled_span list;
  image_part : Cell_grid.document_image_part option;
}

type embed_image = Markdown_inline.embed_image = {
  label : string;
  path : string;
  rows : int;
  fallback : string;
}

type embed_shown = Markdown_inline.embed_shown =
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

type embed = Markdown_inline.embed = { raw : string; shown : embed_shown }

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

let render ~theme ~width ~osc8 ~embeds ~base_style raw =
  match Markdown_source.parse raw with
  | Some source ->
      Markdown_blocks.lines ~theme ~width ~osc8 ~embeds ~base:base_style source
  | None -> Markdown_line.literal ~width ~base_style raw

let render_lines ~(theme : Theme.t) ~width ?(osc8 = true) ?(embeds = []) ?base_style raw =
  let width = Int.max 8 width in
  let base_style = Option.value base_style ~default:(Typography.primary theme) in
  let raw_bytes = String.length raw in
  if raw_bytes > max_md_render_cache_entry_bytes then
    render ~theme ~width ~osc8 ~embeds ~base_style raw
  else
    let key = { Md_cache_key.theme; base_style; width; osc8; embeds; raw } in
    match
      Stdlib.Mutex.protect md_render_cache_mu (fun () ->
          Md_cache_tbl.find_opt md_render_cache key)
    with
    | Some hit -> hit
    | None ->
        let rendered = render ~theme ~width ~osc8 ~embeds ~base_style raw in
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

let draw_lines grid ~(rect : Rect.t) ~(theme : Theme.t) ?(osc8 = true)
    ?(scroll = 0) lines =
  if Rect.is_empty rect then 0
  else
    let total = List.length lines in
    let max_start = Int.max 0 (total - rect.h) in
    let start = Int.max 0 (Int.min max_start scroll) in
    let visible = Int.min rect.h (total - start) in
    if visible > 0 then begin
      let bg = Color.of_rgb theme.surface_1 in
      let clear_style = Typography.primary ~bg theme in
      let fill_rect = Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:visible in
      Cell_grid.fill_rect ~clip:rect grid ~rect:fill_rect ~style:clear_style ();
      let rec paint i = function
        | [] -> ()
        | line :: rest ->
            if i < visible then begin
              let row_rect = Rect.make ~x:rect.x ~y:(rect.y + i) ~w:rect.w ~h:1 in
              draw_line grid ~rect:row_rect ~osc8 line;
              paint (i + 1) rest
            end
      in
      paint 0 (List.drop start lines)
    end;
    total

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
    draw_lines grid ~rect ~theme ~osc8 ~scroll lines
