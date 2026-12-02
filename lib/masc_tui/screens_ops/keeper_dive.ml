open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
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
   from a {!history_layout}, which carries the language and not the model. *)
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
                       if Json_tree.is_secret_key k then "[redacted]"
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

let build_history_thinking_rows ~(theme : Theme.t) ~(lang : Say.lang)
    ~(thinking_mode : Fleet_store.thinking_display) ~width
    (thinking : Wire_fleet.history_thinking option) =
  let base_bg = theme.surface_1 in
  let redacted_row () =
    [
      single_span_row ~rail_rgb:theme.status_ai
        ~prefix:(Glyph.to_utf8 Glyph.Ai_spark ^ " ")
        ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold
        ~text:
          (say_in lang ~ko:"추론 · 비공개 (redacted)"
             ~en:"Thinking · redacted")
        ~text_fg:theme.text_muted ~attrs:Attr.italic ~bg_rgb:base_bg ();
    ]
  in
  let render_visible ~is_partial ~mode text =
    if String.equal (String.trim text) "" then
      if is_partial then redacted_row () else []
    else
      let lbl =
        if is_partial then
          say_in lang ~ko:"추론 · 일부 비공개" ~en:"Thinking · partially redacted"
        else say_in lang ~ko:"추론" ~en:"Thinking"
      in
      match mode with
      | Fleet_store.Thinking_hidden -> []
      | Fleet_store.Thinking_folded ->
          [
            single_span_row ~rail_rgb:theme.status_ai
              ~prefix:
                (Glyph.to_utf8 Glyph.Expand_closed ^ " "
                 ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
              ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:lbl
              ~text_fg:theme.text_muted ~attrs:Attr.italic
              ~right_meta:
                (say_in lang ~ko:"[Alt+T] 펼치기" ~en:"[Alt+T] expand")
              ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
              ~bg_rgb:base_bg ();
          ]
      | Fleet_store.Thinking_full ->
          let hdr =
            single_span_row ~rail_rgb:theme.status_ai
              ~prefix:
                (Glyph.to_utf8 Glyph.Expand_open ^ " "
                 ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
              ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:lbl
              ~text_fg:theme.status_ai ~attrs:Attr.bold ~bg_rgb:base_bg ()
          in
          let think_lines =
            Chat_transcript.thinking_body_lines ~theme ~width text
          in
          hdr
          :: List.map
               (fun (line : Markdown.rendered_line) ->
                 make_row ~rail_rgb:theme.status_ai ~prefix:"  "
                   ~prefix_fg:theme.status_ai ~bg_rgb:base_bg ?image_part:line.image_part line.spans)
               think_lines
  in
  match thinking with
  | None -> []
  | Some th -> (
      match thinking_mode with
      | Fleet_store.Thinking_hidden -> []
      | (Fleet_store.Thinking_folded | Fleet_store.Thinking_full) as mode -> (
          match th with
          | Wire_fleet.Thinking_redacted -> redacted_row ()
          | Wire_fleet.Thinking_visible text ->
              render_visible ~is_partial:false ~mode text
          | Wire_fleet.Thinking_partial text ->
              render_visible ~is_partial:true ~mode text))

let delegate_card_spans ~(theme : Theme.t) ~(lang : Say.lang) ~bg ~width
    (del : Chat_transcript.delegate_summary) =
  let action_lbl =
    match del.kind with
    | Chat_transcript.Delegate_invoke ->
        say_in lang ~ko:"위임" ~en:"Delegate"
    | Chat_transcript.Delegate_status ->
        say_in lang ~ko:"위임 조회" ~en:"Delegate status"
    | Chat_transcript.Delegate_cancel ->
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
             ~ko:(Printf.sprintf "아티팩트 %d" del.artifact_count)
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
  let histogram = Chat_transcript.summarize_tool_histogram ~lang items in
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
    Chat_transcript.tool_output_display_lines ~theme ~tools_mode ~width raw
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
    (sections : Chat_transcript.tool_detail_section list) =
  let inset_bg = theme.surface_0 in
  List.concat_map
    (function
      | Chat_transcript.Tool_section_label { text; tone } ->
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
      | Chat_transcript.Tool_section_payload { raw; tools_mode } ->
          preview_tool_output_rows ~theme ~lang ~tools_mode ~width raw
      | Chat_transcript.Tool_section_notice { text; tone } ->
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

let sanitize_peer_part text =
  let cleaned = text |> Grapheme.sanitize_controls |> String.trim in
  if String.equal cleaned "" then None else Some cleaned

let format_connector_route ~name ~hash_channel
    ({ server_name; channel_name } : Wire_fleet.connector_location) =
  let server_part = Option.bind server_name sanitize_peer_part in
  let channel_part =
    Option.bind channel_name sanitize_peer_part
    |> Option.map (fun ch -> if hash_channel then "#" ^ ch else ch)
  in
  String.concat " · " (name :: List.filter_map Fun.id [ server_part; channel_part ])

(* The header of a [user] row the operator did not write: the author the server
   recorded, and the route when it is not a direct message. *)
let peer_label (lang : Say.lang) (peer : Wire_fleet.chat_peer)
    (surface : Wire_fleet.chat_surface option) =
  let unknown_sender () =
    say_in lang ~ko:"보낸 사람 모름" ~en:"unknown sender"
  in
  let author =
    match peer with
    | Wire_fleet.Peer_keeper name | Wire_fleet.Peer_external name ->
        (match sanitize_peer_part name with
         | Some clean -> clean
         | None -> unknown_sender ())
    | Wire_fleet.Peer_unresolved None -> unknown_sender ()
    | Wire_fleet.Peer_unresolved (Some id) ->
        (match sanitize_peer_part id with
         | None -> unknown_sender ()
         | Some clean ->
             Printf.sprintf "%s (%s)" clean
               (say_in lang ~ko:"확인 안 됨" ~en:"unverified"))
  in
  let route =
    match surface with
    | None | Some (Wire_fleet.Surface_dashboard | Wire_fleet.Surface_agent) ->
        None
    | Some Wire_fleet.Surface_broadcast ->
        Some (say_in lang ~ko:"방송" ~en:"broadcast")
    | Some (Wire_fleet.Surface_discord { location; _ }) ->
        Some (format_connector_route ~name:"Discord" ~hash_channel:true location)
    | Some (Wire_fleet.Surface_slack location) ->
        Some (format_connector_route ~name:"Slack" ~hash_channel:true location)
    | Some (Wire_fleet.Surface_telegram location) ->
        Some
          (format_connector_route ~name:"Telegram" ~hash_channel:false location)
    | Some Wire_fleet.Surface_webhook -> Some "Webhook"
    | Some (Wire_fleet.Surface_gate { label; location }) ->
        Option.map
          (fun clean ->
            format_connector_route ~name:clean ~hash_channel:true location)
          (sanitize_peer_part label)
  in
  match route with
  | None -> author
  | Some r -> Printf.sprintf "%s · %s" author r

(* Everything the history rows of one keeper depend on besides the messages.
   [history_layout_of] is the only place that reads the model for them, and
   {!build_history_rows} reads this record alone: the same record and the
   same messages always give the same rows. That is what lets
   {!History_rows} keep the rows from one frame to the next. The theme is read
   back from its preset, so compared layouts carry no colors. *)
type history_layout = {
  keeper_name : string;
  width : int;
  theme_preset : Theme.preset;
  lang : Say.lang;
  tz_offset_sec : int;
  origin_mode : Fleet_store.chat_display_origin;
  tools_mode : Slash.tools_mode;
  thinking_mode : Fleet_store.thinking_display;
  runtimes : Wire_runtime.runtime_option list;
  cut_replies : string Fleet_store.String_map.t;
  retained_image_height : int;
  document_pages : int Fleet_store.String_map.t;
  tool_result : (string * Wire_keeper_context.tool_result_response) Observed.t;
  tool_results :
    Wire_keeper_context.tool_result_response Observed.t
    Keeper_context_store.String_map.t;
  tool_result_inflight : Keeper_context_store.String_set.t;
  tool_result_page_errors :
    Keeper_context_store.tool_result_page_error
    Keeper_context_store.String_map.t;
}

let history_layout_of ~(model : Model.t) ~keeper_name ~width =
  let ks =
    Keeper_context_store.get_keeper ~keeper:keeper_name model.keeper_context
  in
  {
    keeper_name;
    width;
    theme_preset = model.theme_preset;
    lang = model.lang;
    tz_offset_sec = model.tz_offset_sec;
    origin_mode = model.fleet.chat_origin_mode;
    tools_mode = Chat_transcript.tools_mode model;
    thinking_mode = model.fleet.chat_thinking_mode;
    runtimes = Runtime_store.runtime_options model.runtime;
    cut_replies = Fleet_store.cut_replies_by_row ~keeper:keeper_name model.fleet;
    retained_image_height =
      Chat_transcript.retained_image_height ~model ~keeper:keeper_name ~width;
    document_pages = model.fleet.document_pages;
    tool_result = ks.tool_result;
    tool_results = ks.tool_results;
    tool_result_inflight = ks.tool_result_inflight;
    tool_result_page_errors = ks.tool_result_page_errors;
  }

let build_history_tool_card ~(theme : Theme.t) ~(lang : Say.lang)
    ~(tools_mode : Slash.tools_mode) ~width ~hhmm ~keeper_state ~tname ~args
    ~inline_result ~execution_id ~status ~dur =
  let tool_running =
    match status with
    | Some Wire_fleet.Trace_tool_pending -> true
    | Some (Wire_fleet.Trace_tool_ok | Wire_fleet.Trace_tool_err) | None ->
        false
  in
  let sections =
    Chat_transcript.project_tool_details ~tools_mode ~args ~inline_result
      ~execution_id ~tool_running ~keeper_state
  in
  let chevron =
    if sections <> [] then Glyph.to_utf8 Glyph.Expand_open
    else Glyph.to_utf8 Glyph.Expand_closed
  in
  let bg = Color.of_rgb theme.surface_2 in
  let raw_for_header =
    match args with
    | Some a when not (String.equal (String.trim a) "") -> a
    | Some _ | None -> Option.value inline_result ~default:""
  in
  let del_opt =
    Chat_transcript.extract_delegate_summary ~tool_name:tname
      ~raw_json:raw_for_header
  in
  let default_rail, spans =
    match del_opt with
    | Some del ->
        (theme.accent, delegate_card_spans ~theme ~lang ~bg ~width del)
    | None ->
        let preview =
          concise_tool_preview ~max_w:(Int.max 10 (width - 28)) raw_for_header
        in
        let sp =
          [
            {
              Markdown.text = tname;
              style = Typography.accent ~bg ~bold:true theme;
              hyperlink = None;
            };
          ]
          @
          if String.length preview > 0 then
            [
              {
                Markdown.text = "  " ^ preview;
                style = Typography.structure ~bg theme;
                hyperlink = None;
              };
            ]
          else []
        in
        (theme.border_inactive, sp)
  in
  let rail_rgb, status_part, right_meta_fg, right_meta_attrs =
    match status with
    | Some Wire_fleet.Trace_tool_ok ->
        ( theme.status_ok
        , Some (Glyph.to_utf8 Glyph.Live_healthy ^ " ok")
        , theme.status_ok
        , Attr.bold )
    | Some Wire_fleet.Trace_tool_err ->
        ( theme.status_critical
        , Some (Glyph.to_utf8 Glyph.Delta_up ^ " err")
        , theme.status_critical
        , Attr.bold )
    | Some Wire_fleet.Trace_tool_pending ->
        ( theme.status_active
        , Some (Glyph.to_utf8 Glyph.Live_working ^ " run")
        , theme.status_active
        , Attr.bold )
    | None -> (default_rail, None, theme.text_muted, Attr.italic)
  in
  let right_meta =
    let parts =
      List.filter_map Fun.id [ status_part; dur; Some hhmm ]
    in
    String.concat " · " parts
  in
  let compact_line =
    make_row ~rail_rgb
      ~prefix:(chevron ^ " " ^ Glyph.to_utf8 Glyph.Tool_square ^ " ")
      ~prefix_fg:
        (match status with
        | Some _ -> rail_rgb
        | None -> theme.text_secondary)
      ~right_meta ~right_meta_fg ~right_meta_attrs ~bg_rgb:theme.surface_2
      ~full_bleed_bg:true spans
  in
  let detail_rows = render_tool_detail_rows ~theme ~lang ~width sections in
  compact_line :: detail_rows

let build_history_rows ~(layout : history_layout)
    (messages : Wire_fleet.chat_message list) =
  let theme = Theme.of_preset layout.theme_preset in
  let keeper_name = layout.keeper_name in
  let width = layout.width in
  let lang = layout.lang in
  let tz_offset_sec = layout.tz_offset_sec in
  let tools_mode = layout.tools_mode in
  let thinking_mode = layout.thinking_mode in
  let base_bg = theme.surface_1 in
  let user_bg = theme.surface_2 in
  let runtimes = layout.runtimes in
  let cut_replies = layout.cut_replies in
  let keeper_state =
    {
      Keeper_context_store.empty_keeper_state with
      tool_result = layout.tool_result;
      tool_results = layout.tool_results;
      tool_result_inflight = layout.tool_result_inflight;
      tool_result_page_errors = layout.tool_result_page_errors;
    }
  in
  let origin_mode =
    match layout.origin_mode with
    | Fleet_store.Display_origin_inline ->
        if width < 56 then Fleet_store.Display_origin_row
        else Fleet_store.Display_origin_inline
    | Fleet_store.Display_origin_bare -> Fleet_store.Display_origin_bare
    | Fleet_store.Display_origin_row -> Fleet_store.Display_origin_row
  in
  let rec loop prev_minute acc = function
    | [] -> List.rev acc
    | Chat_transcript.Grouped (first, related) :: rest ->
        let calls = first :: related in
        let items =
          List.map
            (fun (msg : Wire_fleet.chat_message) ->
              let tname =
                match msg.tool_call_name with
                | Some n -> n
                | None -> say_in lang ~ko:"도구" ~en:"tool"
              in
              (tname, msg.content))
            calls
        in
        let hhmm =
          Ops_common.format_hhmm ~tz_offset_sec
            (List.fold_left (fun _ (msg : Wire_fleet.chat_message) -> msg.ts_unix)
               first.ts_unix related)
        in
        let row =
          tool_group_row ~lang ~theme
            ~right_meta:(Printf.sprintf "[Ctrl+O] · %s" hhmm)
            ~count:(List.length calls) items
        in
        let acc = if acc = [] then acc else blank_row ~bg_rgb:base_bg :: acc in
        loop (Some hhmm) (row :: acc) rest
    | Chat_transcript.Single (msg : Wire_fleet.chat_message) :: rest ->
        let hhmm =
          Ops_common.format_hhmm ~tz_offset_sec msg.ts_unix
        in
        let same_min = Option.equal String.equal prev_minute (Some hhmm) in
        let spacing = if acc = [] then [] else [ blank_row ~bg_rgb:base_bg ] in
        let doc_embeds, remaining_media =
          match msg.role with
          | Wire_fleet.Role_tool -> ([], msg.retained_images)
          | Wire_fleet.Role_user | Wire_fleet.Role_peer _
          | Wire_fleet.Role_assistant | Wire_fleet.Role_system
          | Wire_fleet.Role_request_failure ->
              Chat_transcript.document_embeds_for_message ~lang
                ~height:layout.retained_image_height
                ~document_pages:layout.document_pages ~content:msg.content
                msg.retained_images
        in
        let msg_rows =
          match msg.role with
          | Wire_fleet.Role_user ->
              (* Claude-Code User Turn: elevated surface_2 block + left ▎ (accent) + Bold Operator + italic timestamp *)
              let header_row =
                match origin_mode with
                | Fleet_store.Display_origin_inline -> []
                | Fleet_store.Display_origin_bare ->
                    [
                      single_span_row ~rail_rgb:theme.accent
                        ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                        ~prefix_fg:theme.accent ~prefix_attrs:Attr.bold
                        ~text:(say_in lang ~ko:"운영자" ~en:"Operator")
                        ~text_fg:theme.text_bright ~attrs:Attr.bold
                        ~right_meta:hhmm ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:user_bg
                        ~full_bleed_bg:true ();
                    ]
                | Fleet_store.Display_origin_row ->
                    let origin_meta =
                      Printf.sprintf "%s · %s"
                        (say_in lang ~ko:"직접 입력" ~en:"direct")
                        hhmm
                    in
                    [
                      single_span_row ~rail_rgb:theme.accent
                        ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                        ~prefix_fg:theme.accent ~prefix_attrs:Attr.bold
                        ~text:(say_in lang ~ko:"운영자" ~en:"Operator")
                        ~text_fg:theme.text_bright ~attrs:Attr.bold
                        ~right_meta:origin_meta ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:user_bg
                        ~full_bleed_bg:true ();
                    ]
              in
              let prefix, cont =
                match origin_mode with
                | Fleet_store.Display_origin_inline ->
                    let ts_col = if same_min then "     " else hhmm in
                    ( Printf.sprintf "%s %s " ts_col
                        (Glyph.to_utf8 Glyph.Prompt_caret)
                    , "        " )
                | Fleet_store.Display_origin_bare
                | Fleet_store.Display_origin_row ->
                    ("  ", "  ")
              in
              header_row
              @ markdown_rows ~rail_rgb:theme.accent ~theme ~width ~prefix
                  ~cont_prefix:cont ~prefix_fg:theme.accent ~bg_rgb:user_bg
                  ~full_bleed_bg:true ~embeds:doc_embeds msg.content
          | Wire_fleet.Role_peer { peer; surface } ->
              (* Named on a header row in every origin mode: no prefix says who
                 wrote it, and the accent rail stays the operator's.
                 [Chat_transcript.count_history] counts the same rows. *)
              single_span_row ~rail_rgb:theme.border_subtle
                ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                ~prefix_fg:theme.text_muted ~prefix_attrs:Attr.bold
                ~text:(peer_label lang peer surface)
                ~text_fg:theme.text_primary ~attrs:Attr.bold ~right_meta:hhmm
                ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
                ~bg_rgb:base_bg ~full_bleed_bg:true ()
              :: markdown_rows ~rail_rgb:theme.border_subtle ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  " ~prefix_fg:theme.text_muted
                   ~bg_rgb:base_bg ~full_bleed_bg:true ~embeds:doc_embeds
                   msg.content
          | Wire_fleet.Role_assistant ->
              (* Claude-Code Assistant Reply: Bare keeps calm surface_1 + HH:MM; Row adds subtle rail + full model provenance *)
              let provenance_meta =
                match msg.model_used with
                | Some m ->
                    let human_m = Wire_runtime.human_runtime_slot_label ~runtimes m in
                    Printf.sprintf "%s · %s" human_m hhmm
                | None ->
                    Printf.sprintf "%s · %s"
                      (say_in lang ~ko:"키퍼 응답" ~en:"keeper")
                      hhmm
              in
              let header_row =
                match origin_mode with
                | Fleet_store.Display_origin_inline -> []
                | Fleet_store.Display_origin_bare ->
                    [
                      single_span_row
                        ~prefix:(Glyph.to_utf8 Glyph.Live_healthy ^ " ")
                        ~prefix_fg:theme.status_ok ~prefix_attrs:Attr.bold
                        ~text:("@" ^ keeper_name) ~text_fg:theme.text_bright
                        ~attrs:Attr.bold ~right_meta:hhmm
                        ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:base_bg ();
                    ]
                | Fleet_store.Display_origin_row ->
                    [
                      single_span_row ~rail_rgb:theme.border_subtle
                        ~prefix:(Glyph.to_utf8 Glyph.Live_healthy ^ " ")
                        ~prefix_fg:theme.status_ok ~prefix_attrs:Attr.bold
                        ~text:("@" ^ keeper_name) ~text_fg:theme.text_bright
                        ~attrs:Attr.bold ~right_meta:provenance_meta
                        ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:base_bg ();
                    ]
              in
              let prefix, cont =
                match origin_mode with
                | Fleet_store.Display_origin_inline ->
                    let ts_col = if same_min then "     " else hhmm in
                    ( Printf.sprintf "%s %s " ts_col
                        (Glyph.to_utf8 Glyph.Live_healthy)
                    , "      " ^ Glyph.to_utf8 Glyph.Tree_pipe ^ " " )
                | Fleet_store.Display_origin_bare
                | Fleet_store.Display_origin_row ->
                    ("  ", "  ")
              in
              let body_rail =
                match origin_mode with
                | Fleet_store.Display_origin_row -> Some theme.border_subtle
                | Fleet_store.Display_origin_bare
                | Fleet_store.Display_origin_inline ->
                    None
              in
              let thinking_rows =
                build_history_thinking_rows ~theme ~lang ~thinking_mode ~width
                  msg.thinking
              in
              let trace_tool_rows =
                match msg.trace_tools, tools_mode with
                | [], _ -> []
                | [ step ], Slash.Tools_compact ->
                    build_history_tool_card ~theme ~lang ~tools_mode ~width
                      ~hhmm ~keeper_state ~tname:step.name ~args:step.args
                      ~inline_result:step.result ~execution_id:step.execution_id
                      ~status:step.status ~dur:step.dur
                | _ :: _ :: _, Slash.Tools_compact ->
                    let items =
                      List.map
                        (fun (step : Wire_fleet.trace_tool_step) ->
                          (step.name, Option.value step.args ~default:""))
                        msg.trace_tools
                    in
                    [
                      tool_group_row ~lang ~theme
                        ~right_meta:(Printf.sprintf "[Ctrl+O] · %s" hhmm)
                        ~count:(List.length msg.trace_tools) items;
                    ]
                | steps, (Slash.Tools_results | Slash.Tools_full) ->
                    List.concat_map
                      (fun (step : Wire_fleet.trace_tool_step) ->
                        build_history_tool_card ~theme ~lang ~tools_mode ~width
                          ~hhmm ~keeper_state ~tname:step.name ~args:step.args
                          ~inline_result:step.result
                          ~execution_id:step.execution_id ~status:step.status
                          ~dur:step.dur)
                      steps
              in
              thinking_rows @ trace_tool_rows @ header_row
              @ markdown_rows ?rail_rgb:body_rail ~theme ~width ~prefix
                  ~cont_prefix:cont ~prefix_fg:theme.status_ok ~bg_rgb:base_bg
                  ~embeds:doc_embeds msg.content
          | Wire_fleet.Role_system ->
              let src_line =
                single_span_row ~rail_rgb:theme.status_active
                  ~prefix:(Glyph.to_utf8 Glyph.External_arrow ^ " ")
                  ~prefix_fg:theme.status_active ~prefix_attrs:Attr.bold
                  ~text:
                    (say_in lang ~ko:"외부 · 브로드캐스트"
                       ~en:"external · broadcast")
                  ~text_fg:theme.text_secondary ~right_meta:hhmm
                  ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
                  ~bg_rgb:base_bg ()
              in
              src_line
              :: markdown_rows ~rail_rgb:theme.status_active ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  "
                   ~prefix_fg:theme.text_secondary ~bg_rgb:base_bg
                   ~embeds:doc_embeds msg.content
          | Wire_fleet.Role_tool ->
              (* Elevated surface_2 collapsible tool card — untyped history carries no ok:bool,
                 so NEVER fabricate ● (Live_healthy)! *)
              let tname =
                match msg.tool_call_name with
                | Some n -> n
                | None -> say_in lang ~ko:"도구" ~en:"tool"
              in
              let status, dur, inline_result =
                match msg.tool_meta with
                | Some m -> (m.status, m.dur, m.result)
                | None -> (None, None, None)
              in
              build_history_tool_card ~theme ~lang ~tools_mode ~width ~hhmm
                ~keeper_state ~tname ~args:(Some msg.content) ~inline_result
                ~execution_id:msg.execution_id ~status ~dur
          | Wire_fleet.Role_request_failure ->
              let meta =
                match msg.failure_kind with
                | Some fk -> Printf.sprintf "%s · %s" fk hhmm
                | None -> hhmm
              in
              let hdr =
                single_span_row ~rail_rgb:theme.status_critical
                  ~prefix:(Glyph.to_utf8 Glyph.Live_failing ^ " ")
                  ~prefix_fg:theme.status_critical ~prefix_attrs:Attr.bold
                  ~text:(say_in lang ~ko:"요청 실패" ~en:"Request failed")
                  ~text_fg:theme.status_critical ~attrs:Attr.bold
                  ~right_meta:meta ~right_meta_fg:theme.text_muted
                  ~right_meta_attrs:Attr.italic ~bg_rgb:base_bg ()
              in
              (* What the Keeper had streamed before the cut, rebuilt from the
                 operation's journal. Chat_transcript.count_transcript_rows
                 counts the same rows. *)
              let cut_reply_rows =
                match Fleet_store.String_map.find_opt msg.id cut_replies with
                | None -> []
                | Some text ->
                    single_span_row ~rail_rgb:theme.border_inactive
                      ~prefix:(Glyph.to_utf8 Glyph.Tree_corner ^ " ")
                      ~prefix_fg:theme.text_muted
                      ~text:(say_in lang ~ko:"끊긴 답장" ~en:"Cut reply")
                      ~text_fg:theme.text_secondary ~attrs:Attr.italic
                      ~bg_rgb:base_bg ()
                    :: markdown_rows ~rail_rgb:theme.border_inactive ~theme
                         ~width ~prefix:"  " ~cont_prefix:"  "
                         ~prefix_fg:theme.text_secondary ~bg_rgb:base_bg text
              in
              (hdr
              :: markdown_rows ~rail_rgb:theme.status_critical ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  "
                   ~prefix_fg:theme.status_critical ~bg_rgb:base_bg
                   ~embeds:doc_embeds msg.content)
              @ cut_reply_rows
        in
        let media_rows =
          Chat_transcript.retained_image_rows ~theme ~lang ~width
            ~height:layout.retained_image_height
            ~document_pages:layout.document_pages remaining_media
          |> List.map (fun (line : Markdown.rendered_line) ->
              make_row ~prefix:"  " ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
                ?image_part:line.image_part line.spans)
        in
        loop (Some hhmm) (List.rev_append (spacing @ msg_rows @ media_rows) acc) rest
  in
  loop None []
    (Chat_transcript.history_tool_groups ~tools_mode messages)

(* The history rows of the keepers whose chat was drawn last, one keeper per
   slot. A frame asks for the rows of one keeper and gets them back without
   laying the messages out again, as long as the layout and the messages are
   still equal to the ones the entry was built from. A new message, another
   width, theme, language, time zone, origin mode, tools mode or thinking
   mode lays them out again and replaces what was kept for that keeper. The
   program that runs the TUI creates it and hands it to {!render_tabs_body};
   a caller that hands over none lays the rows out on every call, with the
   same result. *)
module History_rows = struct
  type entry = {
    layout : history_layout;
    messages : Wire_fleet.chat_message list;
    rows : transcript_row list;
    rows_arr : transcript_row array;
    mutable last_used : int;
  }

  type stats = {
    capacity : int;
    entries : int;
    hits : int;
    misses : int;
    evictions : int;
  }

  type t = {
    capacity : int;
    mutable tick : int;
    mutable hits : int;
    mutable misses : int;
    mutable evictions : int;
    mutable entries : entry list;
  }

  (* An entry holds the rows of one keeper's whole stored history, which is
     far more than a card, so the bound counts keepers. *)
  let default_capacity = 8

  let create ?(capacity = default_capacity) () =
    {
      capacity = Int.max 1 capacity;
      tick = 0;
      hits = 0;
      misses = 0;
      evictions = 0;
      entries = [];
    }

  let stats t =
    {
      capacity = t.capacity;
      entries = List.length t.entries;
      hits = t.hits;
      misses = t.misses;
      evictions = t.evictions;
    }

  (* Physical equality short-circuits unchanged lists/maps in O(1) on every
     frame; structural [=] fallback guarantees value equality when inputs are
     rebuilt across frames. *)
  let equal_history_layout (a : history_layout) (b : history_layout) =
    a == b
    || (Int.equal a.width b.width
        && Int.equal a.tz_offset_sec b.tz_offset_sec
        && Int.equal a.retained_image_height b.retained_image_height
        && Theme.equal_preset a.theme_preset b.theme_preset
        && a.lang = b.lang
        && a.origin_mode = b.origin_mode
        && a.tools_mode = b.tools_mode
        && a.thinking_mode = b.thinking_mode
        && (a.keeper_name == b.keeper_name
            || String.equal a.keeper_name b.keeper_name)
        && (a.runtimes == b.runtimes || a.runtimes = b.runtimes)
        && (a.cut_replies == b.cut_replies || a.cut_replies = b.cut_replies)
        && (a.document_pages == b.document_pages
            || Fleet_store.equal_document_pages a.document_pages b.document_pages)
        && (a.tool_result == b.tool_result || a.tool_result = b.tool_result)
        && (a.tool_results == b.tool_results || a.tool_results = b.tool_results)
        && (a.tool_result_inflight == b.tool_result_inflight
            || a.tool_result_inflight = b.tool_result_inflight)
        && (a.tool_result_page_errors == b.tool_result_page_errors
            || a.tool_result_page_errors = b.tool_result_page_errors))

  let lookup_entry t ~layout ~messages =
    t.tick <- t.tick + 1;
    match
      List.find_opt
        (fun e ->
          equal_history_layout e.layout layout
          && (e.messages == messages || e.messages = messages))
        t.entries
    with
    | Some e ->
        e.last_used <- t.tick;
        t.hits <- t.hits + 1;
        e
    | None ->
        t.misses <- t.misses + 1;
        let rows = build_history_rows ~layout messages in
        let rows_arr = Array.of_list rows in
        let fresh = { layout; messages; rows; rows_arr; last_used = t.tick } in
        (* A keeper has one slot. Its rows change with every message, so a
           miss replaces what was kept for it. A keeper that was not kept
           takes a slot, and drops the keeper drawn longest ago when every
           slot is taken. *)
        let others =
          List.filter
            (fun e ->
              not (String.equal e.layout.keeper_name layout.keeper_name))
            t.entries
        in
        if List.length others < t.capacity then t.entries <- fresh :: others
        else begin
          (* Every entry was last used at a tick of its own, so the smallest
             [last_used] belongs to one entry. *)
          let oldest =
            List.fold_left
              (fun acc e -> Int.min acc e.last_used)
              max_int others
          in
          t.entries <-
            fresh :: List.filter (fun e -> e.last_used <> oldest) others;
          t.evictions <- t.evictions + 1
        end;
        fresh

  let rows t ~layout ~messages = (lookup_entry t ~layout ~messages).rows
  let rows_array t ~layout ~messages = (lookup_entry t ~layout ~messages).rows_arr
end

let build_stream_rows ~(theme : Theme.t) ~(model : Model.t) ~keeper_name ~width
    (sp : Chat_transcript.stream_projection) =
  let buf = sp.buf in
  let base_bg = theme.surface_1 in
  let rows = ref [] in
  let push r = rows := r :: !rows in
  let push_all rs = List.iter push rs in
  (* 0. Live Runtime Attempt / Provider Retry / Checkpoint / Protocol Banners *)
  (match sp.show_retry with
  | Some retry_s ->
      push
        (single_span_row ~rail_rgb:theme.status_attention
           ~prefix:(Glyph.to_utf8 Glyph.Action_required ^ " ")
           ~prefix_fg:theme.status_attention ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("프로바이더 재시도: " ^ retry_s)
                ~en:("Provider retry: " ^ retry_s))
           ~text_fg:theme.status_attention ~bg_rgb:base_bg ~attrs:Attr.bold ())
  | None -> ());
  (match sp.show_checkpoint with
  | Some ckpt_s ->
      push
        (single_span_row ~rail_rgb:theme.status_active
           ~prefix:(Glyph.to_utf8 Glyph.Ai_spark ^ " ")
           ~prefix_fg:theme.status_active ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("체크포인트: " ^ ckpt_s)
                ~en:("Checkpoint: " ^ ckpt_s))
           ~text_fg:theme.text_secondary ~bg_rgb:base_bg ~attrs:Attr.italic ())
  | None -> ());
  (match sp.show_protocol_warning with
  | Some warn_s ->
      push
        (single_span_row ~rail_rgb:theme.status_critical
           ~prefix:(Glyph.to_utf8 Glyph.Live_failing ^ " ")
           ~prefix_fg:theme.status_critical ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("스트림 경고: " ^ warn_s)
                ~en:("Stream protocol notice: " ^ warn_s))
           ~text_fg:theme.status_critical ~bg_rgb:base_bg ())
  | None -> ());
  (* 1. Keeper Thinking / Reasoning: Violet ▎ (status_ai) + ✦ (Ai_spark) + Tier-4 italic! *)
  if sp.show_thinking then begin
    let label = Ops_common.say model ~ko:"추론" ~en:"Thinking" in
    match model.fleet.chat_thinking_mode with
    | Fleet_store.Thinking_hidden -> ()
    | Fleet_store.Thinking_folded ->
        push
          (single_span_row ~rail_rgb:theme.status_ai
             ~prefix:
               (Glyph.to_utf8 Glyph.Expand_closed ^ " "
                ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
             ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:label
             ~text_fg:theme.text_muted ~attrs:Attr.italic
             ~right_meta:
               (Ops_common.say model ~ko:"[Alt+T] 펼치기" ~en:"[Alt+T] expand")
             ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
             ~bg_rgb:base_bg ())
    | Fleet_store.Thinking_full ->
        push
          (single_span_row ~rail_rgb:theme.status_ai
             ~prefix:
               (Glyph.to_utf8 Glyph.Expand_open ^ " "
                ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
             ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:label
             ~text_fg:theme.status_ai ~attrs:Attr.bold ~bg_rgb:base_bg ());
        let think_lines =
          Chat_transcript.thinking_body_lines ~theme ~width buf.thinking
        in
        List.iter
          (fun (line : Markdown.rendered_line) ->
            push
              (make_row ~rail_rgb:theme.status_ai ~prefix:"  "
                 ~prefix_fg:theme.status_ai ~bg_rgb:base_bg
                 ~full_bleed_bg:false ?image_part:line.image_part line.spans))
          think_lines
  end;
  (* 2. Collapsible Elevated Tool Cards (surface_2 header + recessed surface_0 preview) *)
  let tools_mode = Chat_transcript.tools_mode model in
  let keeper_state =
    Keeper_context_store.get_keeper ~keeper:keeper_name model.keeper_context
  in
  if sp.show_tools then
    List.iter
      (function
        | Chat_transcript.Grouped (first, related) ->
            let calls = first :: related in
            let items =
              List.map
                (fun (call : Fleet_store.active_tool_call) ->
                  (call.tool_name, Option.value call.args_preview ~default:""))
                calls
            in
            push
              (tool_group_row ~lang:model.lang ~theme
                 ~count:(List.length calls) items)
        | Chat_transcript.Single (tc : Fleet_store.active_tool_call) ->
        let tool_running =
          match tc.tool_state with
          | Fleet_store.Tool_pending | Fleet_store.Tool_result_pending _ -> true
          | Fleet_store.Tool_settled | Fleet_store.Tool_unfinished -> false
        in
        let rail_rgb, pill_txt, pill_fg =
          match tc.tool_state with
          | Fleet_store.Tool_pending ->
            ( theme.status_active
            , Glyph.to_utf8 Glyph.Live_working ^ " " ^ Option.value tc.progress_label ~default:"run"
            , theme.status_active )
          | Fleet_store.Tool_result_pending _ ->
              ( theme.status_active
              , (let waiting = Ops_common.say model ~ko:"결과 대기" ~en:"Awaiting result" in
                 Option.fold ~none:waiting ~some:(fun label -> waiting ^ " · " ^ label) tc.progress_label)
              , theme.status_active )
          | Fleet_store.Tool_unfinished ->
              ( theme.border_inactive
              , Ops_common.say model ~ko:"결과 미확인" ~en:"Result unconfirmed"
              , theme.text_secondary )
          | Fleet_store.Tool_settled -> (
              match tc.ok with
            | Some true ->
                ( theme.status_ok
                , Glyph.to_utf8 Glyph.Live_healthy ^ " ok"
                , theme.status_ok )
            | Some false ->
                ( theme.status_critical
                , Glyph.to_utf8 Glyph.Delta_up ^ " err"
                , theme.status_critical )
            | None ->
                (* Result receipt is NOT a success verdict (SKILL.md invariant). *)
                ( theme.border_inactive
                , Glyph.to_utf8 Glyph.Live_idle
                , theme.text_secondary ))
        in
        let sections =
          Chat_transcript.project_tool_details ~tools_mode ~args:tc.args_preview
            ~inline_result:tc.output_preview ~execution_id:tc.execution_id
            ~tool_running ~keeper_state
        in
        let chevron =
          if sections <> [] then Glyph.to_utf8 Glyph.Expand_open
          else Glyph.to_utf8 Glyph.Expand_closed
        in
        let bg = Color.of_rgb theme.surface_2 in
        let del_opt =
          Chat_transcript.extract_delegate_summary ~tool_name:tc.tool_name
            ~raw_json:(Option.value tc.args_preview ~default:"")
        in
        let spans =
          match del_opt with
          | Some del -> delegate_card_spans ~theme ~lang:model.lang ~bg ~width del
          | None ->
              let args_part =
                match tc.args_preview with
                | Some a ->
                    concise_tool_preview ~max_w:(Int.max 10 (width - 30)) a
                | None -> ""
              in
              [
                {
                  Markdown.text = tc.tool_name;
                  style = Typography.accent ~bg ~bold:true theme;
                  hyperlink = None;
                };
              ]
              @
              if String.length args_part > 0 then
                [
                  {
                    Markdown.text = "  " ^ args_part;
                    style = Typography.structure ~bg theme;
                    hyperlink = None;
                  };
                ]
              else []
        in
        push
          (make_row ~rail_rgb
             ~prefix:(chevron ^ " " ^ Glyph.to_utf8 Glyph.Tool_square ^ " ")
             ~prefix_fg:rail_rgb ~right_meta:pill_txt ~right_meta_fg:pill_fg
             ~right_meta_attrs:Attr.bold ~bg_rgb:theme.surface_2
             ~full_bleed_bg:true spans);
        push_all
          (render_tool_detail_rows ~theme ~lang:model.lang ~width sections))
      (Chat_transcript.stream_tool_groups ~tools_mode buf.tools);
  (* 3. Live Assistant Text Delta *)
  if sp.show_text then begin
    let fg = theme.text_secondary in
    let label = match sp.show_runtime_meta with
      | Some runtime -> "@" ^ keeper_name ^ " · " ^ runtime
      | None -> "@" ^ keeper_name
    in
    push
      (single_span_row ~prefix:(Glyph.to_utf8 Glyph.Live_healthy ^ " ") ~prefix_fg:fg
         ~prefix_attrs:Attr.bold ~text:label
         ~text_fg:theme.text_bright ~attrs:Attr.bold
         ~bg_rgb:base_bg ());
    push_all
      (markdown_rows ~theme ~width ~prefix:"  " ~cont_prefix:"  " ~prefix_fg:fg
         ~bg_rgb:base_bg buf.text)
  end;
  (* 3b. Live Streamed Images / Attachments (KEEPER_ATTACHMENT & KEEPER_MEDIA_DELTA) *)
  if sp.show_attachments then begin
    let height =
      Chat_transcript.retained_image_height ~model ~keeper:keeper_name ~width
    in
    let media_rows =
      Chat_transcript.retained_image_rows ~theme ~lang:model.lang ~width ~height
        ~document_pages:model.fleet.document_pages buf.attachments
      |> List.map (fun (line : Markdown.rendered_line) ->
             make_row ~prefix:"  " ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
               ?image_part:line.image_part line.spans)
    in
    push_all media_rows
  end;
  (* 4. Explicit Stream Error (Coral left rail, non-italic Bold) *)
  (match sp.show_error with
  | Some err ->
      push
        (single_span_row ~rail_rgb:theme.status_critical
           ~prefix:(Glyph.to_utf8 Glyph.Live_failing ^ " ")
           ~prefix_fg:theme.status_critical ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("스트림 오류: " ^ err)
                ~en:("Stream error: " ^ err))
           ~text_fg:theme.status_critical ~bg_rgb:base_bg ~attrs:Attr.bold ())
  | None -> ());
  List.rev !rows

let build_pending_tx_rows ~(theme : Theme.t) ~(model : Model.t) ~keeper ~width
    (items : Chat_transcript.pending_tx_projection list) =
  let base_bg = theme.surface_2 in
  let retained_height =
    Chat_transcript.retained_image_height ~model ~keeper ~width
  in
  List.concat_map
    (fun (item : Chat_transcript.pending_tx_projection) ->
      let tx = item.tx in
      if item.notice_only then
        let notice, tone = match tx.state with
          | Drafts.No_operation_record -> Say.resolve model.lang (Drafts.absence_notice tx), theme.status_attention
          | Drafts.Failed_retryable { reason } ->
              Ops_common.say model ~ko:("전송 실패: " ^ reason) ~en:("Send failed: " ^ reason), theme.status_critical
          | Queued | Sending | Pending_processing | Confirming_delivery | Interrupting | Delivered ->
              "", theme.text_muted in
        [
          single_span_row ~rail_rgb:tone
            ~prefix:(if tx.state = Drafts.No_operation_record then "· " else Glyph.to_utf8 Glyph.Live_failing ^ " ")
            ~prefix_fg:tone ~prefix_attrs:Attr.bold
            ~text:(Grapheme.truncate_to_width ~max_width:(Int.max 12 (width - 22)) notice)
            ~text_fg:tone ~attrs:Attr.bold
            ~right_meta:(Ops_common.say model ~ko:"[X] 닫기" ~en:"[X] dismiss")
            ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
            ~bg_rgb:theme.surface_1 ();
        ]
      else
        let state_str =
          if tx.state = Drafts.No_operation_record then Say.resolve model.lang (Drafts.absence_notice tx)
          else match Drafts.tx_state_label tx.state with
            | Some state_say -> Say.resolve model.lang state_say
            | None -> ""
        in
        let state_fg =
          match tx.state with
          | Drafts.No_operation_record -> theme.status_attention
          | Drafts.Failed_retryable _ -> theme.status_critical
          | Drafts.Queued | Drafts.Sending | Drafts.Interrupting ->
              theme.status_attention
          | Drafts.Pending_processing | Drafts.Confirming_delivery ->
              theme.status_active
          | Drafts.Delivered -> theme.status_ok
        in
        let mode_tag =
          match tx.mode with
          | Drafts.Mode_direct -> None
          | Drafts.Mode_steer ->
              Some (Ops_common.say model ~ko:"조향" ~en:"Steer")
          | Drafts.Mode_follow_up ->
              Some (Ops_common.say model ~ko:"후속" ~en:"Queue")
        in
        let raw_body =
          if String.equal (String.trim tx.body) "" && tx.attachments <> [] then
            String.concat " " (List.map Wire_attachment.format_chip tx.attachments)
          else tx.body
        in
        let body_preview =
          Grapheme.truncate_to_width
            ~max_width:(Int.max 12 (width - 30))
            (String.map (function '\n' | '\r' -> ' ' | c -> c) raw_body)
        in
        let detail =
          match tx.state with
          | Drafts.Failed_retryable { reason } ->
              Printf.sprintf "%s (%s)" body_preview reason
          | Drafts.No_operation_record
          | Drafts.Queued
          | Drafts.Sending
          | Drafts.Pending_processing
          | Drafts.Confirming_delivery
          | Drafts.Interrupting
          | Drafts.Delivered ->
              body_preview
        in
        let pill =
          match tx.state with
          | Drafts.No_operation_record | Drafts.Failed_retryable _ ->
              Printf.sprintf "%s · %s" state_str
                (Ops_common.say model ~ko:"[X] 닫기" ~en:"[X] dismiss")
          | Drafts.Queued
          | Drafts.Sending
          | Drafts.Pending_processing
          | Drafts.Confirming_delivery
          | Drafts.Interrupting
          | Drafts.Delivered -> (
              match mode_tag with
              | Some mt -> Printf.sprintf "%s · %s" state_str mt
              | None -> state_str)
        in
        let header =
          single_span_row ~rail_rgb:state_fg
            ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
            ~prefix_fg:state_fg ~prefix_attrs:Attr.bold ~text:detail
            ~text_fg:theme.text_primary ~right_meta:pill ~right_meta_fg:state_fg
            ~right_meta_attrs:Attr.bold ~bg_rgb:base_bg ~full_bleed_bg:true ()
        in
        let att_rows =
          if tx.attachments = [] then []
          else
            let imgs =
              List.map Wire_fleet.retained_image_of_attachment tx.attachments
            in
            Chat_transcript.retained_image_rows ~theme ~lang:model.lang ~width
              ~height:retained_height
              ~document_pages:model.fleet.document_pages imgs
            |> List.map (fun (line : Markdown.rendered_line) ->
                   make_row ~rail_rgb:state_fg ~prefix:"  "
                     ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
                     ?image_part:line.image_part line.spans)
        in
        header :: att_rows)
    items

let format_elapsed_since ~(model : Model.t) since_unix =
  if
    model.freshness.last_wall_unix > 0.0
    && model.freshness.last_wall_unix >= since_unix
  then (
    let raw_s = model.freshness.last_wall_unix -. since_unix in
    let s = Int.max 0 (Int.of_float raw_s) in
    if s < 60 then Some (Printf.sprintf "%ds" s)
    else if s < 3600 then Some (Printf.sprintf "%dm %02ds" (s / 60) (s mod 60))
    else Some (Printf.sprintf "%dh %02dm" (s / 3600) (s mod 3600 / 60)))
  else None

let format_active_turn_elapsed ~(model : Model.t) (turn : Wire_fleet.active_turn) =
  format_elapsed_since ~model turn.started_at_unix

let reach_label ~(model : Model.t) = function
  | Wire_fleet.Open_tool { reach = Some Wire_fleet.Reach_network; _ } ->
      Some (Ops_common.say model ~ko:"외부 · 네트워크" ~en:"external · network")
  | Wire_fleet.Open_tool { reach = Some Wire_fleet.Reach_model_provider; _ } ->
      Some (Ops_common.say model ~ko:"외부 · 모델" ~en:"external · model")
  | Wire_fleet.Open_tool { reach = Some Wire_fleet.Reach_sandbox; _ } ->
      Some (Ops_common.say model ~ko:"샌드박스" ~en:"sandbox")
  | Wire_fleet.Open_tool { reach = Some Wire_fleet.Reach_masc_state | None; _ }
  | Wire_fleet.Open_response _ ->
      None

(* RFC open-tool-carries-cohort-and-reach D4. The open work, one row each,
   with how long it has been in its current stage. Calls agent core planned
   to run at once sit under one header. A call that leaves MASC says so. *)
let build_progress_rows ~(theme : Theme.t) ~(model : Model.t) ~rail_rgb
    (turn : Wire_fleet.active_turn) =
  let activity_row ~indent activity =
    let glyph, fg =
      match activity with
      | Wire_fleet.Open_response
          { channel = Wire_fleet.Channel_thinking | Wire_fleet.Channel_prefill _; _ } ->
          (Glyph.Ai_spark, theme.status_ai)
      | Wire_fleet.Open_response
          { channel = Wire_fleet.Channel_text | Wire_fleet.Channel_none; _ } ->
          (Glyph.Live_working, theme.status_active)
      | Wire_fleet.Open_tool _ -> (Glyph.Tool_square, theme.status_active)
    in
    let phrase = Say.resolve model.lang (Fleet_store.open_activity_phrase activity) in
    let text =
      match reach_label ~model activity with
      | Some label -> phrase ^ "  · " ^ label
      | None -> phrase
    in
    let text_fg =
      match activity with
      | Wire_fleet.Open_tool { reach = Some (Wire_fleet.Reach_network | Wire_fleet.Reach_model_provider); _ } ->
          theme.status_attention
      | Wire_fleet.Open_tool
          { reach = Some (Wire_fleet.Reach_masc_state | Wire_fleet.Reach_sandbox) | None; _ }
      | Wire_fleet.Open_response _ ->
          theme.text_secondary
    in
    single_span_row ~rail_rgb
      ~prefix:(indent ^ Glyph.to_utf8 glyph ^ " ")
      ~prefix_fg:fg ~text ~text_fg
      ?right_meta:
        (format_elapsed_since ~model (Fleet_store.open_activity_since activity))
      ~right_meta_fg:theme.text_muted ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()
  in
  match turn.preview with
  | Some { Wire_fleet.open_activities = Some (_ :: _ as activities); _ } ->
      List.concat_map
        (function
          | Chat_transcript.Progress_single activity -> [ activity_row ~indent:"  " activity ]
          | Chat_transcript.Progress_batch { size; members } ->
              let running = List.length members in
              let header_text =
                if size > running then
                  Ops_common.say model
                    ~ko:(Printf.sprintf "동시 실행 %d/%d개" running size)
                    ~en:(Printf.sprintf "%d/%d running in batch" running size)
                else
                  Ops_common.say model
                    ~ko:(Printf.sprintf "동시 실행 %d개" running)
                    ~en:(Printf.sprintf "%d running at once" running)
              in
              let header =
                single_span_row ~rail_rgb
                  ~prefix:("  " ^ Glyph.to_utf8 Glyph.Tree_tee ^ " ")
                  ~prefix_fg:theme.status_active ~prefix_attrs:Attr.bold
                  ~text:header_text
                  ~text_fg:theme.status_active ~attrs:Attr.bold
                  ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()
              in
              header
              :: List.map
                   (activity_row ~indent:("  " ^ Glyph.to_utf8 Glyph.Tree_pipe ^ " "))
                   members)
        (Chat_transcript.progress_pieces activities)
  | Some { Wire_fleet.open_activities = Some [] | None; _ } | None -> []

let short_turn_ref_tag (turn : Wire_fleet.active_turn) =
  match turn.turn_ref with
  | None -> None
  | Some tr -> (
      match String.rindex_opt tr '#' with
      | Some idx when idx + 1 < String.length tr ->
          Some (String.sub tr idx (String.length tr - idx))
      | Some _ | None -> None)

let build_active_turn_rows ~(theme : Theme.t) ~(model : Model.t) ~keeper ~width
    (turn : Wire_fleet.active_turn) =
  let is_failed =
    match turn.preview with
    | Some { activity = Wire_fleet.Preview_failed; _ } -> true
    | Some
        {
          activity =
            ( Wire_fleet.Preview_preparing
            | Wire_fleet.Preview_waiting
            | Wire_fleet.Preview_streaming
            | Wire_fleet.Preview_tool_observed );
          _;
        }
    | None ->
        false
  in
  let rail_rgb =
    if is_failed then theme.status_attention else theme.status_active
  in
  let tail_rows =
    match Chat_transcript.active_turn_preview_tail turn with
    | None -> []
    | Some tail ->
        let snippet =
          "… "
          ^ Grapheme.truncate_to_width ~max_width:(Int.max 10 (width - 8)) tail
        in
        [
          single_span_row ~rail_rgb ~prefix:"  " ~prefix_fg:rail_rgb
            ~text:snippet ~text_fg:theme.text_secondary ~attrs:Attr.italic
            ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ();
        ]
  in
  (* The open work shows while the turn runs, whether or not the header
     above it does: the status strip names one thing, these rows name each. *)
  let progress_rows = build_progress_rows ~theme ~model ~rail_rgb turn in
  if not (Chat_transcript.show_active_turn_summary ~model ~keeper turn) then
    progress_rows @ tail_rows
  else
    let summary =
      Printf.sprintf "%s · %s"
        (Ops_common.say model ~ko:"현재 작업" ~en:"Active turn")
        (Say.resolve model.lang
           (Chat_transcript.active_turn_detail_summary
              ~open_work_rendered:(not (List.is_empty progress_rows)) turn))
    in
    let hdr_text =
      Grapheme.truncate_to_width ~max_width:(Int.max 12 (width - 24)) summary
    in
    let right_meta =
      match model.fleet.chat_origin_mode with
      | Fleet_store.Display_origin_bare ->
          if is_failed then Ops_common.say model ~ko:"시도 실패" ~en:"failed"
          else Ops_common.say model ~ko:"진행 중" ~en:"running"
      | Fleet_store.Display_origin_inline | Fleet_store.Display_origin_row -> (
          let parts =
            List.filter_map Fun.id
              [
                short_turn_ref_tag turn;
                format_active_turn_elapsed ~model turn;
              ]
          in
          match parts with
          | [] ->
              if is_failed then Ops_common.say model ~ko:"시도 실패" ~en:"failed"
              else Ops_common.say model ~ko:"진행 중" ~en:"running"
          | _ :: _ -> String.concat " · " parts)
    in
    let hdr_row =
      single_span_row ~rail_rgb
        ~prefix:(Glyph.to_utf8 Glyph.Live_working ^ " ")
        ~prefix_fg:rail_rgb ~prefix_attrs:Attr.bold ~text:hdr_text
        ~text_fg:theme.text_bright ~attrs:Attr.bold ~right_meta
        ~right_meta_fg:rail_rgb ~right_meta_attrs:Attr.italic
        ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()
    in
    (hdr_row :: progress_rows) @ tail_rows

let draw_transcript_rows_arr grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~pad_x ~scroll (arr : transcript_row array) =
  let total = Array.length arr in
  if Rect.is_empty rect || total = 0 then ()
  else
    let max_scroll = Int.max 0 (total - rect.h) in
    let clamped_scroll = Int.max 0 (Int.min max_scroll scroll) in
    let show_follow_cue = clamped_scroll > 0 && rect.h >= 2 in
    let view_h = if show_follow_cue then rect.h - 1 else rect.h in
    let start = Int.max 0 (total - view_h - clamped_scroll) in
    let visible = Int.min view_h (total - start) in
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

let render_empty_chat_context grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name ~hist_obs
    (keeper_opt : Wire_fleet.keeper_summary option) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let inner_c = Card.pad_inner ~pad_x rect in
    let col_w = inner_c.w in
    let panel = Rect.make ~x:inner_c.x ~y:inner_c.y ~w:col_w ~h:inner_c.h in
    if Rect.is_empty panel then ()
    else
      match hist_obs with
      | Observed.Loading _ ->
          (* Pillar 3: During initial history fetch, show a calm left-aligned
             1-line loading whisper on surface_1 — never flash a floating
             centered surface_2 rectangle. *)
          ignore
            (Ops_common.put_line ~clip:panel grid ~x:panel.x ~y:panel.y
               ~max_w:panel.w
               ~style:(Typography.status ~bg ~italic:true theme Theme.Status_active)
               (Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
                ^ Ops_common.say model ~ko:"대화 이력을 불러오는 중…"
                    ~en:"Loading chat history…"))
      | Observed.Value _ | Observed.Absent | Observed.Unreported
      | Observed.Failed _ ->
          let y = ref panel.y in
          let bot = Rect.bottom panel in
          let has_attn = Ops_common.keeper_has_attention model.attention name in
          let company_s, rt_s, status_s, task_s, turns_s =
            match keeper_opt with
            | Some k ->
                let g, _, slbl =
                  Ops_common.keeper_live_status ~has_attention:has_attn k
                in
                let rt = Ops_common.human_runtime_label ~model k in
                let tk =
                  match k.current_task_id with
                  | Some tid -> tid
                  | None -> Ops_common.keeper_turn_summary ~model k
                in
                let tr =
                  let s =
                    Format_val.format_observed Format_val.Count
                      (Observed.map Float.of_int k.total_turns)
                      ~lang:model.lang
                  in
                  if Observed.is_value k.total_turns then
                    s ^ " "
                    ^ Ops_common.say model ~ko:"누적 턴" ~en:"total turns"
                  else s
                in
                ( k.company
                , rt
                , Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang slbl
                , tk
                , tr )
            | None ->
                let dash = Glyph.to_utf8 Glyph.Missing_absent in
                ( dash
                , dash
                , Glyph.to_utf8 Glyph.Live_idle ^ " " ^ dash
                , dash
                , dash )
          in
          let sb_lbl, sb_tone = Ops_common.keeper_sandbox_label ~model name in
          let candle_s =
            match Ops_common.keeper_candle_milli ~model name with
            | Some (_, dec) ->
                Glyph.to_utf8 Glyph.Ai_spark ^ " "
                ^ Ops_common.format_milli_string dec
            | None -> Glyph.to_utf8 Glyph.Missing_absent
          in
          (* 1. Calm left-aligned surface_1 Identity Header (NO centered surface_2 rectangle) *)
          if !y < bot then begin
            let hdr_left = Printf.sprintf "@%s  %s" name status_s in
            let adv =
              Ops_common.put_line ~clip:panel grid ~x:panel.x ~y:!y
                ~max_w:panel.w ~style:(Typography.anchor ~bg theme) hdr_left
            in
            let sub = Printf.sprintf "  %s · %s" company_s sb_lbl in
            if panel.w - adv >= 8 then
              ignore
                (Ops_common.put_line ~clip:panel grid ~x:(panel.x + adv) ~y:!y
                   ~max_w:(panel.w - adv) ~style:(Typography.whisper ~bg theme)
                   sub);
            incr y
          end;
          if !y < bot then begin
            Card.draw_hairline ~pad_x:0 ~bg grid ~rect:panel ~y:!y ~theme;
            incr y
          end;
          let spec_r =
            Rect.make ~x:panel.x ~y:!y ~w:panel.w ~h:(Int.max 0 (bot - !y))
          in
          (* 2. Compact 3-line Spec Strip *)
          if !y < bot then begin
            Ops_common.draw_kv_row grid ~rect:spec_r ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"런타임" ~en:"Runtime")
              ~value:rt_s ();
            incr y
          end;
          if !y < bot then begin
            Ops_common.draw_kv_row grid ~rect:spec_r ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"격리 · 작업" ~en:"Sandbox / Task")
              ~value:(Printf.sprintf "%s · %s" sb_lbl task_s)
              ~val_fg:(Theme.status_color theme sb_tone) ();
            incr y
          end;
          if !y < bot then begin
            Ops_common.draw_kv_row grid ~rect:spec_r ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"누적 턴 · 캔들" ~en:"Total · Candle")
              ~value:(Printf.sprintf "%s  ·  %s" turns_s candle_s)
              ~val_fg:theme.status_ai ();
            incr y
          end;
          (* 3. Honest observation status *)
          if !y < bot then begin
            Card.draw_hairline ~pad_x:0 ~bg grid ~rect:spec_r ~y:!y ~theme;
            incr y
          end;
          if !y < bot then begin
            (match hist_obs with
            | Observed.Failed failure ->
                let tone, label =
                  match Observed.refusal_notice failure with
                  | Some notice -> Theme.Status_attention, Say.resolve model.lang notice
                  | None ->
                      Theme.Status_critical,
                      (Glyph.to_utf8 Glyph.Live_failing ^ " "
                       ^ Ops_common.say model
                           ~ko:("대화 이력 조회 실패: " ^ failure.reason)
                           ~en:("Chat history fetch failed: " ^ failure.reason))
                in
                Card.draw_left_rail ~bg ~tone grid ~x:spec_r.x ~y:!y ~h:1 ~theme;
                ignore
                  (Ops_common.put_line ~clip:spec_r grid ~x:(spec_r.x + 2) ~y:!y
                     ~max_w:(Int.max 0 (spec_r.w - 2))
                     ~style:(Typography.status ~bg ~bold:true theme tone)
                     label)
            | Observed.Loading _ -> ()
            | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                ignore
                  (Ops_common.put_line ~clip:spec_r grid ~x:spec_r.x ~y:!y
                     ~max_w:spec_r.w ~style:(Typography.whisper ~bg theme)
                     (Ops_common.say model
                        ~ko:"아직 대화 이력이 없습니다 · 아래 예시로 바로 대화를 시작하세요."
                        ~en:"No conversation history yet · try one of these starters:")));
            incr y
          end;
          (* 4. Three Violet-railed italic example prompt starters *)
          let starters =
            [
              Ops_common.say model
                ~ko:"\"현재 진행 중인 작업과 차단 요인을 요약해줘\""
                ~en:"\"Summarize your current task and any blockers\"";
              Ops_common.say model
                ~ko:"\"최근 24시간 기억 변경 사항과 핵심 결정을 알려줘\""
                ~en:"\"What changed in your memory over the last 24h?\"";
              Ops_common.say model
                ~ko:"\"/help  ·  [i] 메시지 입력  ·  [V] 음성 PTT\""
                ~en:"\"/help  ·  [i] Compose message  ·  [V] Voice PTT\"";
            ]
          in
          List.iter
            (fun prompt ->
              if !y < bot then begin
                Card.draw_left_rail ~bg ~tone:Theme.Status_ai grid ~x:spec_r.x
                  ~y:!y ~h:1 ~theme;
                let caret_adv =
                  Ops_common.put_line ~clip:spec_r grid ~x:(spec_r.x + 2) ~y:!y
                    ~max_w:2 ~style:(Typography.ai ~bg theme)
                    (Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                in
                ignore
                  (Ops_common.put_line ~clip:spec_r grid
                     ~x:(spec_r.x + 2 + caret_adv) ~y:!y
                     ~max_w:(Int.max 0 (spec_r.w - 2 - caret_adv))
                     ~style:(Typography.whisper ~bg theme)
                     prompt);
                incr y
              end)
            starters

let draw_keeper_status_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~activity =
  if not (Rect.is_empty rect) then begin
    let bg = Color.of_rgb theme.surface_1 in
    let activity =
      Option.map
        (Composer.activity_runs ~theme ~bg ~lang:model.lang
           ~animate:(not (Chat_transcript.reduce_motion model)))
        activity
    in
    let voice_error =
      match model.drafts.voice with
      | Drafts.Voice_error error ->
          let label = Ops_common.say model ~ko:"음성 오류" ~en:"Voice error" in
          Some (label, label ^ Typography.sep_dot ^ error)
      | Drafts.Voice_recording _ | Drafts.Voice_transcribing | Drafts.Voice_off ->
          None
    in
    let available = Int.max 0 (rect.w - 4) in
    let voice_w, voice_text =
      match voice_error with
      | None -> (0, "")
      | Some (label, detail) ->
          let label_w = Grapheme.display_width label in
          let budget =
            match activity with
            | None -> available
            | Some runs ->
                let activity_w =
                  List.fold_left (fun width (_, s) -> width + Grapheme.display_width s)
                    0 runs
                in
                Int.min available (Int.max label_w (available - activity_w - 2))
          in
          if budget <= label_w then (budget, label)
          else (Int.min budget (Grapheme.display_width detail), detail)
    in
    Option.iter
      (fun runs ->
        let x = rect.x + 2 in
        let voice_reserve = if voice_w > 0 then voice_w + 2 else 0 in
        let max_w = Int.max 0 (available - voice_reserve) in
        Composer.draw_activity_runs grid
          ~rect:(Rect.make ~x ~y:rect.y ~w:max_w ~h:1) runs)
      activity;
    if voice_w > 0 then
      let x =
        if Option.is_some activity then Rect.right rect - voice_w - 2
        else rect.x + 2
      in
      ignore
        (Ops_common.put_line ~clip:rect grid ~x ~y:rect.y ~max_w:voice_w
           ~style:(Typography.status ~bg theme Theme.Status_attention) voice_text)
  end

let render_chat_tab ?history_rows grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name ~activity keeper_opt =
  if Rect.is_empty rect then ()
  else
    let status_h = if rect.h >= 2 then 1 else 0 in
    let body_rect, status_rect =
      Rect.split_v rect ~top_h:(Int.max 0 (rect.h - status_h))
    in
    let pad_x = Ops_common.pad_x_for ~model body_rect in
    let prose_w =
      Chat_transcript.prose_width ~content_w:(body_rect.w - (2 * pad_x))
    in
    (* The history is laid out again only when its layout or its messages
       changed since the rows were kept. *)
    let history_section_rows msgs =
      let layout = history_layout_of ~model ~keeper_name:name ~width:prose_w in
      match history_rows with
      | Some kept -> History_rows.rows kept ~layout ~messages:msgs
      | None -> build_history_rows ~layout msgs
    in
    let hist_obs =
      match Fleet_store.String_map.find_opt name model.fleet.chat_histories with
      | Some o -> o
      | None -> Observed.unreported
    in
    let sections = Chat_transcript.project_transcript ~model ~keeper:name in
    let build_multi_sections () =
      let _, rev_rows =
        List.fold_left
          (fun (first, acc) sec ->
            let sec_rows =
              match sec with
              | Chat_transcript.Section_history msgs ->
                  history_section_rows msgs
              | Chat_transcript.Section_active_turn turn ->
                  build_active_turn_rows ~theme ~model ~keeper:name
                    ~width:prose_w turn
              | Chat_transcript.Section_pending items ->
                  build_pending_tx_rows ~theme ~model ~keeper:name ~width:prose_w
                    items
              | Chat_transcript.Section_stream sp ->
                  build_stream_rows ~theme ~model ~keeper_name:name
                    ~width:prose_w sp
            in
            if sec_rows = [] then (first, acc)
            else
              let with_sep =
                if first then sec_rows
                else blank_row ~bg_rgb:theme.surface_1 :: sec_rows
              in
              (false, List.rev_append with_sep acc))
          (true, []) sections
      in
      Array.of_list (List.rev rev_rows)
    in
    let all_rows_arr =
      match sections with
      | [ sec ] -> (
          match sec with
          | Chat_transcript.Section_history msgs -> (
              let layout =
                history_layout_of ~model ~keeper_name:name ~width:prose_w
              in
              match history_rows with
              | Some kept -> History_rows.rows_array kept ~layout ~messages:msgs
              | None -> Array.of_list (build_history_rows ~layout msgs))
          | Chat_transcript.Section_active_turn _
          | Chat_transcript.Section_pending _
          | Chat_transcript.Section_stream _ ->
              build_multi_sections ())
      | [] | _ :: _ :: _ -> build_multi_sections ()
    in
    let total_r = Array.length all_rows_arr in
    if total_r = 0 then
      render_empty_chat_context grid ~rect:body_rect ~theme ~model ~name
        ~hist_obs keeper_opt
    else begin
      draw_transcript_rows_arr grid ~rect:body_rect ~theme ~model ~pad_x
        ~scroll:model.fleet.chat_scroll_offset all_rows_arr;
      let max_s = Int.max 0 (total_r - body_rect.h) in
      let clamped_s = Int.max 0 (Int.min max_s model.fleet.chat_scroll_offset) in
      if clamped_s > 0 && body_rect.h >= 2 then begin
        let cue_y = Rect.bottom body_rect - 1 in
        let cue_r =
          Rect.make ~x:body_rect.x ~y:cue_y ~w:body_rect.w ~h:1
        in
        let cue_bg = Color.of_rgb theme.surface_2 in
        Cell_grid.fill_rect ~clip:body_rect grid ~rect:cue_r
          ~style:(Typography.accent ~bg:cue_bg ~bold:true theme) ();
        let cue_txt =
          Ops_common.say model
            ~ko:(Printf.sprintf "↓ 아래 %d줄 · [End] 최신 따라가기" clamped_s)
            ~en:(Printf.sprintf "↓ %d lines below · [End] Follow" clamped_s)
        in
        ignore
          (Ops_common.put_line ~clip:cue_r grid ~x:(body_rect.x + pad_x)
             ~y:cue_y ~max_w:(Int.max 0 (body_rect.w - (2 * pad_x)))
             ~style:(Typography.accent ~bg:cue_bg ~bold:true theme) cue_txt)
      end
    end;
    if status_h = 1 then
      draw_keeper_status_strip grid ~rect:status_rect ~theme ~model ~activity

(* --- Tab 2: Memory (Rich Explorer + 24-bin Age Ladder + Braille Trend + Librarian) --- *)

let writer_state_badge = function
  | Wire_knowledge.Writer_open ->
      (Glyph.Live_healthy, Theme.Status_ok, Say.make ~ko:"기록 가능" ~en:"Open")
  | Wire_knowledge.Writer_idle ->
      (Glyph.Live_idle, Theme.Status_ok, Say.make ~ko:"유휴" ~en:"Idle")
  | Wire_knowledge.Writer_asking ->
      (Glyph.Action_required, Theme.Status_attention, Say.make ~ko:"질문 중" ~en:"Asking")
  | Wire_knowledge.Writer_resting ->
      (Glyph.Live_paused, Theme.Status_historical, Say.make ~ko:"휴식 중" ~en:"Resting")
  | Wire_knowledge.Writer_refused_at_bottom ->
      (Glyph.Warning_triangle, Theme.Status_attention, Say.make ~ko:"바닥 거절" ~en:"Refused")
  | Wire_knowledge.Writer_booting ->
      (Glyph.Live_working, Theme.Status_active, Say.make ~ko:"기동 중" ~en:"Booting")
  | Wire_knowledge.Writer_retired ->
      (Glyph.Live_paused, Theme.Status_historical, Say.make ~ko:"은퇴" ~en:"Retired")
  | Wire_knowledge.Writer_stopped reason ->
      ( Glyph.Live_failing
      , Theme.Status_critical
      , Say.make ~ko:("중지: " ^ reason) ~en:("Stopped: " ^ reason) )
  | Wire_knowledge.Writer_no_writer ->
      (Glyph.Missing_absent, Theme.Status_historical, Say.make ~ko:"라이터 없음" ~en:"No Writer")

let render_memory_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name ~focused =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let subbar_h = if rect.h >= 4 then 1 else 0 in
    let subbar_rect, rect =
      if subbar_h = 1 then Rect.split_v rect ~top_h:1
      else (Rect.empty, rect)
    in
    let personal =
      match Model.personal_memory_in_front model with
      | Some view when String.equal view.keeper name -> Some view
      | Some _ | None -> None
    in
    if subbar_h = 1 then begin
      let ksv = model.knowledge.keeper_memory_subview in
      let shown subview =
        Option.is_none personal
        && Knowledge_store.equal_keeper_memory_subview ksv subview
      in
      let sub_pills =
        [
          ( Ops_common.say model ~ko:"[v] 탐색·Diff" ~en:"[v] Explorer & Diff"
          , shown Knowledge_store.Kmem_diff_flow
          , Some Theme.Status_active );
          ( Ops_common.say model ~ko:"헬스" ~en:"Health"
          , shown Knowledge_store.Kmem_health
          , Some Theme.Status_ok );
          ( Ops_common.say model ~ko:"팩트 트리" ~en:"Facts Tree"
          , shown Knowledge_store.Kmem_facts_tree
          , Some Theme.Status_ai );
          ( Ops_common.say model ~ko:"저널" ~en:"Journal"
          , shown Knowledge_store.Kmem_journal
          , Some Theme.Status_attention );
          ( Ops_common.say model ~ko:"[E] 개인 기억" ~en:"[E] Personal"
          , Option.is_some personal
          , Some Theme.Status_attention );
        ]
      in
      ignore (Ops_common.draw_pills grid ~rect:subbar_rect ~theme ~bg sub_pills)
    end;
    match personal with
    | Some view ->
        Keeper_personal_memory_view.draw grid ~rect ~theme ~model ~view
    | None ->
    match model.knowledge.memory_diagram with
    | Some diagram
      when Knowledge_store.memory_diagram_matches_scope
             ~keeper_opt:(Some name) diagram ->
        let content = Card.pad_inner ~pad_x rect in
        Masc_tui_screens_core.Memory_explorer.render_memory_diagram ~grid
          ~rect:content ~theme ~lang:model.lang ~now:model.freshness.last_mono ~diagram
    | Some _ | None ->
    if
      not
        (Knowledge_store.equal_keeper_memory_subview
           model.knowledge.keeper_memory_subview Knowledge_store.Kmem_diff_flow)
    then begin
      let content = Card.pad_inner ~pad_x rect in
      if not (Rect.is_empty content) then begin
        let lines =
          Update_nav.keeper_memory_subview_lines ~width:content.w ~name
            model.knowledge
        in
        let line_count = List.length lines in
        let chart_rows =
          if
            Knowledge_store.equal_keeper_memory_subview
              model.knowledge.keeper_memory_subview Knowledge_store.Kmem_health
          then
            (* Charts use the rows left after the scrollable diagnostics. *)
            let chart_space, _ =
              Rect.split_v content ~top_h:(Int.max 0 (content.h - line_count))
            in
            Masc_tui_screens_core.Memory_explorer.render_keeper_health_charts
              ~grid ~rect:chart_space ~theme ~model ~keeper:name
          else 0
        in
        let _, content = Rect.split_v content ~top_h:chart_rows in
        let max_skip = Int.max 0 (line_count - content.h) in
        let skip =
          Int.min max_skip (Int.max 0 model.nav.keeper_detail_scroll_offset)
        in
        let y = ref content.y and bot = Rect.bottom content in
        List.iter
          (fun (ln : Update_nav.styled_line) ->
            if !y < bot then begin
              let put st =
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:st ln.text)
              in
              (match ln.tone with
              | Update_nav.Line_section ->
                  Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                    ~y:!y ~theme
              | Update_nav.Line_selected ->
                  let row_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1
                  in
                  let sel_bg = Color.of_rgb theme.selection_bg in
                  Cell_grid.fill_rect ~clip:content grid ~rect:row_rect
                    ~style:
                      (Style.make ~fg:(Color.of_rgb theme.text_primary)
                         ~bg:sel_bg ())
                    ();
                  put (Typography.anchor ~bg:sel_bg theme)
              | Update_nav.Line_accent ->
                  put
                    (Typography.status ~bg ~bold:true theme Theme.Status_active)
              | Update_nav.Line_error ->
                  put (Typography.status ~bg theme Theme.Status_critical)
              | Update_nav.Line_warn ->
                  put (Typography.status ~bg theme Theme.Status_attention)
              | Update_nav.Line_ok ->
                  put (Typography.status ~bg theme Theme.Status_ok)
              | Update_nav.Line_plain -> put (Typography.structure ~bg theme));
              incr y
            end)
          (Store_scroll.drop skip lines)
      end
    end
    else begin
    let footer_h = if rect.h >= 7 then 2 else 0 in
    let body_rect, writer_rect =
      Rect.split_v rect ~top_h:(Int.max 0 (rect.h - footer_h))
    in
    let content = Card.pad_inner ~pad_x body_rect in
    let writer_c = Card.pad_inner ~pad_x writer_rect in
    let draw_librarian_footer (ws_opt : Wire_knowledge.keeper_writer_status option) =
      if footer_h >= 2 && not (Rect.is_empty writer_c) then begin
        Card.draw_hairline ~pad_x:0 ~bg
          ~label:
            (Ops_common.say model ~ko:"사서 라이터 · 복구 액션"
               ~en:"Librarian Writer & Recovery")
          grid ~rect:writer_c ~y:writer_c.y ~theme;
        let py = writer_c.y + 1 in
        let format_snap = function
          | Some (Wire_knowledge.Snapshot_file_present { sha; _ }) ->
              let short =
                if String.length sha > 8 then String.sub sha 0 8 else sha
              in
              " · snap:" ^ short
          | Some (Wire_knowledge.Snapshot_file_fault f) -> " · snap:" ^ f
          | None -> ""
        in
        let status_line, tone =
          match ws_opt with
          | Some
              (Wire_knowledge.Keeper_writer_active
                 { state; available_act_tokens; snapshot_file }) ->
              let g, t, lbl = writer_state_badge state in
              let snap = format_snap snapshot_file in
              let acts =
                if available_act_tokens = [] then ""
                else
                  "  " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
                  ^ Ops_common.say model ~ko:"복구: " ~en:"Acts: "
                  ^ String.concat " "
                      (List.map (fun tok -> "[" ^ tok ^ "]") available_act_tokens)
              in
              (Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang lbl ^ snap ^ acts, t)
          | Some Wire_knowledge.Keeper_writer_none ->
              ( Glyph.to_utf8 Glyph.Missing_absent ^ " "
                ^ Ops_common.say model ~ko:"활성 라이터 없음" ~en:"No active writer"
              , Theme.Status_historical )
          | Some Wire_knowledge.Keeper_writer_none_in_process ->
              ( Glyph.to_utf8 Glyph.Live_paused ^ " "
                ^ Ops_common.say model ~ko:"프로세스 내 라이터 비활성"
                    ~en:"No in-process writer"
              , Theme.Status_historical )
          | None -> (
              match Observed.to_option model.knowledge.world_memory with
              | Some wm -> (
                  match wm.librarian_writers with
                  | Wire_knowledge.Writers_running { keepers; _ } -> (
                      match
                        List.find_opt
                          (fun (r : Wire_knowledge.librarian_writer_row) ->
                            String.equal r.keeper name)
                          keepers
                      with
                      | Some row ->
                          let g, t, lbl = writer_state_badge row.state in
                          let snap = format_snap row.snapshot_file in
                          let acts =
                            if row.available_act_tokens = [] then ""
                            else
                              " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
                              ^ String.concat " "
                                  (List.map (fun tk -> "[" ^ tk ^ "]")
                                     row.available_act_tokens)
                          in
                          ( Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang lbl
                            ^ snap ^ acts
                          , t )
                      | None ->
                          ( Glyph.to_utf8 Glyph.Live_idle ^ " "
                            ^ Ops_common.say model ~ko:"대기 중" ~en:"Standing by"
                          , Theme.Status_historical ))
                  | Wire_knowledge.Writers_none_in_process ->
                      ( Glyph.to_utf8 Glyph.Missing_absent ^ " "
                        ^ Ops_common.say model ~ko:"라이터 없음" ~en:"No writer"
                      , Theme.Status_historical ))
              | None ->
                  ( Glyph.to_utf8 Glyph.Missing_unreported ^ " "
                    ^ Ops_common.say model ~ko:"라이터 상태 미보고"
                        ~en:"Writer unreported"
                  , Theme.Status_historical ))
        in
        let act_receipt =
          match model.knowledge.last_memory_act_answer with
          | Some (k, ans) when String.equal k name -> (
              match ans with
              | Wire_knowledge.Memory_act_done st ->
                  let _, _, lbl = writer_state_badge st in
                  " · " ^ Ops_common.say model ~ko:"최근 결과: " ~en:"Last: "
                  ^ Say.resolve model.lang lbl
              | Wire_knowledge.Memory_act_refused { code; _ } ->
                  " · " ^ Ops_common.say model ~ko:"거절: " ~en:"Refused: " ^ code
              | Wire_knowledge.Memory_act_invalid msg -> " · " ^ msg
              | Wire_knowledge.Memory_act_no_writer ->
                  " · " ^ Ops_common.say model ~ko:"라이터 없음" ~en:"No writer")
          | Some _ | None -> ""
        in
        ignore
          (Ops_common.put_line ~clip:writer_c grid ~x:writer_c.x ~y:py
             ~max_w:writer_c.w
             ~style:(Typography.status ~bg theme tone)
             (status_line ^ act_receipt))
      end
    in
    let writer_status_opt =
      match
        Observed.to_option
          (Knowledge_store.memory_diff_for ~keeper:(Some name)
             ~window:model.knowledge.memory_diff_window model.knowledge)
      with
      | Some
          {
            scope = Wire_knowledge.Scope_keeper kp;
            body = Wire_knowledge.Keeper_diff { writer_status; _ };
            _;
          }
        when String.equal kp name ->
          writer_status
      | Some
          {
            scope = Wire_knowledge.Scope_world | Wire_knowledge.Scope_keeper _;
            body = Wire_knowledge.Keeper_diff _ | Wire_knowledge.World_diff _;
            _;
          }
      | None ->
          None
    in
    Masc_tui_screens_core.Memory_explorer.render_keeper_memory ~grid
      ~rect:content ~theme ~bp:(Ops_common.layout_bp model) ~model ~keeper:name
      ~focused ~diff_scroll:model.nav.keeper_detail_scroll_offset;
    draw_librarian_footer writer_status_opt
    end

