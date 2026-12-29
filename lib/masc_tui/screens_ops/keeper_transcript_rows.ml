open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_store

(* --- Tab 1: Claude-Code-Grade Chat & Stream --- *)

type transcript_row = {
  rail_rgb : Theme.rgb option;
  prefix : string;
  prefix_fg : Theme.rgb;
  prefix_attrs : Attr.t;
  spans : Markdown.styled_span list;
  image_part : Cell_grid.document_image_part option;
  right_meta : string option;
  right_meta_fg : Theme.rgb option;
  right_meta_attrs : Attr.t;
  bg_rgb : Theme.rgb;
  full_bleed_bg : bool;
}

let make_row ?rail_rgb ?(prefix = "") ~prefix_fg ?(prefix_attrs = Attr.none)
    ?right_meta ?right_meta_fg ?(right_meta_attrs = Attr.italic) ~bg_rgb
    ?(full_bleed_bg = false) ?image_part spans =
  {
    rail_rgb;
    prefix;
    prefix_fg;
    prefix_attrs;
    spans;
    image_part;
    right_meta;
    right_meta_fg;
    right_meta_attrs;
    bg_rgb;
    full_bleed_bg;
  }

let single_span_row ?rail_rgb ?(prefix = "") ~prefix_fg
    ?(prefix_attrs = Attr.none) ?right_meta ?right_meta_fg
    ?(right_meta_attrs = Attr.italic) ~text ~text_fg ~bg_rgb
    ?(attrs = Attr.none) ?(full_bleed_bg = false) () =
  let bg = Color.of_rgb bg_rgb in
  make_row ?rail_rgb ~prefix ~prefix_fg ~prefix_attrs ?right_meta ?right_meta_fg
    ~right_meta_attrs ~bg_rgb ~full_bleed_bg
    [
      {
        Markdown.text;
        style = Style.make ~fg:(Color.of_rgb text_fg) ~bg ~attrs ();
        hyperlink = None;
      };
    ]

let blank_row ~bg_rgb =
  make_row ~prefix_fg:bg_rgb ~bg_rgb []


(* [Ops_common.say] for a language on its own: the history rows are laid out
   from a {!Keeper_history_rows.history_layout}, which carries the language and not the model. *)
let say_in (lang : Say.lang) ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

(* Summarize tool args/output cleanly so raw JSON walls and secrets never flood Chat. *)
let concise_tool_preview ~max_w raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then ""
  else
    let sanitize_one_line s =
      let scrubbed = Ops_common.scrub_secrets_in_text s in
      let clean =
        String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) scrubbed
      in
      if Json_tree.is_secret_value clean then "[redacted]" else clean
    in
    let one_line =
      match Yojson.Safe.from_string trimmed with
      | json -> (
          match Ops_common.scrub_json_secrets json with
          | `Assoc kvs ->
              kvs
              |> List.take 3
              |> List.map (fun (k, v) ->
                     let vs =
                       if Secret_key_name.is_secret k then "[redacted]"
                       else
                         match v with
                         | `String s -> sanitize_one_line s
                         | `Int n -> Int.to_string n
                         | `Float f -> Printf.sprintf "%.2g" f
                         | `Bool b -> if b then "true" else "false"
                         | `Null -> "null"
                         | `List xs -> Printf.sprintf "[%d]" (List.length xs)
                         | `Assoc xs -> Printf.sprintf "{%d}" (List.length xs)
                         | `Intlit s -> s
                     in
                     Printf.sprintf "%s=%s" k vs)
              |> String.concat "  "
          | `List xs -> Printf.sprintf "[%d items]" (List.length xs)
          | `String s -> sanitize_one_line s
          | `Int n -> Int.to_string n
          | `Float f -> Printf.sprintf "%.2g" f
          | `Bool b -> if b then "true" else "false"
          | `Null -> ""
          | `Intlit s -> s)
      | exception Yojson.Json_error _ -> sanitize_one_line trimmed
    in
    Grapheme.truncate_to_width ~max_width:(Int.max 8 max_w) one_line