(* --- Tab 3: Work & Candle (ZERO Nested Boxes — uses v_hairline / hairline!) --- *)

let render_board_recovery grid ~(rect : Rect.t) ~theme ~(model : Model.t) ~name =
  let module Q = Board_quarantine in
  let say = Ops_common.say model in
  let e = Board_recovery.entry ~keeper:name model.knowledge.board_recovery in
  let area = Card.pad_inner ~pad_x:(Ops_common.pad_x_for ~model rect) rect in
  let y = ref area.y in
  let line style text =
    if !y < area.y + area.h then begin
      ignore (Cell_grid.put_text ~clip:area grid ~x:area.x ~y:!y ~style text);
      incr y
    end
  in
  let value = Typography.primary theme and detail = Typography.structure theme in
  let warn = Typography.status theme Theme.Status_attention in
  let error = Typography.status theme Theme.Status_critical in
  line (Typography.anchor theme) (say ~ko:"Board 격리 복구" ~en:"Board quarantine recovery" ^ " · @" ^ name);
  line detail (say ~ko:"↑↓ 후보 선택 · r 목록 새로고침 · v 작업·캔들"
                  ~en:"↑↓ select candidate · r refresh · v Work & Candle");
  let inventory = Observed.to_option e.inventory in
  (match e.command with
   | Board_recovery.Idle -> ()
   | Board_recovery.Submitting target ->
       line warn (say ~ko:"복구 요청 전송 중" ~en:"Submitting recovery" ^ " · " ^ target.candidate_id)
   | Board_recovery.Result (target, outcome) ->
       let label = match outcome with
         | Board_recovery.Accepted { wake; audit } ->
             let wake_label = match wake with
               | Q.Signaled -> say ~ko:"작업자에 알림" ~en:"Worker signaled"
               | Q.Coalesced -> say ~ko:"기존 작업자 알림에 병합" ~en:"Worker wake coalesced"
               | Q.Not_registered -> say ~ko:"등록된 작업자 없음" ~en:"No worker registered" in
             let audit_label = match audit with
               | Q.Recorded -> ""
               | Q.Recording_failed -> " · " ^ say ~ko:"감사 기록 실패" ~en:"Audit recording failed" in
             say ~ko:"서버 접수" ~en:"Server accepted" ^ " · " ^ wake_label ^ audit_label
         | Rejected reason -> say ~ko:"서버 거절" ~en:"Rejected" ^ " · " ^ reason
         | Unconfirmed reason -> say ~ko:"결과 미확인" ~en:"Outcome unconfirmed" ^ " · " ^ reason in
       line warn (label ^ " · " ^ target.candidate_id);
       Option.iter (fun (current : Q.inventory) ->
         let read_back = match List.find_opt (Q.same_candidate target) current.items with
           | Some item -> Q.inventory_phase_to_string item.phase
           | None when current.errors <> [] -> say ~ko:"원장 읽기 불완전" ~en:"Incomplete ledger read"
           | None -> say ~ko:"같은 격리 ID가 목록에 없음" ~en:"Quarantine generation absent" in
         line detail (say ~ko:"같은 후보 재조회" ~en:"Read-back" ^ " · " ^ read_back)) inventory);
  match e.inventory with
  | Observed.Unreported | Observed.Loading _ | Observed.Absent ->
      line detail (say ~ko:"격리 원장 조회 중…" ~en:"Reading quarantine ledger…")
  | Observed.Failed { reason; _ } ->
      line error (say ~ko:"격리 원장 조회 실패" ~en:"Quarantine read failed" ^ " · " ^ reason)
  | Observed.Value { data; _ } as obs ->
      let stale = Observed.is_stale obs in
      List.iter (fun (failure : Q.inventory_error) ->
        line error (Q.inventory_error_kind_to_string failure.kind)) data.errors;
      if data.items = [] && data.errors = [] then line detail (say ~ko:"격리 기록 없음" ~en:"No quarantine records");
      let index = Board_recovery.selection_index e in
      (match Option.bind index (List.nth_opt data.items) with
       | None when data.items <> [] ->
           line warn (say ~ko:"선택한 격리가 바뀌었습니다. ↑↓로 후보를 선택하세요."
                          ~en:"The selected generation changed. Use ↑↓ to select a candidate.")
       | None -> ()
       | Some item ->
           if Option.is_some (Board_recovery.actionable e) then
             line (Typography.accent theme) (say ~ko:"c  확인 후 재큐잉" ~en:"c  Acknowledge and requeue");
           let identity key id =
             Memory_lineage.wrap_full_lines ~max_cells:(max 1 area.w) (key ^ " " ^ id)
             |> List.iter (line value) in
           identity "candidate" item.candidate_id;
           identity "partition" item.partition_id;
           identity "quarantine" item.quarantine_id;
           line detail (Q.quarantine_failure_category_to_string item.failure_category ^ " · " ^
                        Q.inventory_phase_to_string item.phase));
      if stale then line warn (say ~ko:"마지막 관측 · r 새로고침" ~en:"Last observation · r refresh");
      let space = max 0 (area.y + area.h - !y) in
      let at = Option.value index ~default:0 in
      let start = max 0 (min (List.length data.items - space) (at - space + 1)) in
      List.drop start data.items |> List.take space |> List.iteri (fun offset (item : Q.inventory_item) ->
        let selected = Option.equal Int.equal (Some (offset + start)) index in
        line (if selected then Typography.anchor theme else value)
          ((if selected then "› " else "  ") ^ Q.inventory_phase_to_string item.phase ^ " · " ^ item.candidate_id))

let find_ssh_pool_for_keeper (model : Model.t) ~name =
  match Observed.to_option model.infra.sandboxes with
  | None -> None
  | Some snap ->
      List.find_opt
        (fun (p : Wire_infra.ssh_pool) ->
          List.exists
            (fun (s : Wire_infra.ssh_keeper_session) ->
              String.equal s.keeper name)
            p.keeper_sessions)
        snap.ssh_pools

let resolve_keeper_sandbox (model : Model.t) ~name
    ~(detail : Wire_infra.keeper_sandbox_response option) =
  match detail with
  | Some (resp : Wire_infra.keeper_sandbox_response) ->
      let pool_opt =
        match resp.sandbox with
        | Wire_infra.Sandbox_ssh_keeper { pool = Some p; _ } -> Some p
        | Wire_infra.Sandbox_ssh_keeper { pool = None; _ } ->
            find_ssh_pool_for_keeper model ~name
        | Wire_infra.Sandbox_microvm _
        | Wire_infra.Sandbox_ssh_unbound _
        | Wire_infra.Sandbox_docker _ ->
            None
      in
      Some (resp.sandbox, pool_opt)
  | None -> (
      match Observed.to_option model.infra.sandboxes with
      | None -> None
      | Some snap -> (
          match
            List.find_opt
              (fun (g : Wire_infra.microvm_guest) -> String.equal g.keeper name)
              snap.microvm_guests
          with
          | Some g -> Some (Wire_infra.Sandbox_microvm g, None)
          | None -> (
              let ssh_hit =
                List.find_map
                  (fun (p : Wire_infra.ssh_pool) ->
                    match
                      List.find_opt
                        (fun (s : Wire_infra.ssh_keeper_session) ->
                          String.equal s.keeper name)
                        p.keeper_sessions
                    with
                    | Some sess -> Some (sess, p)
                    | None -> None)
                  snap.ssh_pools
              in
              match ssh_hit with
              | Some (sess, pool) ->
                  Some
                    ( Wire_infra.Sandbox_ssh_keeper
                        { session = sess; pool = Some pool }
                    , Some pool )
              | None -> (
                  match
                    List.find_opt
                      (fun (u : Wire_infra.ssh_unbound_keeper) ->
                        String.equal u.keeper name)
                      snap.ssh_unbound_keepers
                  with
                  | Some u -> Some (Wire_infra.Sandbox_ssh_unbound u, None)
                  | None -> (
                      match
                        List.find_opt
                          (fun (d : Wire_infra.docker_keeper) ->
                            String.equal d.keeper name)
                          snap.docker_keepers
                      with
                      | Some d -> Some (Wire_infra.Sandbox_docker d, None)
                      | None -> None)))))