let delegate_card_spans ~(theme : Theme.t) ~(lang : Say.lang) ~bg ~width
    (del : Chat_tool_groups.delegate_summary) =
  let action_lbl =
    match del.kind with
    | Chat_tool_groups.Delegate_invoke ->
        say_in lang ~ko:"위임" ~en:"Delegate"
    | Chat_tool_groups.Delegate_status ->
        say_in lang ~ko:"위임 조회" ~en:"Delegate status"
    | Chat_tool_groups.Delegate_cancel ->
        say_in lang ~ko:"위임 취소" ~en:"Delegate cancel"
  in
  let target_suffix =
    match del.target_keepers with
    | [] -> ""
    | [ single ] -> " → @" ^ single
    | first :: rest ->
        let n_rest = List.length rest in
        say_in lang
          ~ko:(Printf.sprintf " → @%s 외 %d명" first n_rest)
          ~en:(Printf.sprintf " → @%s +%d" first n_rest)
  in
  let title = action_lbl ^ target_suffix in
  let meta_parts =
    (if del.operation_count > 1 then
       [
         say_in lang
           ~ko:(Printf.sprintf "%d건" del.operation_count)
           ~en:(Printf.sprintf "%d ops" del.operation_count);
       ]
     else [])
    @ (match del.operation_id with Some op -> [ "op:" ^ op ] | None -> [])
    @ (if del.artifact_count > 0 then
         [
           say_in lang
             ~ko:(Printf.sprintf "산출물 %d" del.artifact_count)
             ~en:(Printf.sprintf "%d artifacts" del.artifact_count);
         ]
       else [])
    @ (match del.prompt_preview with Some p -> [ p ] | None -> [])
  in
  let detail =
    match meta_parts with
    | [] -> ""
    | xs ->
        let joined = String.concat Typography.sep_dot xs in
        Grapheme.truncate_to_width ~max_width:(Int.max 12 (width - 30)) joined
  in
  [
    {
      Markdown.text = title;
      style = Typography.accent ~bg ~bold:true theme;
      hyperlink = None;
    };
  ]
  @
  if String.length detail > 0 then
    [
      {
        Markdown.text = "  " ^ detail;
        style = Typography.structure ~bg theme;
        hyperlink = None;
      };
    ]
  else []

let tool_group_row ~(lang : Say.lang) ~(theme : Theme.t) ?right_meta ~count
    items =
  let label =
    say_in lang ~ko:(Printf.sprintf "도구 호출 %d회" count)
      ~en:(Printf.sprintf "%d tool calls" count)
  in
  let histogram = Chat_tool_groups.summarize_tool_histogram ~lang items in
  let text =
    if String.equal histogram "" then label
    else label ^ Typography.sep_dot ^ histogram
  in
  let right_meta =
    match right_meta with
    | Some m -> m
    | None -> "[Ctrl+O]"
  in
  single_span_row ~rail_rgb:theme.border_inactive
    ~prefix:
      (Glyph.to_utf8 Glyph.Expand_closed ^ " " ^ Glyph.to_utf8 Glyph.Tool_square
       ^ " ")
    ~prefix_fg:theme.text_secondary ~text ~text_fg:theme.text_secondary
    ~right_meta ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
    ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()

let preview_tool_output_rows ~(theme : Theme.t) ~(lang : Say.lang)
    ~(tools_mode : Slash.tools_mode) ~width raw =
  let max_preview, show_expand_hint =
    match tools_mode with
    | Slash.Tools_compact -> (0, false)
    | Slash.Tools_results -> (12, true)
    | Slash.Tools_full -> (200, false)
  in
  let shown, hidden =
    Chat_tool_output.tool_output_display_lines ~theme ~tools_mode ~width raw
  in
  if shown = [] && hidden = 0 then []
  else
    let inset_bg = theme.surface_0 in
    let body_rows =
      List.map
        (fun (line : Markdown.rendered_line) ->
          make_row ~rail_rgb:theme.border_subtle ~prefix:"  "
            ~prefix_fg:theme.text_muted ~bg_rgb:inset_bg ~full_bleed_bg:true
            ?image_part:line.image_part line.spans)
        shown
    in
    if hidden > 0 then
      let overflow_txt =
        if show_expand_hint then
          say_in lang
            ~ko:
              (Printf.sprintf "%s +%d줄 더 보기 [Ctrl+O] (전체 · [Space] 접기)"
                 (Glyph.to_utf8 Glyph.Ellipsis) hidden)
            ~en:
              (Printf.sprintf "%s +%d more lines [Ctrl+O] (full · [Space] fold)"
                 (Glyph.to_utf8 Glyph.Ellipsis) hidden)
        else
          say_in lang
            ~ko:
              (Printf.sprintf "%s 외 %d줄 생략 (최대 %d줄 표시)"
                 (Glyph.to_utf8 Glyph.Ellipsis) hidden max_preview)
            ~en:
              (Printf.sprintf "%s %d more lines truncated (%d-line cap)"
                 (Glyph.to_utf8 Glyph.Ellipsis) hidden max_preview)
      in
      body_rows
      @ [
          single_span_row ~rail_rgb:theme.border_subtle ~prefix:"  "
            ~prefix_fg:theme.text_muted ~text:overflow_txt
            ~text_fg:theme.text_muted ~bg_rgb:inset_bg ~attrs:Attr.italic
            ~full_bleed_bg:true ();
        ]
    else body_rows