let network_mode_text ~lang = function
  | Wire_infra.Net_inherit -> Say.resolve lang (Say.make ~ko:"상속 (inherit)" ~en:"inherit")
  | Wire_infra.Net_none -> Say.resolve lang (Say.make ~ko:"차단 (none)" ~en:"none (isolated)")
  | Wire_infra.Net_policy -> Say.resolve lang (Say.make ~ko:"정책 (policy)" ~en:"policy")

let render_sandbox_summary grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let y = ref rect.y and bot = Rect.bottom rect in
    Card.draw_hairline ~pad_x:0 ~bg
      ~label:
        (Ops_common.say model
           ~ko:"샌드박스 · [e] 설정 · [p] 프로브 · [o] Infra"
           ~en:"Sandbox · [e] Settings · [p] Probe · [o] Infra")
      grid ~rect ~y:!y ~theme;
    incr y;
    let read = Infra_store.keeper_sandbox_read_for ~keeper:name model.infra in
    let detail = Option.map fst (Infra_store.keeper_sandbox_detail read) in
    let resolved = resolve_keeper_sandbox model ~name ~detail in
    let module U = Masc_tui_screens_core.Render_util in
    let fallback =
      if Option.is_none detail && Option.is_some resolved then
        Some (if model.infra.sandboxes_fallback_404 then U.Keeper_roster else U.Fleet_snapshot)
      else None
    in
    if !y < bot then
      y :=
        !y
        + U.draw_sandbox_detail_notice grid
            ~rect:(Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:(bot - !y))
            ~theme ~lang:model.lang ~read ~fallback;
    if !y < bot then
      match resolved with
      | None -> (
          match Fleet_store.sandbox_profile_of ~keeper:name model.fleet with
          | Some _ ->
              let lbl, tone = Ops_common.keeper_sandbox_label ~model name in
              Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
                ~key:(Ops_common.say model ~ko:"목록 프로필" ~en:"Roster profile")
                ~value:lbl ~val_fg:(Theme.status_color theme tone)
                ~val_attrs:Attr.bold ()
          | None -> ())
      | Some (Wire_infra.Sandbox_microvm g, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:(Printf.sprintf "%s · %s (%s)" g.backend g.guest_name g.presence)
            ~val_fg:theme.accent ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then begin
            let sock_str, sock_fg =
              match g.agent_socket with
              | Wire_infra.Socket_present { path_basename } ->
                  ( Glyph.to_utf8 Glyph.Live_healthy ^ " present"
                    ^ (match path_basename with Some b -> " (" ^ b ^ ")" | None -> "")
                  , theme.status_ok )
              | Wire_infra.Socket_absent { path_basename } ->
                  ( Glyph.to_utf8 Glyph.Live_failing ^ " absent"
                    ^ (match path_basename with Some b -> " (" ^ b ^ ")" | None -> "")
                  , theme.status_critical )
              | Wire_infra.Socket_non_socket { file_kind } ->
                  ( Glyph.to_utf8 Glyph.Warning_triangle ^ " non-socket"
                    ^ (match file_kind with Some k -> " (" ^ k ^ ")" | None -> "")
                  , theme.status_attention )
              | Wire_infra.Socket_unreadable { detail } ->
                  ( Glyph.to_utf8 Glyph.Live_failing ^ " unreadable"
                    ^ (match detail with Some d -> ": " ^ d | None -> "")
                  , theme.status_critical )
            in
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"소켓" ~en:"Socket")
              ~value:
                (sock_str ^ " · " ^ network_mode_text ~lang:model.lang g.network_mode)
              ~val_fg:sock_fg ();
            incr y
          end;
          if !y < bot then
            let m24 = g.metrics_24h in
            let summary =
              Printf.sprintf "24h: %d calls · %d fail" m24.calls
                m24.failures
            in
            let st =
              if m24.failures > 0 then
                Typography.status ~bg theme Theme.Status_attention
              else Typography.whisper ~bg theme
            in
            ignore
              (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y ~max_w:rect.w
                 ~style:st summary)
      | Some
          ( Wire_infra.Sandbox_ssh_keeper { session = sess; pool = embedded_pool }
          , pool_opt ) ->
          let pool_opt =
            match pool_opt with Some _ as p -> p | None -> embedded_pool
          in
          let pool_desc, reach_str, reach_fg =
            match pool_opt with
            | Some p ->
                let r_s, r_fg =
                  match p.reachability with
                  | Wire_infra.Ssh_reachable { rtt_ms; _ } ->
                      ( Printf.sprintf "%s %.1fms"
                          (Glyph.to_utf8 Glyph.Live_healthy)
                          rtt_ms
                      , theme.status_ok )
                  | Wire_infra.Ssh_probe_pending ->
                      ( Glyph.to_utf8 Glyph.Transport_reconnecting ^ " probing…"
                      , theme.status_active )
                  | Wire_infra.Ssh_unreachable { detail; _ } ->
                      ( Glyph.to_utf8 Glyph.Live_failing ^ " " ^ detail
                      , theme.status_critical )
                in
                ( Printf.sprintf "%s (%s@%s:%d)" p.pool_name p.unix_user p.host
                    p.port
                , r_s
                , r_fg )
            | None -> ("remote_ssh", "pool pending", theme.text_muted)
          in
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"SSH 풀" ~en:"SSH Pool")
            ~value:pool_desc ~val_fg:theme.accent ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then begin
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"연결" ~en:"Liveness")
              ~value:reach_str ~val_fg:reach_fg ();
            incr y
          end;
          if !y < bot then
            ignore
              (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y ~max_w:rect.w
                 ~style:(Typography.whisper ~bg theme)
                 (Printf.sprintf "24h: %d calls · %d fail"
                    sess.metrics_24h.calls sess.metrics_24h.failures))
      | Some (Wire_infra.Sandbox_ssh_unbound u, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:(Printf.sprintf "%s · %s" u.backend u.binding_state)
            ~val_fg:theme.status_attention ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then
            Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
              ~key:(Ops_common.say model ~ko:"엔드포인트" ~en:"Endpoint")
              ~value:
                (Option.value
                   ~default:(Glyph.to_utf8 Glyph.Missing_absent)
                   u.remote_endpoint)
              ()
      | Some (Wire_infra.Sandbox_docker d, _) ->
          Ops_common.draw_kv_row grid ~rect ~y:!y ~theme ~bg ~label_w:10
            ~key:(Ops_common.say model ~ko:"백엔드" ~en:"Backend")
            ~value:
              (d.backend ^ " · " ^ network_mode_text ~lang:model.lang d.network_mode)
            ~val_fg:theme.status_active ~val_attrs:Attr.bold ();
          incr y;
          if !y < bot then
            ignore
              (Ops_common.put_line ~clip:rect grid ~x:rect.x ~y:!y ~max_w:rect.w
                 ~style:(Typography.whisper ~bg theme)
                 (Printf.sprintf "24h: %d calls · %d fail"
                    d.metrics_24h.calls d.metrics_24h.failures))

let render_work_sandbox_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let is_hsplit = rect.w >= 76 in
    let left_rect, right_rect =
      if is_hsplit then
        match Layout.split_h ~gap:3 rect [ Layout.Ratio 0.54; Layout.Flex 1 ] with
        | [ l; r ] -> (l, r)
        | _ -> (rect, Rect.empty)
      else
        match Layout.split_v ~gap:1 rect [ Layout.Ratio 0.56; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (rect, Rect.empty)
    in
    if is_hsplit && not (Rect.is_empty right_rect) && right_rect.x >= 2 then
      Card.draw_v_hairline ~bg grid ~x:(right_rect.x - 2) ~y:rect.y ~h:rect.h
        ~theme;
    (* Left/Top: Assigned Tasks + Schedules + Board posts *)
    let l_content = Card.pad_inner ~pad_x left_rect in
    let keeper_tasks =
      List.filter
        (fun (tk : Wire_work.task) ->
          match Ops_common.task_assignee_opt tk.status with
          | Some a -> String.equal a name
          | None -> false)
        (Work_store.tasks model.work)
    in
    let keeper_scheds =
      Keeper_cadence.keeper_schedules ~name (Work_store.schedules_list model.work)
    in
    let keeper_posts =
      List.filter
        (fun (p : Wire_knowledge.board_post) -> String.equal p.author name)
        (Knowledge_store.filtered_posts model.knowledge)
    in
    let rows_acc = ref [] in
    let push_hairline label = rows_acc := `Hairline label :: !rows_acc in
    let push_line ~fg ~attrs line =
      rows_acc := `Line (fg, attrs, line) :: !rows_acc
    in
    let quarantine_count =
      let e = Board_recovery.entry ~keeper:name model.knowledge.board_recovery in
      match Observed.to_option e.inventory with
      | Some inv -> List.length inv.items
      | None -> 0
    in
    if quarantine_count > 0 then
      push_line
        ~fg:(Theme.status_color theme Theme.Status_attention)
        ~attrs:Attr.bold
        (Ops_common.say model
           ~ko:
             (Printf.sprintf "%s [v] Board 격리 복구 (%d건 대기)"
                (Glyph.to_utf8 Glyph.Warning_triangle)
                quarantine_count)
           ~en:
             (Printf.sprintf "%s [v] Board quarantine recovery (%d pending)"
                (Glyph.to_utf8 Glyph.Warning_triangle)
                quarantine_count))
    else
      push_line ~fg:theme.text_secondary ~attrs:Attr.none
        (Ops_common.say model ~ko:"[v] Board 격리 복구"
           ~en:"[v] Board quarantine recovery");
    let now_unix = model.freshness.last_wall_unix in
    let say = Ops_common.say model in
    push_hairline (say ~ko:"주기" ~en:"Cadence");
    (match Fleet_store.turn_pulse model.fleet name with
     | None ->
         push_line ~fg:theme.text_muted ~attrs:Attr.italic
           (say ~ko:"서버가 보낸 턴 기록이 없습니다" ~en:"The server sent no turn pulse")
     | Some pulse ->
         List.iter
           (fun hours ->
             let w = Keeper_cadence.window ~now_unix ~hours pulse in
             let rate =
               match w.known_from with
               | None ->
                   Printf.sprintf " · %s %.1f" (say ~ko:"시간당" ~en:"per hour")
                     (Float.of_int w.turns /. Float.of_int hours)
               | Some since ->
                   Printf.sprintf " · %s %s"
                     (say ~ko:"기록 시작" ~en:"counted since")
                     (Ops_common.format_age ~now_unix since ~lang:model.lang)
             in
             let outcome_suffix =
               if w.failed > 0 || w.rested > 0 then
                 Printf.sprintf " (%s %d · %s %d · %s %d)"
                   (say ~ko:"성공" ~en:"ok") w.ok
                   (say ~ko:"휴식" ~en:"rested") w.rested
                   (say ~ko:"실패" ~en:"failed") w.failed
               else ""
             in
             let header_fg =
               if w.failed > 0 then Theme.status_color theme Theme.Status_critical
               else if w.rested > 0 && w.ok = 0 then
                 Theme.status_color theme Theme.Status_attention
               else theme.text_primary
             in
             push_line ~fg:header_fg ~attrs:Attr.none
               (Printf.sprintf "%s · %d%s%s%s"
                  (say
                     ~ko:(Printf.sprintf "최근 %d시간" hours)
                     ~en:(Printf.sprintf "Last %dh" hours))
                  w.turns (say ~ko:"턴" ~en:" turns") outcome_suffix rate);
             push_line ~fg:theme.text_secondary ~attrs:Attr.none
               (Printf.sprintf "  %s %d · %s %d · %s %d · %s %d · %s %d"
                  (say ~ko:"예약" ~en:"scheduled") w.scheduled
                  (say ~ko:"반응" ~en:"reacted") w.reacted
                  (say ~ko:"채팅" ~en:"chat") w.chat
                  (say ~ko:"스스로" ~en:"own") w.own
                  (say ~ko:"모름" ~en:"unknown") w.unknown))
           Keeper_cadence.window_hours);
    let next_due_text =
      match Observed.to_option model.work.schedules with
      | None -> say ~ko:"예약 목록을 아직 못 읽음" ~en:"schedules not read yet"
      | Some (_rows, next_cursor) -> (
          match
            Keeper_cadence.next_due ~now_unix
              ~more_pages:(Option.is_some next_cursor) keeper_scheds
          with
          | Keeper_cadence.No_schedule -> say ~ko:"없음" ~en:"none"
          | Keeper_cadence.Past_page_read ->
              say ~ko:"읽은 쪽에 없음" ~en:"not on the page read"
          | Keeper_cadence.Due_unknown -> say ~ko:"시각 모름" ~en:"time unknown"
          | Keeper_cadence.Due_in sec ->
              say ~ko:(Format_val.format_duration_s sec ^ " 뒤")
                ~en:("in " ^ Format_val.format_duration_s sec)
          | Keeper_cadence.Late_by sec ->
              say ~ko:(Format_val.format_duration_s sec ^ " 늦음")
                ~en:(Format_val.format_duration_s sec ^ " late"))
    in
    push_line ~fg:theme.text_primary ~attrs:Attr.none
      (Printf.sprintf "%s · %s" (say ~ko:"다음 예약" ~en:"Next due") next_due_text);
    let push_blank () = rows_acc := `Blank :: !rows_acc in
    let total_tasks = List.length keeper_tasks in
    push_blank ();
    push_hairline
      (Printf.sprintf "%s (%d)"
         (Ops_common.say model ~ko:"할당 작업" ~en:"Assigned Tasks")
         total_tasks);
    if keeper_tasks = [] then
      push_line ~fg:theme.text_muted ~attrs:Attr.italic
        (Ops_common.say model ~ko:"할당된 작업이 없습니다" ~en:"No assigned tasks")
    else
      List.iter
        (fun (tk : Wire_work.task) ->
          let g, tok, _ = Ops_common.task_status_badge tk.status in
          let gl =
            match tk.goal_link with
            | Wire_work.Linked gid -> "[" ^ gid ^ "]"
            | Wire_work.Unlinked ->
                Glyph.to_utf8 Glyph.Warning_triangle ^ " "
                ^ Ops_common.say model ~ko:"미연결" ~en:"unlinked"
          in
          push_line ~fg:(Theme.status_color theme tok) ~attrs:Attr.none
            (Printf.sprintf "%s %s %s %s" (Glyph.to_utf8 g) tk.id tk.title gl))
        keeper_tasks;
    let total_scheds = List.length keeper_scheds in
    (* With a page left unread, the count, the empty line and the time order
       speak for the pages read only; an earlier schedule may be on the
       next page. *)
    let schedules_read =
      match Observed.to_option model.work.schedules with
      | None -> `Not_read
      | Some ((_ : Wire_work.schedule_row list), None) -> `Every_page
      | Some ((_ : Wire_work.schedule_row list), Some (_ : string)) -> `Pages_left
    in
    push_blank ();
    push_hairline
      (Printf.sprintf "%s (%d%s)"
         (Ops_common.say model ~ko:"예약 일정" ~en:"Schedules")
         total_scheds
         (match schedules_read with `Pages_left -> "+" | `Not_read | `Every_page -> ""));
    if keeper_scheds = [] then
      push_line ~fg:theme.text_muted ~attrs:Attr.italic
        (match schedules_read with
         | `Not_read -> say ~ko:"예약 목록을 아직 못 읽음" ~en:"Schedules not read yet"
         | `Every_page -> say ~ko:"등록된 일정이 없습니다" ~en:"No scheduled jobs"
         | `Pages_left -> say ~ko:"읽은 쪽에는 일정이 없습니다" ~en:"None on the pages read")
    else (
      (* Today's times read as HH:MM, other days carry their date, as the
         memory timeline writes them. *)
      let instant at =
        Memory_lineage.format_instant ~tz_offset_sec:model.tz_offset_sec
          ~now:now_unix at
      in
      List.iter
        (fun (sc : Wire_work.schedule_row) ->
          let wake_txt, wake_tok =
            Ops_common.wake_disposition_text ~lang:model.lang
              sc.last_disposition
          in
          let summary =
            match sc.payload_summary with Some s -> " · " ^ s | None -> ""
          in
          let next =
            match sc.next_due_at_unix with
            | Some at when at >= now_unix ->
                let left = Format_val.format_duration_s (at -. now_unix) in
                Printf.sprintf "%s (%s)" (instant at)
                  (say ~ko:(left ^ " 뒤") ~en:("in " ^ left))
            | Some at ->
                let late = Format_val.format_duration_s (now_unix -. at) in
                Printf.sprintf "%s (%s)" (instant at)
                  (say ~ko:(late ^ " 늦음") ~en:(late ^ " late"))
            | None -> (
                (* The server names no next wake while a wake is being
                   dispatched, recurring schedules included. *)
                match sc.status with
                | Wire_work.Sched_running -> say ~ko:"실행 중" ~en:"running now"
                | Wire_work.Sched_scheduled | Wire_work.Sched_due
                | Wire_work.Sched_succeeded | Wire_work.Sched_failed
                | Wire_work.Sched_cancelled | Wire_work.Sched_expired ->
                    say ~ko:"다음 시각 없음" ~en:"no next time")
          in
          let last =
            match sc.last_wake_unix with
            | Some at ->
                Printf.sprintf "%s %s %s" (say ~ko:"마지막" ~en:"last")
                  (instant at) wake_txt
            | None -> wake_txt
          in
          push_line ~fg:(Theme.status_color theme wake_tok) ~attrs:Attr.none
            (Printf.sprintf "%s · %s · %s%s" next sc.recurrence_summary last
               summary))
        (Keeper_cadence.by_next_due keeper_scheds);
      match schedules_read with
      | `Pages_left ->
          push_line ~fg:theme.text_muted ~attrs:Attr.italic
            (say ~ko:"다음 쪽은 읽지 않음 · 더 이른 일정이 있을 수 있음"
               ~en:"More pages not read · an earlier schedule may be there")
      | `Not_read | `Every_page -> ());
    let total_posts = List.length keeper_posts in
    push_blank ();
    push_hairline
      (Printf.sprintf "%s (%d)"
         (Ops_common.say model ~ko:"최근 보드 글" ~en:"Recent Board Posts")
         total_posts);
    if keeper_posts = [] then
      push_line ~fg:theme.text_muted ~attrs:Attr.italic
        (Ops_common.say model ~ko:"최근 보드 작성 글 없음"
           ~en:"No recent board posts")
    else
      List.iter
        (fun (p : Wire_knowledge.board_post) ->
          let hearth =
            match p.hearth with Some h -> "#" ^ h | None -> "#all"
          in
          push_line ~fg:theme.text_primary ~attrs:Attr.none
            (Printf.sprintf "%s %s (%s+%d · %dc)" hearth p.title
               (Glyph.to_utf8 Glyph.Delta_up)
               p.score p.comment_count))
        keeper_posts;
    let rows = List.rev !rows_acc in
    let vis_h = Int.max 1 l_content.h in
    let max_skip = Int.max 0 (List.length rows - vis_h) in
    let skip = Int.min max_skip (Int.max 0 model.nav.keeper_detail_scroll_offset) in
    let y = ref l_content.y in
    let bottom = Rect.bottom l_content in
    let body_x = if l_content.w >= 28 then l_content.x + 2 else l_content.x in
    let body_w = Int.max 0 (Rect.right l_content - body_x) in
    List.iter
      (function
        | `Blank ->
            if !y < bottom then incr y
        | `Hairline label ->
            if !y < bottom then begin
              Card.draw_hairline ~pad_x:0 ~bg ~label grid ~rect:l_content ~y:!y
                ~theme;
              incr y
            end
        | `Line (fg, attrs, line) ->
            if !y < bottom then begin
              let st = Style.make ~fg:(Color.of_rgb fg) ~bg ~attrs () in
              ignore
                (Ops_common.put_line ~clip:l_content grid ~x:body_x ~y:!y
                   ~max_w:body_w ~style:st line);
              incr y
            end)
      (Store_scroll.drop skip rows);
    (* Right/Bottom: Candle Balance + Violet Half-Life Decay Gauge + Portrait Ornaments (NO nested Card!) *)
    if not (Rect.is_empty right_rect) then begin
      let r_content = Card.pad_inner ~pad_x right_rect in
      if not (Rect.is_empty r_content) then begin
        let cy = ref r_content.y in
        let cbot = Rect.bottom r_content in
        Card.draw_hairline ~pad_x:0 ~bg
          ~label:
            (Glyph.to_utf8 Glyph.Ai_spark ^ " "
             ^ Ops_common.say model ~ko:"캔들 · 초상화 장신구"
                 ~en:"Candle & Ornaments")
          grid ~rect:r_content ~y:!cy ~theme;
        incr cy;
        (match model.work.candle_ledger with
        | Observed.Value { data = ledger; _ } ->
            let bal_opt =
              List.find_opt
                (fun (b : Wire_work.candle_balance_row) ->
                  String.equal b.keeper name)
                ledger.balances
            in
            let nominal_milli, decayed_str, owned_items =
              match bal_opt with
              | Some b -> (b.balance_milli, b.decayed_milli, b.owned_items)
              | None -> (0, "0", [])
            in
            let decayed_f =
              match float_of_string_opt (String.trim decayed_str) with
              | Some f when Float.is_finite f -> f /. 1000.0
              | Some _ | None -> Float.of_int nominal_milli /. 1000.0
            in
            let nominal_f = Float.of_int nominal_milli /. 1000.0 in
            if !cy < cbot then begin
              Ops_common.draw_kv_row grid ~rect:r_content ~y:!cy ~theme ~bg
                ~label_w:12
                ~key:(Ops_common.say model ~ko:"현재 잔액" ~en:"Balance")
                ~value:
                  (Glyph.to_utf8 Glyph.Ai_spark ^ " "
                   ^ Ops_common.format_milli_string decayed_str)
                ~val_fg:theme.status_ai ~val_attrs:Attr.bold ();
              incr cy
            end;
            let hl_str =
              match ledger.half_life_sec with
              | Some s -> Format_val.format_duration_s s
              | None -> Glyph.to_utf8 Glyph.Missing_absent
            in
            if !cy < cbot then begin
              Ops_common.draw_kv_row grid ~rect:r_content ~y:!cy ~theme ~bg
                ~label_w:12
                ~key:(Ops_common.say model ~ko:"반감기" ~en:"Half-life")
                ~value:hl_str ~val_fg:theme.text_secondary ();
              incr cy
            end;
            if !cy + 2 <= cbot then begin
              let gauge_rect =
                Rect.make ~x:r_content.x ~y:!cy ~w:r_content.w
                  ~h:(Int.min 2 (cbot - !cy))
              in
              let gauge_used, gauge_limit =
                if nominal_f > 0.0 then
                  ( Observed.known ~observed_at:Clock.Mono.zero decayed_f
                  , Observed.known ~observed_at:Clock.Mono.zero
                      (Float.max nominal_f decayed_f) )
                else (Observed.absent, Observed.absent)
              in
              let ratio_spec : Chart.Spec.t =
                {
                  title = Say.make ~ko:"감쇠 유지율" ~en:"Decay Retention";
                  kind =
                    Chart.Spec.Ratio_gauge
                      {
                        used = gauge_used;
                        limit = gauge_limit;
                        unit = Format_val.Candles;
                        gradient = Chart.Gradient.Ai_flow;
                        reset_hint = None;
                      };
                  hotkey_hint = None;
                }
              in
              ignore
                (Chart.draw grid ~rect:gauge_rect ~theme
                   ~caps:Ops_common.default_caps ~lang:model.lang
                   ~show_title:false ratio_spec);
              cy := !cy + gauge_rect.h
            end;
            let reserve_sbox =
              if r_content.h >= 12 then 5
              else if r_content.h >= 8 then 4
              else 3
            in
            let candle_bot = Int.max !cy (cbot - reserve_sbox) in
            if !cy < candle_bot then begin
              ignore
                (Ops_common.put_line ~clip:r_content grid ~x:r_content.x ~y:!cy
                   ~max_w:r_content.w ~style:(Typography.whisper ~bg theme)
                   (Ops_common.say model
                      ~ko:"계약: 초상화 장신구 전용 (도구·모델 구매 불가)"
                      ~en:"Contract: portrait accessories only (no tools/models)"));
              incr cy
            end;
            if !cy < candle_bot then begin
              Card.draw_hairline ~pad_x:0 ~bg
                ~label:
                  (Printf.sprintf "%s (%d)"
                     (Ops_common.say model ~ko:"초상화 장신구"
                        ~en:"Portrait Ornaments")
                     (List.length owned_items))
                grid ~rect:r_content ~y:!cy ~theme;
              incr cy
            end;
            let equipped =
              List.filter_map
                (fun (ev : Wire_work.candle_event) ->
                  match ev.kind with
                  | Wire_work.Candle_equipped { keeper; slot; choice }
                    when String.equal keeper name ->
                      Some (Printf.sprintf "%s: %s" slot choice)
                  | Wire_work.Candle_equipped _
                  | Wire_work.Candle_paid _
                  | Wire_work.Candle_purchased _
                  | Wire_work.Candle_granted _
                  | Wire_work.Candle_gifted _
                  | Wire_work.Candle_gifted_item _
                  | Wire_work.Candle_half_life_set _
                  | Wire_work.Candle_snapshot _
                  | Wire_work.Candle_payout_owed _
                  | Wire_work.Candle_candidates _
                  | Wire_work.Candle_candidates_fenced _
                  | Wire_work.Candle_window_held _
                  | Wire_work.Candle_window_released _
                  | Wire_work.Candle_unattributed _
                  | Wire_work.Candle_payout_failed _ ->
                      None)
                ledger.recent_events
            in
            if owned_items = [] && equipped = [] then begin
              if !cy < candle_bot then begin
                ignore
                  (Ops_common.put_line ~clip:r_content grid ~x:r_content.x
                     ~y:!cy ~max_w:r_content.w
                     ~style:(Typography.whisper ~bg theme)
                     (Ops_common.say model ~ko:"보유 장신구 없음"
                        ~en:"No ornaments owned"));
                incr cy
              end
            end
            else begin
              List.iter
                (fun eq ->
                  if !cy < candle_bot then begin
                    ignore
                      (Ops_common.put_line ~clip:r_content grid ~x:r_content.x
                         ~y:!cy ~max_w:r_content.w
                         ~style:(Typography.status ~bg theme Theme.Status_ok)
                         (Glyph.to_utf8 Glyph.Check_mark ^ " " ^ eq));
                    incr cy
                  end)
                (List.take 2 equipped);
              List.iter
                (fun item ->
                  if !cy < candle_bot then begin
                    ignore
                      (Ops_common.put_line ~clip:r_content grid ~x:r_content.x
                         ~y:!cy ~max_w:r_content.w
                         ~style:(Typography.primary ~bg theme)
                         (Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ item));
                    incr cy
                  end)
                (List.take 3 owned_items)
            end
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            let candle_h = Int.min 2 (Int.max 0 (cbot - !cy)) in
            if candle_h > 0 then begin
              Ops_common.draw_observed_empty grid
                ~rect:
                  (Rect.make ~x:r_content.x ~y:!cy ~w:r_content.w ~h:candle_h)
                ~theme ~lang:model.lang obs
                ~empty_msg:
                  (Say.make ~ko:"캔들 원장 데이터 없음" ~en:"No candle ledger data");
              cy := !cy + candle_h
            end);
        let sbox_h = Int.max 0 (cbot - !cy) in
        if sbox_h >= 2 then
          let sbox_rect =
            Rect.make ~x:r_content.x ~y:!cy ~w:r_content.w ~h:sbox_h
          in
          render_sandbox_summary grid ~rect:sbox_rect ~theme ~model ~name
      end
    end

(* --- Tab 5: Config (Scoped In-TUI Settings via v2.5 Form.draw, ZERO $EDITOR) --- *)

let map_provenance ~keeper = function
  | Wire_config.Prov_default -> Form.Prov_default
  | Wire_config.Prov_global | Wire_config.Prov_project -> Form.Prov_global_toml
  | Wire_config.Prov_keeper -> Form.Prov_keeper_toml keeper
  | Wire_config.Prov_env_override -> Form.Prov_env "ENV"

let map_reload_scope = function
  | Wire_config.Hot_reload -> Form.Hot_reload
  | Wire_config.Next_turn -> Form.Next_turn
  | Wire_config.Restart_required -> Form.Restart_required

let is_secret_schema_field (f : Wire_config.schema_field) =
  f.secret
  ||
  match f.kind with
  | Wire_config.Field_secret -> true
  | Wire_config.Field_bool
  | Wire_config.Field_int _
  | Wire_config.Field_float _
  | Wire_config.Field_string
  | Wire_config.Field_enum _
  | Wire_config.Field_string_list
  | Wire_config.Field_structured ->
      false

let form_value_of_schema_field (f : Wire_config.schema_field) =
  if is_secret_schema_field f then
    match f.value with
    | Wire_config.Val_secret { configured = true; _ } ->
        Form.secret_val ~revealed:false "configured"
    | Wire_config.Val_string s when not (String.equal (String.trim s) "") ->
        Form.secret_val ~revealed:false "configured"
    | Wire_config.Val_secret { configured = false; _ }
    | Wire_config.Val_string _
    | Wire_config.Val_bool _
    | Wire_config.Val_int _
    | Wire_config.Val_float _
    | Wire_config.Val_string_list _
    | Wire_config.Val_structured _
    | Wire_config.Val_null ->
        Form.secret_val ~revealed:false ""
  else
    match f.kind, f.value with
    | Wire_config.Field_bool, Wire_config.Val_bool b -> Form.Bool_val b
    | ( Wire_config.Field_bool
      , ( Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.Bool_val false
    | Wire_config.Field_int _, Wire_config.Val_int n -> Form.int_val n
    | ( Wire_config.Field_int _
      , ( Wire_config.Val_bool _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.int_val_of_raw ""
    | Wire_config.Field_float _, Wire_config.Val_float v -> Form.float_val v
    | ( Wire_config.Field_float _
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.float_val_of_raw ""
    | Wire_config.Field_enum opts, Wire_config.Val_string s ->
        let sel =
          let rec find i = function
            | [] -> 0
            | x :: xs -> if String.equal x s then i else find (i + 1) xs
          in
          find 0 opts
        in
        Form.enum_val ~selected:sel (List.map (fun o -> (o, Say.literal o)) opts)
    | ( Wire_config.Field_enum opts
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.enum_val ~selected:0 (List.map (fun o -> (o, Say.literal o)) opts)
    | ( Wire_config.Field_secret
      , ( Wire_config.Val_bool _
        | Wire_config.Val_int _
        | Wire_config.Val_float _
        | Wire_config.Val_string _
        | Wire_config.Val_string_list _
        | Wire_config.Val_structured _
        | Wire_config.Val_secret _
        | Wire_config.Val_null ) ) ->
        Form.secret_val ~revealed:false ""
    | Wire_config.Field_string_list, Wire_config.Val_string_list xs ->
        Form.Text_val (String.concat ", " xs)
    | Wire_config.Field_structured, Wire_config.Val_structured j ->
        let summary =
          match j with
          | `Assoc kvs -> Printf.sprintf "{%d keys}" (List.length kvs)
          | `List xs -> Printf.sprintf "[%d items]" (List.length xs)
          | `String s -> s
          | `Int n -> Int.to_string n
          | `Float v -> Printf.sprintf "%g" v
          | `Bool b -> if b then "true" else "false"
          | `Null -> "(null)"
          | `Intlit s -> s
        in
        Form.Text_val summary
    | ( Wire_config.Field_string
      | Wire_config.Field_string_list
      | Wire_config.Field_structured ),
      Wire_config.Val_string s ->
        Form.Text_val s
    | ( Wire_config.Field_string
      | Wire_config.Field_string_list
      | Wire_config.Field_structured ),
      ( Wire_config.Val_bool _
      | Wire_config.Val_int _
      | Wire_config.Val_float _
      | Wire_config.Val_string_list _
      | Wire_config.Val_structured _
      | Wire_config.Val_secret _
      | Wire_config.Val_null ) ->
        Form.Text_val ""

let form_value_of_patch_op (f : Wire_config.schema_field) op =
  if is_secret_schema_field f then
    match op with
    | Wire_config.Set_scalar { value; _ } ->
        Form.secret_val ~revealed:false value
    | Wire_config.Set_bool _
    | Wire_config.Set_int _
    | Wire_config.Set_float _
    | Wire_config.Set_string_array _
    | Wire_config.Remove_key _ ->
        Form.secret_val ~revealed:false ""
  else
    match op with
    | Wire_config.Set_bool { value; _ } -> Form.Bool_val value
    | Wire_config.Set_int { value; _ } -> Form.int_val value
    | Wire_config.Set_float { value; _ } -> Form.float_val value
    | Wire_config.Set_scalar { value; _ } -> (
        match f.kind with
        | Wire_config.Field_enum opts ->
            let sel =
              let rec find i = function
                | [] -> 0
                | x :: xs -> if String.equal x value then i else find (i + 1) xs
              in
              find 0 opts
            in
            Form.enum_val ~selected:sel
              (List.map (fun o -> (o, Say.literal o)) opts)
        | Wire_config.Field_secret -> Form.secret_val ~revealed:false value
        | Wire_config.Field_bool
        | Wire_config.Field_int _
        | Wire_config.Field_float _
        | Wire_config.Field_string
        | Wire_config.Field_string_list
        | Wire_config.Field_structured ->
            Form.Text_val value)
    | Wire_config.Set_string_array { values; _ } ->
        Form.Text_val (String.concat ", " values)
    | Wire_config.Remove_key _ -> Form.Text_val "(removed)"

let parse_hunk_header line =
  let len = String.length line in
  if len < 4 || not (String.equal (String.sub line 0 3) "@@ ") then None
  else
    let parse_num_after ch =
      match String.index_opt line ch with
      | None -> None
      | Some idx ->
          let rec scan j =
            if j < len && line.[j] >= '0' && line.[j] <= '9' then scan (j + 1)
            else j
          in
          let stop = scan (idx + 1) in
          if stop > idx + 1 then
            int_of_string_opt (String.sub line (idx + 1) (stop - idx - 1))
          else None
    in
    match parse_num_after '-', parse_num_after '+' with
    | Some o, Some n -> Some (o, n)
    | _ -> None

let numbered_rows_of_hunk_lines ~old_start ~new_start lines =
  let rec loop o n acc = function
    | [] -> List.rev acc
    | ln :: rest ->
        let len = String.length ln in
        if
          (len >= 4 && String.equal (String.sub ln 0 4) "--- ")
          || (len >= 4 && String.equal (String.sub ln 0 4) "+++ ")
        then loop o n acc rest
        else if len >= 3 && String.equal (String.sub ln 0 3) "@@ " then
          match parse_hunk_header ln with
          | Some (o', n') -> loop o' n' acc rest
          | None -> loop o n acc rest
        else if len > 0 && Char.equal ln.[0] '+' then
          let body = String.sub ln 1 (len - 1) in
          let row =
            { Diff.nrow = Diff.Added body; old_line = None; new_line = Some n }
          in
          loop o (n + 1) (row :: acc) rest
        else if len > 0 && Char.equal ln.[0] '-' then
          let body = String.sub ln 1 (len - 1) in
          let row =
            {
              Diff.nrow = Diff.Removed body;
              old_line = Some o;
              new_line = None;
            }
          in
          loop (o + 1) n (row :: acc) rest
        else
          let body =
            if len > 0 && Char.equal ln.[0] ' ' then String.sub ln 1 (len - 1)
            else ln
          in
          let row =
            {
              Diff.nrow = Diff.Context body;
              old_line = Some o;
              new_line = Some n;
            }
          in
          loop (o + 1) (n + 1) (row :: acc) rest
  in
  loop old_start new_start [] lines

let numbered_of_patch_response (resp : Wire_config.patch_response) =
  if resp.diff_hunks <> [] then
    List.concat_map
      (fun (h : Wire_config.diff_hunk) ->
        numbered_rows_of_hunk_lines ~old_start:h.old_start
          ~new_start:h.new_start h.lines)
      resp.diff_hunks
  else
    let raw_lines =
      String.split_on_char '\n' resp.unified_diff
      |> List.filter (fun ln -> not (String.equal ln ""))
    in
    numbered_rows_of_hunk_lines ~old_start:1 ~new_start:1 raw_lines

let build_keeper_form_state ~(model : Model.t) ~name ~target_matches
    ~suppress_local_diff =
  let cfg = model.config in
  let schema_loaded_for_target =
    match Observed.to_option cfg.schema with
    | Some schema ->
        target_matches
        && Config_store.equal_config_target schema.target
             (Wire_config.Target_keeper name)
    | None -> false
  in
  let schema_fields =
    if schema_loaded_for_target then
      Config_store.keeper_visible_fields ~lang:model.lang cfg
    else []
  in
  let fields =
    if schema_loaded_for_target then
      List.map
        (fun (f : Wire_config.schema_field) ->
          let is_sec = is_secret_schema_field f in
          let initial = form_value_of_schema_field f in
          let staged_val =
            match Config_store.String_map.find_opt f.full_key cfg.dirty_fields with
            | Some op -> form_value_of_patch_op f op
            | None -> initial
          in
          let current_val =
            match cfg.editing_field_key with
            | Some ek when (not is_sec) && String.equal ek f.full_key ->
                Form.Text_val (cfg.editing_buffer ^ "_")
            | Some _ | None -> staged_val
          in
          let help =
            let env_help =
              if is_sec then
                match f.value with
                | Wire_config.Val_secret
                    { source = Wire_config.Secret_env env_k; _ } ->
                    Some
                      (Say.make
                         ~ko:("환경변수에서 주입됨: " ^ env_k)
                         ~en:("Injected from env: " ^ env_k))
                | Wire_config.Val_secret
                    {
                      source =
                        Wire_config.Secret_inline_redacted
                        | Wire_config.Secret_unset;
                      _;
                    }
                | Wire_config.Val_bool _
                | Wire_config.Val_int _
                | Wire_config.Val_float _
                | Wire_config.Val_string _
                | Wire_config.Val_string_list _
                | Wire_config.Val_structured _
                | Wire_config.Val_null ->
                    None
              else None
            in
            match env_help with
            | Some _ as h -> h
            | None -> Option.map Say.literal f.description
          in
          let effective_initial =
            if suppress_local_diff then current_val else initial
          in
          let leaf_lbl = Config_store.field_label ~lang:model.lang f in
          let base =
            Form.make_field ~key:f.full_key ~label:(Say.literal leaf_lbl) ?help
              ~provenance:(map_provenance ~keeper:name f.provenance)
              ~reload_scope:(map_reload_scope f.reload_scope)
              ~read_only:((not f.writable) || is_sec)
              effective_initial
          in
          { base with value = current_val })
        schema_fields
    else
      (* Until the schema of this Keeper is read there is nothing to fill a
         form with. The tab then draws the state of that read, so a read that
         failed is said instead of a form made up from the roster. *)
      []
  in
  (* Single-SSOT filtering already applied by Config_store.keeper_visible_fields:
     pass filter = "" to Form.create so no duplicate Form.filter pass occurs. *)
  let st0 = { (Form.create fields) with filter = "" } in
  let len = Array.length st0.fields in
  let focused =
    if len = 0 then 0
    else if target_matches then
      Store_scroll.clamp_index len cfg.selected_field_index
    else 0
  in
  ( {
      st0 with
      focused;
      editing = target_matches && Option.is_some cfg.editing_field_key;
    }
  , schema_loaded_for_target )

let render_config_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let hdr_rect, rest = Rect.split_v rect ~top_h:1 in
    let target_matches =
      Config_store.equal_config_target model.config.target
        (Wire_config.Target_keeper name)
    in
    let dirty_n =
      if target_matches then Config_store.dirty_count model.config else 0
    in
    let diff_hint =
      if dirty_n > 0 then
        Ops_common.say model ~ko:" · [d] Diff" ~en:" · [d] Diff"
      else ""
    in
    let config_focused = Model.is_keeper_config_active model in
    let hdr_str =
      if config_focused then
        Printf.sprintf "%s %s %s %s %d %s%s"
          (Ops_common.say model ~ko:"키퍼 설정" ~en:"Keeper Settings")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
          (Glyph.to_utf8 Glyph.Separator_dot)
          dirty_n
          (Ops_common.say model
             ~ko:"건 변경 대기 · [↑↓] 필드 · [←→] 값 변경 · [Enter] 편집 · [Ctrl+S] 저장 · [ / ] 탭"
             ~en:"staged · [↑↓] Field · [←→] Cycle · [Enter] Edit · [Ctrl+S] Save · [ / ] Tabs")
          diff_hint
      else
        Printf.sprintf "%s %s %s %s %d %s"
          (Ops_common.say model ~ko:"키퍼 설정" ~en:"Keeper Settings")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
          (Glyph.to_utf8 Glyph.Separator_dot)
          dirty_n
          (Ops_common.say model
             ~ko:"건 변경 대기 · [Tab] 설정 편집 포커스"
             ~en:"staged · [Tab] Focus settings editor")
    in
    let hdr_st =
      if dirty_n > 0 then Typography.status ~bg ~bold:true theme Theme.Status_attention
      else Typography.structure ~bg ~bold:true theme
    in
    ignore
      (Ops_common.put_line ~clip:hdr_rect grid ~x:(hdr_rect.x + pad_x)
         ~y:hdr_rect.y
         ~max_w:(Int.max 0 (hdr_rect.w - (2 * pad_x)))
         ~style:hdr_st hdr_str);
    let server_diff_opt =
      if not target_matches then None
      else
        match model.config.dry_run_preview with
        | Config_store.Dry_run_ready resp
          when (String.equal resp.target ("keeper:" ^ name)
                || String.equal resp.target name)
               && (resp.diff_hunks <> []
                   || not (String.equal (String.trim resp.unified_diff) "")) ->
            Some resp
        | Config_store.Dry_run_ready _
        | Config_store.Dry_run_idle
        | Config_store.Dry_run_loading
        | Config_store.Dry_run_failed _ ->
            None
    in
    let diff_h =
      match server_diff_opt with
      | Some _ when rest.h >= 10 -> Int.min 7 (rest.h / 3)
      | Some _ | None -> 0
    in
    let form_rect, diff_rect =
      Rect.split_v rest ~top_h:(Int.max 0 (rest.h - diff_h))
    in
    let form_st, schema_loaded_for_target =
      build_keeper_form_state ~model ~name ~target_matches
        ~suppress_local_diff:(diff_h >= 2)
    in
    let section_header : Form.section_header =
      {
        title =
          Say.make
            ~ko:(Printf.sprintf "%s 키퍼 프로필" name)
            ~en:(Printf.sprintf "%s Keeper Profile" name);
        canonical_prefix = Some (Printf.sprintf "keepers/%s.toml" name);
        provenance = Form.Prov_keeper_toml name;
        reload_scope = Form.Hot_reload;
      }
    in
    if Array.length form_st.fields = 0 then begin
      if
        schema_loaded_for_target
        && not (String.equal (String.trim model.config.search_query) "")
      then begin
        let content = Card.pad_inner ~pad_x form_rect in
        if not (Rect.is_empty content) then
          ignore
            (Ops_common.put_line ~clip:content grid ~x:content.x ~y:content.y
               ~max_w:content.w ~style:(Typography.whisper ~bg theme)
               (Ops_common.say model
                  ~ko:
                    (Printf.sprintf "검색어 \"%s\"에 일치하는 설정이 없습니다 ([Esc] 초기화)"
                       model.config.search_query)
                  ~en:
                    (Printf.sprintf "No settings match \"%s\" ([Esc] Clear)"
                       model.config.search_query)))
      end
      else
        Ops_common.draw_observed_empty grid ~rect:form_rect ~theme
          ~lang:model.lang model.config.schema
          ~empty_msg:
            (Say.make ~ko:"키퍼 설정 스키마를 불러오는 중"
               ~en:"Loading keeper configuration schema")
    end
    else
      ignore
        (Form.draw grid ~rect:form_rect ~theme ~lang:model.lang ~pad_x
           ~section_header ~show_row_badges:false ~show_help_footer:false
           ~focused:
             (Model.is_keeper_config_active model && Model.body_has_focus model)
           form_st);
    match server_diff_opt with
    | Some resp when diff_h >= 2 ->
        let diff_c = Card.pad_inner ~pad_x diff_rect in
        Card.draw_hairline ~pad_x:0 ~bg
          ~label:
            (Ops_common.say model ~ko:"드라이런 TOML Diff 미리보기"
               ~en:"Dry-Run TOML Diff Preview")
          grid ~rect:diff_c ~y:diff_c.y ~theme;
        let numbered = numbered_of_patch_response resp in
        let body =
          Rect.make ~x:diff_c.x ~y:(diff_c.y + 1) ~w:diff_c.w
            ~h:(Int.max 0 (diff_c.h - 1))
        in
        ignore
          (Diff.draw grid ~rect:body ~theme ~language:Code_lexer.Toml
             ~scroll:model.config.dry_run_scroll_offset numbered)
    | Some _ | None -> ()

(* --- Embedded Live Keeper Preview Header + 4-Metric Telemetry Strip --- *)

let keeper_turns_24h_opt ~(model : Model.t) ~name =
  Fleet_store.keeper_turns_24h ~now_unix:model.freshness.last_wall_unix
    ~keeper:name model.fleet

let draw_compact_preview_bar grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name (k : Wire_fleet.keeper_summary) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    Cell_grid.fill_rect ~clip:rect grid ~rect
      ~style:(Typography.primary ~bg theme) ();
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let rt_lbl = Ops_common.human_runtime_label ~model k in
      let ctx_display = Observed.map Fleet_store.context_display k.context in
      let pct_s =
        match ctx_display with
        | Observed.Value
            { data = Fleet_store.Context_fill { ratio; estimated }; _ } ->
            Fleet_store.context_fill_label ~estimated ratio
        | Observed.Value { data = Fleet_store.Context_tokens_only tokens; _ } ->
            Format_val.format_value Format_val.Tokens (Float.of_int tokens)
        | Observed.Value { data = Fleet_store.Context_unavailable _; _ }
        | Observed.Loading _ | Observed.Absent | Observed.Unreported
        | Observed.Failed _ ->
            Glyph.to_utf8 Glyph.Missing_absent
      in
      let turns_label, turns_s =
        match keeper_turns_24h_opt ~model ~name with
        | Some n24 ->
            ( Ops_common.say model ~ko:"24h 턴" ~en:"24h Turns"
            , Format_val.format_value Format_val.Count (Float.of_int n24) )
        | None ->
            ( Ops_common.say model ~ko:"누적 턴" ~en:"Total turns"
            , Format_val.format_observed Format_val.Count
                (Observed.map Float.of_int k.total_turns)
                ~lang:model.lang )
      in
      let cost_s =
        Format_val.format_observed Format_val.Usd
          (Runtime_store.keeper_cost_usd ~keeper:name model.runtime)
          ~lang:model.lang
      in
      let candle_s =
        match Ops_common.keeper_candle_milli ~model name with
        | Some (_, dec_s) ->
            Glyph.to_utf8 Glyph.Ai_spark ^ " "
            ^ Ops_common.format_milli_string dec_s
        | None ->
            Glyph.to_utf8 Glyph.Ai_spark ^ " "
            ^ Glyph.to_utf8 Glyph.Missing_absent
      in
      let sep = Typography.sep_dot in
      let sep_w = Grapheme.display_width sep in
      let metrics_left =
        Printf.sprintf "Ctx %s%s%s %s%s%s" pct_s sep turns_label turns_s sep
          cost_s
      in
      let metrics_w =
        Grapheme.display_width metrics_left
        + sep_w
        + Grapheme.display_width candle_s
      in
      let rt_budget = content.w - metrics_w - sep_w in
      let cx = ref content.x in
      if rt_budget >= 4 && String.length rt_lbl > 0 then begin
        let adv =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:rt_budget ~style:(Typography.structure ~bg theme) rt_lbl
        in
        cx := !cx + adv;
        let adv_sep =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:(Int.max 0 (Rect.right content - !cx))
            ~style:(Typography.whisper ~bg ~italic:false theme)
            sep
        in
        cx := !cx + adv_sep
      end;
      let adv_m =
        Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
          ~max_w:(Int.max 0 (Rect.right content - !cx))
          ~style:(Typography.anchor ~bg theme)
          metrics_left
      in
      cx := !cx + adv_m;
      if !cx < Rect.right content then begin
        let adv_sep =
          Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
            ~max_w:(Int.max 0 (Rect.right content - !cx))
            ~style:(Typography.whisper ~bg ~italic:false theme)
            sep
        in
        cx := !cx + adv_sep
      end;
      if !cx < Rect.right content then
        ignore
          (Ops_common.put_line ~clip:content grid ~x:!cx ~y:content.y
             ~max_w:(Int.max 0 (Rect.right content - !cx))
             ~style:(Typography.ai ~bg ~bold:true theme)
             candle_s)
    end

let draw_embedded_preview_header grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name (k : Wire_fleet.keeper_summary) =
  let bg = Color.of_rgb theme.surface_1 in
  let pad_x = Ops_common.pad_x_for ~model rect in
  let sb_lbl, _ = Ops_common.keeper_sandbox_label ~model name in
  let rt_lbl = Ops_common.human_runtime_label ~model k in
  let turn_lbl = Ops_common.keeper_turn_summary ~model k in
  let age_s =
    match k.last_turn_at_unix with
    | Some ts ->
        Typography.sep_dot
        ^ Ops_common.format_age ~now_unix:model.freshness.last_wall_unix ts
            ~lang:model.lang
    | None -> ""
  in
  (* 1. 2-row surface_2 Hero Band *)
  Card.draw_section_band ~pad_x grid
    ~rect:(Rect.make ~x:rect.x ~y:rect.y ~w:rect.w ~h:2)
    ~theme ~left_title:name
    ~right_meta:(Printf.sprintf "%s · %s" k.company sb_lbl)
    ~subtitle:(Printf.sprintf "%s · %s%s" rt_lbl turn_lbl age_s)
    ();
  (* 2. 4 Compact Live Gauges / Metrics separated by Card.draw_v_hairline *)
  let kpi_rect =
    Card.pad_inner ~pad_x
      (Rect.make ~x:rect.x ~y:(rect.y + 2) ~w:rect.w ~h:2)
  in
  if not (Rect.is_empty kpi_rect) then begin
    let kpi_gap = if kpi_rect.w >= 72 then 3 else 2 in
    let cols =
      Layout.split_h ~gap:kpi_gap kpi_rect
        [ Layout.Flex 1; Layout.Flex 1; Layout.Flex 1; Layout.Flex 1 ]
    in
    let ctx_display = Observed.map Fleet_store.context_display k.context in
    let turns_label, turns_short, turns_s =
      match keeper_turns_24h_opt ~model ~name with
      | Some n24 ->
          ( Ops_common.say model ~ko:"24h 턴" ~en:"24h Turns"
          , Ops_common.say model ~ko:"24h" ~en:"24h"
          , Format_val.format_value Format_val.Count (Float.of_int n24) )
      | None ->
          ( Ops_common.say model ~ko:"누적 턴" ~en:"Total turns"
          , Ops_common.say model ~ko:"누적" ~en:"Tot"
          , Format_val.format_observed Format_val.Count
              (Observed.map Float.of_int k.total_turns)
              ~lang:model.lang )
    in
    let cost_s =
      Format_val.format_observed Format_val.Usd
        (Runtime_store.keeper_cost_usd ~keeper:name model.runtime)
        ~lang:model.lang
    in
    let cost_label =
      match Runtime_store.keeper_costs_window_label model.runtime with
      | Some w -> Ops_common.say model ~ko:(w ^ " 비용") ~en:(w ^ " Cost")
      | None -> Ops_common.say model ~ko:"비용" ~en:"Cost"
    in
    let candle_s =
      match Ops_common.keeper_candle_milli ~model name with
      | Some (_, dec_s) ->
          Glyph.to_utf8 Glyph.Ai_spark ^ " "
          ^ Ops_common.format_milli_string dec_s
      | None ->
          Glyph.to_utf8 Glyph.Ai_spark ^ " " ^ Glyph.to_utf8 Glyph.Missing_absent
    in
    List.iteri
      (fun idx (cr : Rect.t) ->
        if
          idx > 0 && not (Rect.is_empty cr) && cr.x - 2 >= kpi_rect.x
          && cr.x - 2 < Rect.right kpi_rect
        then
          Card.draw_v_hairline ~bg grid ~x:(cr.x - 2) ~y:cr.y ~h:cr.h ~theme;
        if not (Rect.is_empty cr) then
          match idx with
          | 0 ->
              (* Context % gauge: a measured fill, the server's estimate
                 marked with "~", or the reason the server has no fill. *)
              let pct_s =
                match ctx_display with
                | Observed.Value
                    { data = Fleet_store.Context_fill { ratio; estimated }; _ }
                  ->
                    Fleet_store.context_fill_label ~estimated ratio
                | Observed.Value
                    { data = Fleet_store.Context_tokens_only tokens; _ } ->
                    Format_val.format_value Format_val.Tokens
                      (Float.of_int tokens)
                | Observed.Value
                    { data = Fleet_store.Context_unavailable _; _ }
                | Observed.Loading _ | Observed.Absent | Observed.Unreported
                | Observed.Failed _ ->
                    Glyph.to_utf8 Glyph.Missing_absent
              in
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:(Ops_common.say model ~ko:"컨텍스트" ~en:"Ctx")
                ~short_label:"Ctx" ~value:pct_s
                ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then begin
                let whisper line =
                  ignore
                    (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~max_w:cr.w ~style:(Typography.whisper ~bg theme) line)
                in
                match ctx_display with
                | Observed.Value
                    { data = Fleet_store.Context_fill { ratio; estimated = _ }; _ }
                  ->
                    ignore
                      (Chart.draw_ratio_bar_run ~clip:cr grid ~x:cr.x
                         ~y:(cr.y + 1) ~width:(Int.min 12 cr.w) ~theme ~bg
                         ~unicode:true
                         ~gradient:
                           (if ratio >= 0.80 then Chart.Gradient.Thermal
                            else Chart.Gradient.Cool_flow)
                         ~ratio)
                | Observed.Value
                    { data = Fleet_store.Context_tokens_only _; _ } ->
                    whisper
                      (Ops_common.say model ~ko:"창 크기 미보고"
                         ~en:"window unreported")
                | Observed.Value
                    { data = Fleet_store.Context_unavailable reason; _ } ->
                    whisper
                      (Say.resolve model.lang
                         (Fleet_store.context_unavailable_label reason))
                | Observed.Loading _ -> whisper (Glyph.to_utf8 Glyph.Ellipsis)
                | Observed.Absent -> whisper (Glyph.to_utf8 Glyph.Missing_absent)
                | Observed.Unreported ->
                    whisper (Ops_common.say model ~ko:"미보고" ~en:"unreported")
                | Observed.Failed _ ->
                    whisper (Ops_common.say model ~ko:"조회 실패" ~en:"fetch failed")
              end
          | 1 ->
              (* Honest 24h Turns (from 24h sparkline) or explicit Total turns *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:turns_label ~short_label:turns_short
                ~value:turns_s ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then
                let samples =
                  Ops_common.samples_of_floats
                    (Fleet_store.sparkline_24h
                       ~now_unix:model.freshness.last_wall_unix ~keeper:name
                       model.fleet)
                in
                if Array.length samples > 0 then
                  ignore
                    (Chart.draw_sparkline_run ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~width:(Int.min 12 cr.w) ~theme ~bg ~unicode:true
                       ~gradient:Chart.Gradient.Cool_flow samples)
                else
                  ignore
                    (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                       ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                       (Ops_common.say model ~ko:"누적 합계" ~en:"lifetime total"))
          | 2 ->
              (* Cost and tokens over the keeper-costs window *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:cost_label ~short_label:(Ops_common.say model ~ko:"비용" ~en:"$")
                ~value:cost_s ~val_style:(Typography.anchor ~bg theme);
              if cr.h >= 2 then
                let tok_s =
                  Format_val.format_observed Format_val.Tokens
                    (Observed.map Float.of_int
                       (Runtime_store.keeper_tokens ~keeper:name model.runtime))
                    ~lang:model.lang
                in
                ignore
                  (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                     ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                     tok_s)
          | _ ->
              (* Candle balance in Violet *)
              Ops_common.draw_kpi_line grid ~rect:cr ~y:cr.y ~theme ~bg
                ~label:(Ops_common.say model ~ko:"캔들" ~en:"Candle")
                ~short_label:"" ~value:candle_s
                ~val_style:(Typography.ai ~bg ~bold:true theme);
              if cr.h >= 2 then
                ignore
                  (Ops_common.put_line ~clip:cr grid ~x:cr.x ~y:(cr.y + 1)
                     ~max_w:cr.w ~style:(Typography.whisper ~bg theme)
                     (Say.resolve model.lang
                        (Ops_common.activation_label k.activation_mode))))
      cols
  end;
  Card.draw_hairline ~pad_x ~bg grid ~rect ~y:(rect.y + 4) ~theme

let render_logs_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      let lines = Update_nav.keeper_logs_lines ~width:content.w ~name ks in
      let max_skip = Int.max 0 (List.length lines - content.h) in
      let skip = Int.min max_skip (Int.max 0 ks.logs_scroll_offset) in
      let y = ref content.y and bot = Rect.bottom content in
      List.iter
        (fun (ln : Update_nav.styled_line) ->
          if !y < bot then begin
            (match ln.tone with
            | Update_nav.Line_section ->
                Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                  ~y:!y ~theme
            | Update_nav.Line_accent ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme
                          Theme.Status_active)
                     ln.text)
            | Update_nav.Line_error ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_critical)
                     ln.text)
            | Update_nav.Line_warn ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_attention)
                     ln.text)
            | Update_nav.Line_ok ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_ok)
                     ln.text)
            | Update_nav.Line_selected ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.anchor ~bg theme)
                     ln.text)
            | Update_nav.Line_plain ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.structure ~bg theme)
                     ln.text));
            incr y
          end)
        (Store_scroll.drop skip lines)
    end