let render_tool_detail_rows ~(theme : Theme.t) ~(lang : Say.lang) ~width
    (sections : Chat_tool_groups.tool_detail_section list) =
  let inset_bg = theme.surface_0 in
  List.concat_map
    (function
      | Chat_tool_groups.Tool_section_label { text; tone } ->
          let fg =
            match tone with
            | Some t -> Theme.status_color theme t
            | None -> theme.text_muted
          in
          [
            single_span_row ~rail_rgb:theme.border_subtle ~prefix:"  "
              ~prefix_fg:theme.text_muted ~text:(Say.resolve lang text)
              ~text_fg:fg ~attrs:Attr.bold ~bg_rgb:inset_bg
              ~full_bleed_bg:true ();
          ]
      | Chat_tool_groups.Tool_section_payload { raw; tools_mode } ->
          preview_tool_output_rows ~theme ~lang ~tools_mode ~width raw
      | Chat_tool_groups.Tool_section_notice { text; tone } ->
          let fg =
            match tone with
            | Some t -> Theme.status_color theme t
            | None -> theme.text_muted
          in
          [
            single_span_row ~rail_rgb:theme.border_subtle ~prefix:"  "
              ~prefix_fg:theme.text_muted ~text:(Say.resolve lang text)
              ~text_fg:fg ~attrs:Attr.italic ~bg_rgb:inset_bg
              ~full_bleed_bg:true ();
          ])
    sections

let markdown_rows ?rail_rgb ~(theme : Theme.t) ~width ~prefix ~cont_prefix
    ~prefix_fg ~bg_rgb ?(full_bleed_bg = false) ?(embeds = []) text =
  let lines =
    Chat_transcript.markdown_body_lines ~theme ~width
      ~rail_present:(Option.is_some rail_rgb) ~prefix ~embeds text
  in
  match lines with
  | [] ->
      [
        single_span_row ?rail_rgb ~prefix ~prefix_fg ~text:""
          ~text_fg:theme.text_primary ~bg_rgb ~full_bleed_bg ();
      ]
  | first :: rest ->
      let head =
        make_row ?rail_rgb ~prefix ~prefix_fg ~bg_rgb ~full_bleed_bg ?image_part:first.image_part first.spans
      in
      let tail =
        List.map
          (fun (l : Markdown.rendered_line) ->
            make_row ?rail_rgb ~prefix:cont_prefix ~prefix_fg ~bg_rgb
              ~full_bleed_bg ?image_part:l.image_part l.spans)
          rest
      in
      head :: tail

type scroll_window = {
  start : int;
  visible : int;
  hidden_below : int;
}

let scroll_window ~total ~rect_h ~scroll =
  if total <= 0 || rect_h <= 0 then
    { start = 0; visible = 0; hidden_below = 0 }
  else
    let max_scroll = Int.max 0 (total - rect_h) in
    let clamped_scroll = Int.max 0 (Int.min max_scroll scroll) in
    let show_follow_cue = clamped_scroll > 0 && rect_h >= 2 in
    let view_h = if show_follow_cue then rect_h - 1 else rect_h in
    let start = Int.max 0 (total - rect_h - clamped_scroll) in
    let visible = Int.min view_h (Int.max 0 (total - start)) in
    let hidden_below = Int.max 0 (total - (start + visible)) in
    { start; visible; hidden_below }