let render_identity_tab grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if not (Rect.is_empty content) then begin
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      let lines =
        Update_nav.keeper_identity_lines ~width:content.w ~name model
      in
      let max_skip = Int.max 0 (List.length lines - content.h) in
      let skip = Int.min max_skip (Int.max 0 ks.identity_scroll_offset) in
      let y = ref content.y and bot = Rect.bottom content in
      List.iter
        (fun (ln : Update_nav.styled_line) ->
          if !y < bot then begin
            (match ln.tone with
            | Update_nav.Line_selected ->
                let row_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
                let row_bg = Color.of_rgb theme.selection_bg in
                Cell_grid.fill_rect ~clip:content grid ~rect:row_rect
                  ~style:
                    (Style.make ~fg:(Color.of_rgb theme.text_primary) ~bg:row_bg
                       ())
                  ();
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.anchor ~bg:row_bg theme)
                     ln.text)
            | Update_nav.Line_section ->
                Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                  ~y:!y ~theme
            | Update_nav.Line_accent ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme
                          Theme.Status_active)
                     ln.text)
            | Update_nav.Line_error ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_critical)
                     ln.text)
            | Update_nav.Line_warn ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:(Typography.status ~bg theme Theme.Status_attention)
                     ln.text)
            | Update_nav.Line_ok ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w
                     ~style:
                       (Typography.status ~bg ~bold:true theme Theme.Status_ok)
                     ln.text)
            | Update_nav.Line_plain ->
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                     ~max_w:content.w ~style:(Typography.structure ~bg theme)
                     ln.text));
            incr y
          end)
        (Store_scroll.drop skip lines)
    end