let draw_transcript_rows_arr grid ~(rect : Rect.t) ~(theme : Theme.t) ~pad_x ~scroll (arr : transcript_row array) =
  let total = Array.length arr in
  if Rect.is_empty rect || total = 0 then ()
  else
    let { start; visible; hidden_below = _ } =
      scroll_window ~total ~rect_h:rect.h ~scroll
    in
    let content = Card.pad_inner ~pad_x rect in
    let col_w = content.w in
    let col_x = content.x in
    let base_bg = Color.of_rgb theme.surface_1 in
    let base_pri_st = Typography.primary ~bg:base_bg theme in
    if visible > 0 then
      Cell_grid.fill_rect ~clip:rect grid
        ~rect:(Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:visible)
        ~style:base_pri_st ();
    for i = 0 to visible - 1 do
      let r = Array.unsafe_get arr (start + i) in
      let py = rect.y + i in
      let col_rect = Rect.make ~x:col_x ~y:py ~w:col_w ~h:1 in
      let is_custom_bg = r.bg_rgb <> theme.surface_1 in
      let body_bg = if is_custom_bg then Color.of_rgb r.bg_rgb else base_bg in
      if r.full_bleed_bg && is_custom_bg then
        Cell_grid.fill_rect ~clip:col_rect grid ~rect:col_rect
          ~style:(Typography.primary ~bg:body_bg theme) ();
      let cx = ref col_x in
      let right_edge = Rect.right col_rect in
      (match r.rail_rgb with
      | Some c when !cx < right_edge ->
          let rail_bg = if r.full_bleed_bg then body_bg else base_bg in
          Card.draw_left_rail ~bg:rail_bg ~color:c grid ~x:!cx ~y:py ~h:1 ~theme;
          cx := !cx + 2
      | Some _ | None -> ());
      if String.length r.prefix > 0 && !cx < right_edge then begin
        let p_bg = if r.full_bleed_bg then body_bg else base_bg in
        let p_style =
          Style.make ~fg:(Color.of_rgb r.prefix_fg) ~bg:p_bg
            ~attrs:r.prefix_attrs ()
        in
        let adv =
          Cell_grid.put_text ~clip:col_rect grid ~x:!cx ~y:py ~style:p_style
            r.prefix
        in
        cx := !cx + adv
      end;
      if (not r.full_bleed_bg) && is_custom_bg && !cx < right_edge
      then begin
        let b_rect = Rect.make ~x:!cx ~y:py ~w:(right_edge - !cx) ~h:1 in
        Cell_grid.fill_rect ~clip:col_rect grid ~rect:b_rect
          ~style:(Typography.primary ~bg:body_bg theme) ()
      end;
      let meta_reserved =
        match r.right_meta with
        | Some m when String.length m > 0 -> Grapheme.display_width m + 2
        | Some _ | None -> 0
      in
      let span_limit =
        if meta_reserved > 0 && right_edge - !cx > meta_reserved + 6 then
          right_edge - meta_reserved
        else right_edge
      in
      let span_clip =
        Rect.make ~x:!cx ~y:py ~w:(Int.max 0 (span_limit - !cx)) ~h:1
      in
      List.iter
        (fun (sp : Markdown.styled_span) ->
          if !cx < span_limit && String.length sp.text > 0 then begin
            (* Preserve Markdown's explicit fenced-code (surface_0) & inline-code (surface_2) bgs! *)
            let st =
              if is_custom_bg && Color.equal sp.style.bg base_bg then
                Style.with_bg body_bg sp.style
              else sp.style
            in
            let st =
              match sp.hyperlink with
              | Some uri ->
                  let id = Cell_grid.intern_hyperlink grid uri in
                  Style.with_hyperlink id st
              | None -> st
            in
            let adv =
              Cell_grid.put_text ~clip:span_clip grid ~x:!cx ~y:py ~style:st
                sp.text
            in
            cx := !cx + adv
          end)
        r.spans;
      Option.iter (Cell_grid.register_document_image_part grid ~rect:span_clip) r.image_part;
      match r.right_meta with
      | Some m when String.length m > 0 && right_edge > !cx + 1 ->
          let mw = Int.min (Grapheme.display_width m) (right_edge - !cx - 1) in
          let mx = right_edge - mw in
          let m_fg =
            match r.right_meta_fg with Some c -> c | None -> theme.text_muted
          in
          let m_bg = if r.full_bleed_bg then body_bg else base_bg in
          let m_st =
            Style.make ~fg:(Color.of_rgb m_fg) ~bg:m_bg
              ~attrs:r.right_meta_attrs ()
          in
          ignore
            (Ops_common.put_line ~clip:col_rect grid ~x:mx ~y:py ~max_w:mw
               ~style:m_st m)
      | Some _ | None -> ()
    done