let render_runtime_trace_section grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let content = Card.pad_inner ~pad_x rect in
    if Rect.is_empty content then ()
    else
      let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
      match Infra_store.runtime_trace_for ~keeper:name model.infra with
      | None ->
          Ops_common.draw_observed_empty grid ~rect:content ~theme
            ~lang:model.lang model.infra.runtime_trace
            ~empty_msg:
              (Say.make ~ko:"런타임 트레이스 데이터 없음"
                 ~en:"No runtime trace recorded")
      | Some tr ->
          let y = ref content.y and bot = Rect.bottom content in
          if !y < bot then begin
            ignore
              (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(Typography.accent ~bg ~bold:true theme)
                 (Printf.sprintf "Keeper: @%s · Trace: %s · Health: %s" tr.keeper
                    tr.trace_id tr.health));
            incr y
          end;
          if !y < bot then begin
            let turn_s =
              match tr.turn_id with Some t -> Printf.sprintf "#%d" t | None -> "-"
            in
            let stale_s =
              match tr.stale_reason with Some sr -> " · stale: " ^ sr | None -> ""
            in
            ignore
              (Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(Typography.structure ~bg theme)
                 (Printf.sprintf "Turn: %s · Manifest: %d · Receipts: %d%s"
                    turn_s tr.manifest_returned_rows tr.receipt_returned_rows
                    stale_s));
            incr y
          end;
          if !y < bot then begin
            Card.draw_hairline ~pad_x:0 ~bg
              ~label:
                (Ops_common.say model ~ko:"트레이스 원문 (Json_tree)"
                   ~en:"Runtime Trace Payload")
              grid ~rect:content ~y:!y ~theme;
            incr y
          end;
          let tree_h = Int.max 0 (bot - !y) in
          if tree_h > 0 then begin
            let tree_rect =
              Rect.make ~x:content.x ~y:!y ~w:content.w ~h:tree_h
            in
            let lines =
              Json_tree.flatten ~max_depth:4 ~redact_secrets:true tr.raw
            in
            ignore
              (Json_tree.draw grid ~rect:tree_rect ~theme
                 ~scroll:ks.runtime_trace_scroll_offset lines)
          end

let render_trace_tab grid ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t)
    ~name =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let pad_x = Ops_common.pad_x_for ~model rect in
    let ks = Keeper_context_store.get_keeper ~keeper:name model.keeper_context in
    let y = ref rect.y and bot = Rect.bottom rect in
    if rect.h >= 2 && !y < bot then begin
      let hint =
        Ops_common.say model ~ko:"[t / { }] 섹션" ~en:"[t / { }] Section"
      in
      let hw = Grapheme.display_width hint in
      let pill_w =
        if rect.w > hw + 18 then Int.max 8 (rect.w - hw - pad_x - 2)
        else rect.w
      in
      let pill_r = Rect.make ~x:rect.x ~y:!y ~w:pill_w ~h:1 in
      let pills =
        List.map
          (fun sec ->
            ( Say.resolve model.lang (Keeper_context_store.trace_section_label sec)
            , Keeper_context_store.equal_trace_section sec ks.trace_section
            , None ))
          Keeper_context_store.all_trace_sections
      in
      ignore (Ops_common.draw_pills grid ~rect:pill_r ~theme ~bg pills);
      if rect.w > hw + 18 then
        ignore
          (Ops_common.put_line ~clip:rect grid
             ~x:(Rect.right rect - pad_x - hw)
             ~y:!y ~max_w:hw ~style:(Typography.whisper ~bg theme) hint);
      incr y
    end;
    if rect.h >= 6 && !y < bot then begin
      Card.draw_hairline ~pad_x ~bg grid ~rect ~y:!y ~theme;
      incr y
    end;
    let body_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:(Int.max 0 (bot - !y)) in
    if not (Rect.is_empty body_r) then
      match ks.trace_section with
      | Keeper_context_store.Trace_context ->
          Keeper_context_view.draw_context_tab grid ~rect:body_r ~theme ~model
            ~name
      | Keeper_context_store.Trace_tool_calls ->
          Keeper_context_view.draw_tool_calls_tab grid ~rect:body_r ~theme
            ~model ~name
      | Keeper_context_store.Trace_metrics_logs ->
          render_logs_tab grid ~rect:body_r ~theme ~model ~name
      | Keeper_context_store.Trace_runtime ->
          render_runtime_trace_section grid ~rect:body_r ~theme ~model ~name

(* --- Unified 6-Tab Keeper Detail Entrypoint --- *)

let render_tabs_body ?history_rows ~embedded ~name ~tab ~(model : Model.t) ~cache
    ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    match Rbac_policy.decide_keeper_tab model.auth_session tab with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache ~rect
          ~theme ~model ~title:(Nav.keeper_tab_label tab) ~reason
    | Rbac.Allowed ->
    let turn_state = Chat_transcript.fresh_turn_state ~model ~keeper:name in
    let keeper_opt =
      Fleet_store.find_keeper ~name model.fleet
      |> Option.map (fun (keeper : Wire_fleet.keeper_summary) ->
           match turn_state with
           | Some (Wire_fleet.Turn_active turn) -> { keeper with active_turn = Some turn }
           | Some Wire_fleet.Turn_idle ->
               let health =
                 match keeper.health with
                 | Wire_fleet.Keeper_working -> Wire_fleet.Keeper_idle
                 | ( Wire_fleet.Keeper_healthy | Wire_fleet.Keeper_idle | Wire_fleet.Keeper_degraded
                   | Wire_fleet.Keeper_recovering | Wire_fleet.Keeper_failing | Wire_fleet.Keeper_paused
                   | Wire_fleet.Keeper_offline | Wire_fleet.Keeper_booting ) as health -> health
               in
               { keeper with active_turn = None; health }
           | Some (Wire_fleet.Turn_unavailable _) | None -> keeper)
    in
    let chat_activity, header_activity =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        Chat_transcript.live_chat_phase_badges ~model ~keeper:name
      else None, None
    in
    let has_attn = Ops_common.keeper_has_attention model.attention name in
    let badge_opt =
      let badge =
        if has_attn then Some Ops_common.keeper_attention_badge
        else match keeper_opt with
          | None ->
              (match header_activity, turn_state with
               | None, Some Wire_fleet.Turn_idle -> Some Ops_common.keeper_idle_badge
               | None, (Some (Wire_fleet.Turn_active _ | Wire_fleet.Turn_unavailable _) | None)
               | Some _, _ -> header_activity)
          | Some keeper ->
              let status = Ops_common.keeper_live_status ~has_attention:false keeper in
              match keeper.health with
              | Wire_fleet.Keeper_working | Wire_fleet.Keeper_healthy | Wire_fleet.Keeper_idle ->
                  Some (Option.value header_activity ~default:status)
              | Wire_fleet.Keeper_degraded | Wire_fleet.Keeper_recovering | Wire_fleet.Keeper_failing
              | Wire_fleet.Keeper_paused | Wire_fleet.Keeper_offline | Wire_fleet.Keeper_booting ->
                  Some status
      in
      Option.map
        (fun (g, tok, lbl) ->
          { Card.glyph = Some g; text = Say.resolve model.lang lbl; tone = Some tok })
        badge
    in
    let tools_mode_pill =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        match Chat_transcript.tools_mode model with
        | Slash.Tools_compact -> None
        | Slash.Tools_results ->
            Some (Ops_common.say model ~ko:"도구: 결과 펼침" ~en:"Tools: results")
        | Slash.Tools_full ->
            Some (Ops_common.say model ~ko:"도구: 전체 펼침" ~en:"Tools: full")
      else None
    in
    let media_caps_pill =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        let runtimes = Runtime_store.runtime_options model.runtime in
        let matched_rt =
          match keeper_opt with
          | None -> None
          | Some k ->
              let rid = String.trim k.runtime_id in
              let mid =
                Option.map String.trim k.model_id |> Option.value ~default:""
              in
              List.find_opt
                (fun (r : Wire_runtime.runtime_option) ->
                  ((not (String.equal rid "")) && String.equal r.id rid)
                  || ((not (String.equal mid ""))
                      && Option.equal String.equal r.model (Some mid)))
                runtimes
        in
        match matched_rt with
        | Some r ->
            let tags =
              List.filter_map Fun.id
                [
                  (if Option.equal Bool.equal r.supports_image_input (Some true)
                   then Some "[Vision]"
                   else None);
                  (if Option.equal Bool.equal r.supports_image_output (Some true)
                   then Some "[Image Gen]"
                   else None);
                ]
            in
            if tags = [] then None else Some (String.concat " " tags)
        | None -> None
      else None
    in
    let company_sub =
      let base =
        match keeper_opt with
        | Some k ->
            let trimmed = String.trim k.company in
            if String.length trimmed > 0 then Some trimmed else None
        | None -> None
      in
      let parts = List.filter_map Fun.id [ media_caps_pill; tools_mode_pill; base ] in
      match parts with
      | [] -> None
      | xs -> Some (String.concat " · " xs)
    in
    let title =
      if embedded then
        Printf.sprintf "%s %s %s"
          (Ops_common.say model ~ko:"키퍼 프리뷰" ~en:"Keeper Preview")
          (Glyph.to_utf8 Glyph.Separator_dot)
          name
      else
        Printf.sprintf "%s %s %s"
          (Say.resolve model.lang (Nav.workspace_label Nav.Keepers))
          (Glyph.to_utf8 Glyph.Prompt_caret)
          name
    in
    let has_running_turn =
      Option.is_some (Chat_transcript.escape_interrupt_target ~model ~keeper:name)
    in
    let can_explicit_interrupt =
      let turn = Fleet_store.active_turn_for ~keeper:name model.fleet in
      match Chat_transcript.explicit_interrupt_target ~model ~keeper:name turn with
      | Some target ->
          not (Chat_transcript.interrupt_target_pending ~model ~keeper:name target)
      | None -> false
    in
    let board_recovery_open =
      Nav.equal_keeper_tab tab Nav.Keeper_work_sandbox
      && ((not embedded) || Model.pane_focused model 1
          || (Model.is_zoomed_active model))
      && Board_recovery.shown ~keeper:name model.knowledge.board_recovery
    in
    let trace_sec =
      (Keeper_context_store.get_keeper ~keeper:name model.keeper_context)
        .trace_section
    in
    let hotkey =
      if Nav.equal_keeper_tab tab Nav.Keeper_memory then None
      else if embedded then
        if board_recovery_open then
          Some
            (Ops_common.say model
               ~ko:"[Enter/c] 복구 · [Esc] 닫기"
               ~en:"[Enter/c] Recover · [Esc] Close")
        else if Nav.equal_keeper_tab tab Nav.Keeper_config then
          if Model.is_keeper_config_active model then
            Some
              (Ops_common.say model
                 ~ko:"[Enter] 편집 · [Ctrl+S] 저장"
                 ~en:"[Enter] Edit · [Ctrl+S] Save")
          else
            Some
              (Ops_common.say model
                 ~ko:"[Tab] 설정 편집 · [Enter/z] 확대"
                 ~en:"[Tab] Edit Config · [Enter/z] Zoom")
        else if Nav.equal_keeper_tab tab Nav.Keeper_trace then
          Some
            (match trace_sec with
            | Keeper_context_store.Trace_metrics_logs ->
                Ops_common.say model
                  ~ko:"[t] 섹션 · [z] 확대"
                  ~en:"[t] Section · [z] Zoom"
            | Keeper_context_store.Trace_context ->
                Ops_common.say model
                  ~ko:"[t] 섹션 · [v] 하위탭"
                  ~en:"[t] Section · [v] View"
            | Keeper_context_store.Trace_tool_calls ->
                Ops_common.say model
                  ~ko:"[t] 섹션 · [Enter] 결과"
                  ~en:"[t] Section · [Enter] Result"
            | Keeper_context_store.Trace_runtime ->
                Ops_common.say model
                  ~ko:"[t] 섹션 · [r] 새로고침"
                  ~en:"[t] Section · [r] Reload")
        else if Nav.equal_keeper_tab tab Nav.Keeper_work_sandbox then
          Some
            (Ops_common.say model
               ~ko:"[v] 격리 복구 · [z] 확대"
               ~en:"[v] Quarantine · [z] Zoom")
        else if Nav.equal_keeper_tab tab Nav.Keeper_identity then
          Some
            (Ops_common.say model
               ~ko:"[l] 로그인 · [a] 전환"
               ~en:"[l] Login · [a] Switch")
        else
          Some
            (Ops_common.say model ~ko:"[Ctrl+T] 큐 · [z] 확대"
               ~en:"[Ctrl+T] Queue · [z] Zoom")
      else if board_recovery_open then
        Some
          (Ops_common.say model
             ~ko:"[Enter/c] 복구 · [Esc] 닫기"
             ~en:"[Enter/c] Recover · [Esc] Close")
      else if Nav.equal_keeper_tab tab Nav.Keeper_config then
        Some
          (Ops_common.say model
             ~ko:"[Enter] 편집 · [Ctrl+S] 저장"
             ~en:"[Enter] Edit · [Ctrl+S] Save")
      else if Nav.equal_keeper_tab tab Nav.Keeper_trace then
        Some
          (match trace_sec with
          | Keeper_context_store.Trace_metrics_logs ->
              Ops_common.say model
                ~ko:"[t] 섹션 · [v] 보기"
                ~en:"[t] Section · [v] View"
          | Keeper_context_store.Trace_context ->
              Ops_common.say model
                ~ko:"[t] 섹션 · [v] 하위탭"
                ~en:"[t] Section · [v] View"
          | Keeper_context_store.Trace_tool_calls ->
              Ops_common.say model
                ~ko:"[t] 섹션 · [Enter] 결과"
                ~en:"[t] Section · [Enter] Result"
          | Keeper_context_store.Trace_runtime ->
              Ops_common.say model
                ~ko:"[t] 섹션 · [r] 새로고침"
                ~en:"[t] Section · [r] Reload")
      else if Nav.equal_keeper_tab tab Nav.Keeper_work_sandbox then
        Some
          (Ops_common.say model
             ~ko:"[v] 격리 복구 · [Esc] 목록"
             ~en:"[v] Quarantine · [Esc] Fleet")
      else if Nav.equal_keeper_tab tab Nav.Keeper_identity then
        Some
          (Ops_common.say model
             ~ko:"[l] 로그인 · [a] 전환"
             ~en:"[l] Login · [a] Switch")
      else if Nav.equal_keeper_tab tab Nav.Keeper_chat && has_running_turn then
        Some
          (Ops_common.say model ~ko:"[Ctrl+T] 작업·큐 · [Esc/Ctrl+X] 턴 중단"
             ~en:"[Ctrl+T] Work & Queue · [Esc/Ctrl+X] Interrupt")
      else if
        Nav.equal_keeper_tab tab Nav.Keeper_chat && can_explicit_interrupt
      then
        Some
          (Ops_common.say model ~ko:"[Ctrl+T] 작업·큐 · [Ctrl+X] 턴 중단"
             ~en:"[Ctrl+T] Work & Queue · [Ctrl+X] Interrupt")
      else if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        Some
          (Ops_common.say model ~ko:"[Ctrl+T] 작업·큐 · [Ctrl+O] 도구 상세"
             ~en:"[Ctrl+T] Work & Queue · [Ctrl+O] Tool details")
      else
        Some
          (Ops_common.say model ~ko:"[y] 응답 복사 · [Esc] 목록"
             ~en:"[y] Copy · [Esc] Fleet")
    in
    let footer_hint =
      let stop_armed_for_here =
        match model.keeper_stop_armed with
        | Some (armed_name, _) -> String.equal armed_name name
        | None -> false
      in
      if stop_armed_for_here then
        Some
          (Ops_common.say model
             ~ko:"[D] 한 번 더 눌러 중지 확정 · [Esc] 취소"
             ~en:"Press [D] again to confirm stop · [Esc] Cancel")
      else if embedded then
        if
          Nav.equal_keeper_tab tab Nav.Keeper_config
          && Model.is_keeper_config_active model
        then
          Some
            (Ops_common.say model
               ~ko:"[Enter] 편집 · [d] Diff · [Ctrl+S] 저장 · [Tab] 목록"
               ~en:"[Enter] Edit · [d] Diff · [Ctrl+S] Save · [Tab] Fleet")
        else if
          Nav.equal_keeper_tab tab Nav.Keeper_memory
          && model.nav.pane_index = 1
        then
          Some
            (Ops_common.say model
               ~ko:"[Enter] 전문 읽기 · [z] 확대 · [Tab] 목록"
               ~en:"[Enter] Read · [z] Zoom · [Tab] Fleet")
        else if Nav.equal_keeper_tab tab Nav.Keeper_chat then
          if rect.w >= 88 then
            Some
              (Ops_common.say model
                 ~ko:"[Ctrl+O] 도구 펼치기 · [Enter/z] 확대 · [c] 채팅 · [V] PTT"
                 ~en:"[Ctrl+O] Expand tools · [Enter/z] Zoom · [c] Chat · [V] PTT")
          else
            Some
              (Ops_common.say model
                 ~ko:"[Ctrl+O] 도구 펼치기 · [Enter/z] 확대 · [V] PTT"
                 ~en:"[Ctrl+O] Expand tools · [Enter/z] Zoom · [V] PTT")
        else if rect.w >= 73 then
          Some
            (Ops_common.say model
               ~ko:"[Enter/z] 확대 · [c] 채팅 · [V] 음성 PTT"
               ~en:"[Enter/z] Zoom · [c] Chat · [V] Voice PTT")
        else
          Some
            (Ops_common.say model
               ~ko:"[Enter/z] 확대 · [c] 채팅 · [V] PTT"
               ~en:"[Enter/z] Zoom · [c] Chat · [V] PTT")
      else if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        if rect.w >= 72 then
          Some
            (Ops_common.say model
               ~ko:"[Ctrl+O] 도구 펼치기 · [W] 깨우기/온라인 · [D] 중지(2회)"
               ~en:"[Ctrl+O] Expand tools · [W] Wake/Online · [D] Stop(2x)")
        else
          Some
            (Ops_common.say model
               ~ko:"[Ctrl+O] 도구 펼치기 · [W] 깨우기 · [D] 중지"
               ~en:"[Ctrl+O] Expand tools · [W] Wake · [D] Stop")
      else if Model.is_memory_diff_pin_surface model then
        if rect.w >= 54 then
          Some
            (Ops_common.say model
               ~ko:"[W] 깨우기/온라인 · [D] 비교 구간 고정"
               ~en:"[W] Wake/Online · [D] Pin Diff")
        else
          Some
            (Ops_common.say model
               ~ko:"[W] 깨우기 · [D] 구간 고정"
               ~en:"[W] Wake · [D] Pin Diff")
      else if rect.w >= 54 then
        Some
          (Ops_common.say model
             ~ko:"[W] 깨우기/온라인 · [D] 중지(2회)"
             ~en:"[W] Wake/Online · [D] Stop(2x)")
      else
        Some
          (Ops_common.say model
             ~ko:"[W] 깨우기 · [D] 중지"
             ~en:"[W] Wake · [D] Stop")
    in
    let card_spec : Card.spec =
      {
        (Card.default_spec ~title) with
        subtitle = company_sub;
        badge = badge_opt;
        hotkey;
        footer_hint;
        focused =
          Model.body_has_focus model && ((not embedded) || model.nav.pane_index >= 1);
      }
    in
    let inner = Card.draw ~cache grid ~rect ~theme card_spec in
    if Rect.is_empty inner then ()
    else
      let after_hero =
        let hero_h =
          Model.keeper_hero_height ~embedded ~tab
            ~has_keeper:(Option.is_some keeper_opt) ~inner_h:inner.h
        in
        match keeper_opt with
        | None -> inner
        | Some k -> (
            match hero_h with
            | 1 ->
                (* Split preview: default-collapse the 5-row hero into a crisp
                   1-line summary bar so transcript/trace recovers 4 vertical rows. *)
                let hero_r, rest = Rect.split_v inner ~top_h:1 in
                draw_compact_preview_bar grid ~rect:hero_r ~theme ~model ~name k;
                rest
            | 5 ->
                (* Zoomed keeper inspection (non-Chat/non-Memory): render full
                   multi-row hero + 4-metric telemetry strip. *)
                let hero_r, rest = Rect.split_v inner ~top_h:5 in
                draw_embedded_preview_header grid ~rect:hero_r ~theme ~model
                  ~name k;
                rest
            | _ -> inner)
      in
      let content_rect =
        if embedded && model.nav.pane_index = 0 && after_hero.h >= 3 then begin
          let tab_bar_rect, body_rect = Rect.split_v after_hero ~top_h:1 in
          let bg = Color.of_rgb theme.surface_1 in
          let tab_pills =
            List.map
              (fun t ->
                ( Say.resolve model.lang (Nav.keeper_tab_label t)
                , Nav.equal_keeper_tab t tab
                , None ))
              Nav.all_keeper_tabs
          in
          ignore (Ops_common.draw_pills grid ~rect:tab_bar_rect ~theme ~bg tab_pills);
          let body_after_rule =
            if body_rect.h >= 6 then begin
              let pad_x = Ops_common.pad_x_for ~model body_rect in
              Card.draw_hairline ~pad_x ~bg grid ~rect:body_rect ~y:body_rect.y
                ~theme;
              Rect.make ~x:body_rect.x ~y:(body_rect.y + 1) ~w:body_rect.w
                ~h:(body_rect.h - 1)
            end
            else body_rect
          in
          body_after_rule
        end
        else after_hero
      in
      let content_rect =
        if Rect.is_empty content_rect then content_rect
        else
          let n_rows =
            Model.keeper_diagnostic_banner_height ~name ~avail_h:content_rect.h
              model
          in
          if n_rows <= 0 then content_rect
          else
            let rows = Model.keeper_diagnostic_banner ~name model in
            let banner_rect, rest_rect = Rect.split_v content_rect ~top_h:n_rows in
            let bg = Color.of_rgb theme.surface_2 in
            List.iteri
              (fun idx (row : Model.keeper_banner_row) ->
                if idx < n_rows then begin
                  let ry = banner_rect.y + idx in
                  let r_line =
                    Rect.make ~x:banner_rect.x ~y:ry ~w:banner_rect.w ~h:1
                  in
                  let st = Typography.status ~bg ~bold:(idx = 0) theme row.tone in
                  Cell_grid.fill_rect ~clip:r_line grid ~rect:r_line ~style:st ();
                  Card.draw_left_rail ~bg ~tone:row.tone grid ~x:r_line.x ~y:ry
                    ~h:1 ~theme;
                  ignore
                    (Ops_common.put_line ~clip:r_line grid ~x:(r_line.x + 2)
                       ~y:ry
                       ~max_w:(Int.max 0 (r_line.w - 3))
                       ~style:st
                       (Glyph.to_utf8 row.glyph ^ " " ^ row.text))
                end)
              rows;
            rest_rect
      in
      if not (Rect.is_empty content_rect) then
        match tab with
        | Nav.Keeper_chat ->
            render_chat_tab ?history_rows grid ~rect:content_rect ~theme ~model
              ~name ~activity:chat_activity keeper_opt
        | Nav.Keeper_trace ->
            render_trace_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_memory ->
            render_memory_tab grid ~rect:content_rect ~theme ~model ~name
              ~focused:card_spec.focused
        | Nav.Keeper_work_sandbox
          when Board_recovery.shown ~keeper:name model.knowledge.board_recovery ->
            render_board_recovery grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_work_sandbox ->
            render_work_sandbox_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_config ->
            render_config_tab grid ~rect:content_rect ~theme ~model ~name
        | Nav.Keeper_identity ->
            render_identity_tab grid ~rect:content_rect ~theme ~model ~name
