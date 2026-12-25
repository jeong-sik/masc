open Masc_tui_core
open Masc_tui_term
open Masc_tui_keymap
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let build_history_thinking_rows ~(theme : Theme.t) ~(lang : Say.lang)
    ~(thinking_mode : Fleet_state.thinking_display) ~width
    (thinking : Wire_chat_history.history_thinking option) =
  let base_bg = theme.surface_1 in
  let redacted_row () =
    [
      Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_ai
        ~prefix:(Glyph.to_utf8 Glyph.Ai_spark ^ " ")
        ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold
        ~text:
          (Keeper_transcript_rows.say_in lang ~ko:"추론 · 비공개 (redacted)"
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
          Keeper_transcript_rows.say_in lang ~ko:"추론 · 일부 비공개" ~en:"Thinking · partially redacted"
        else Keeper_transcript_rows.say_in lang ~ko:"추론" ~en:"Thinking"
      in
      match mode with
      | Fleet_state.Thinking_hidden -> []
      | Fleet_state.Thinking_folded ->
          [
            Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_ai
              ~prefix:
                (Glyph.to_utf8 Glyph.Expand_closed ^ " "
                 ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
              ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:lbl
              ~text_fg:theme.text_muted ~attrs:Attr.italic
              ~right_meta:
                (Keeper_transcript_rows.say_in lang ~ko:"[Alt+T] 펼치기" ~en:"[Alt+T] expand")
              ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
              ~bg_rgb:base_bg ();
          ]
      | Fleet_state.Thinking_full ->
          let hdr =
            Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_ai
              ~prefix:
                (Glyph.to_utf8 Glyph.Expand_open ^ " "
                 ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
              ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:lbl
              ~text_fg:theme.status_ai ~attrs:Attr.bold ~bg_rgb:base_bg ()
          in
          let think_lines =
            Chat_tool_output.thinking_body_lines ~theme ~width text
          in
          hdr
          :: List.map
               (fun (line : Markdown.rendered_line) ->
                 Keeper_transcript_rows.make_row ~rail_rgb:theme.status_ai ~prefix:"  "
                   ~prefix_fg:theme.status_ai ~bg_rgb:base_bg ?image_part:line.image_part line.spans)
               think_lines
  in
  match thinking with
  | None -> []
  | Some th -> (
      match thinking_mode with
      | Fleet_state.Thinking_hidden -> []
      | (Fleet_state.Thinking_folded | Fleet_state.Thinking_full) as mode -> (
          match th with
          | Wire_chat_history.Thinking_redacted -> redacted_row ()
          | Wire_chat_history.Thinking_visible text ->
              render_visible ~is_partial:false ~mode text
          | Wire_chat_history.Thinking_partial text ->
              render_visible ~is_partial:true ~mode text))

let sanitize_peer_part text =
  let cleaned = text |> Grapheme.sanitize_controls |> String.trim in
  if String.equal cleaned "" then None else Some cleaned

let format_connector_route ~name ~hash_channel
    ({ server_name; channel_name } : Wire_chat_history.connector_location) =
  let server_part = Option.bind server_name sanitize_peer_part in
  let channel_part =
    Option.bind channel_name sanitize_peer_part
    |> Option.map (fun ch -> if hash_channel then "#" ^ ch else ch)
  in
  String.concat " · " (name :: List.filter_map Fun.id [ server_part; channel_part ])

(* The header of a [user] row the operator did not write: the author the server
   recorded, and the route when it is not a direct message. *)
let peer_label (lang : Say.lang) (peer : Wire_chat_history.chat_peer)
    (surface : Wire_chat_history.chat_surface option) =
  let unknown_sender () =
    Keeper_transcript_rows.say_in lang ~ko:"보낸 사람 모름" ~en:"unknown sender"
  in
  let author =
    match peer with
    | Wire_chat_history.Peer_keeper name | Wire_chat_history.Peer_external name ->
        (match sanitize_peer_part name with
         | Some clean -> clean
         | None -> unknown_sender ())
    | Wire_chat_history.Peer_agent_session name ->
        let kind = Keeper_transcript_rows.say_in lang ~ko:"에이전트 세션" ~en:"agent session" in
        (match sanitize_peer_part name with
         | None -> kind
         | Some clean -> Printf.sprintf "%s (%s)" clean kind)
    | Wire_chat_history.Peer_unresolved None -> unknown_sender ()
    | Wire_chat_history.Peer_unresolved (Some id) ->
        (match sanitize_peer_part id with
         | None -> unknown_sender ()
         | Some clean ->
             Printf.sprintf "%s (%s)" clean
               (Keeper_transcript_rows.say_in lang ~ko:"확인 안 됨" ~en:"unverified"))
  in
  let route =
    match surface with
    | None | Some (Wire_chat_history.Surface_dashboard | Wire_chat_history.Surface_agent) ->
        None
    | Some Wire_chat_history.Surface_broadcast ->
        Some (Keeper_transcript_rows.say_in lang ~ko:"방송" ~en:"broadcast")
    | Some (Wire_chat_history.Surface_discord { location; _ }) ->
        Some (format_connector_route ~name:"Discord" ~hash_channel:true location)
    | Some (Wire_chat_history.Surface_slack location) ->
        Some (format_connector_route ~name:"Slack" ~hash_channel:true location)
    | Some (Wire_chat_history.Surface_telegram location) ->
        Some
          (format_connector_route ~name:"Telegram" ~hash_channel:false location)
    | Some Wire_chat_history.Surface_webhook -> Some "Webhook"
    | Some (Wire_chat_history.Surface_gate { label; location }) ->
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
  origin_mode : Fleet_state.chat_display_origin;
  tools_mode : Slash.tools_mode;
  thinking_mode : Fleet_state.thinking_display;
  runtimes : Wire_runtime_resolved.runtime_option list;
  cut_replies : string Fleet_state.String_map.t;
  retained_image_height : int;
  document_pages : int Fleet_state.String_map.t;
  tool_result : (string * Wire_keeper_tool_calls.tool_result_response) Observed.t;
  tool_results :
    Wire_keeper_tool_calls.tool_result_response Observed.t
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
    tools_mode = Chat_tool_groups.tools_mode model;
    thinking_mode = model.fleet.chat_thinking_mode;
    runtimes = Runtime_accounts_store.runtime_options model.runtime;
    cut_replies = Fleet_transcript_view.cut_replies_by_row ~keeper:keeper_name model.fleet;
    retained_image_height =
      Chat_media.retained_image_height ~model ~keeper:keeper_name ~width;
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
    | Some Wire_chat_history.Trace_tool_pending -> true
    | Some (Wire_chat_history.Trace_tool_ok | Wire_chat_history.Trace_tool_err) | None ->
        false
  in
  let sections =
    Chat_tool_groups.project_tool_details ~tools_mode ~args ~inline_result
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
    Chat_tool_groups.extract_delegate_summary ~tool_name:tname
      ~raw_json:raw_for_header
  in
  let default_rail, spans =
    match del_opt with
    | Some del ->
        (theme.accent, Keeper_transcript_rows.delegate_card_spans ~theme ~lang ~bg ~width del)
    | None ->
        let preview =
          Keeper_transcript_rows.concise_tool_preview ~max_w:(Int.max 10 (width - 28)) raw_for_header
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
    | Some Wire_chat_history.Trace_tool_ok ->
        ( theme.status_ok
        , Some (Glyph.to_utf8 Glyph.Live_healthy ^ " ok")
        , theme.status_ok
        , Attr.bold )
    | Some Wire_chat_history.Trace_tool_err ->
        ( theme.status_critical
        , Some (Glyph.to_utf8 Glyph.Delta_up ^ " err")
        , theme.status_critical
        , Attr.bold )
    | Some Wire_chat_history.Trace_tool_pending ->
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
    Keeper_transcript_rows.make_row ~rail_rgb
      ~prefix:(chevron ^ " " ^ Glyph.to_utf8 Glyph.Tool_square ^ " ")
      ~prefix_fg:
        (match status with
        | Some _ -> rail_rgb
        | None -> theme.text_secondary)
      ~right_meta ~right_meta_fg ~right_meta_attrs ~bg_rgb:theme.surface_2
      ~full_bleed_bg:true spans
  in
  let detail_rows = Keeper_transcript_rows.render_tool_detail_rows ~theme ~lang ~width sections in
  compact_line :: detail_rows

let build_history_rows ~(layout : history_layout)
    (messages : Wire_chat_history.chat_message list) =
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
    | Fleet_state.Display_origin_inline ->
        if width < 56 then Fleet_state.Display_origin_row
        else Fleet_state.Display_origin_inline
    | Fleet_state.Display_origin_bare -> Fleet_state.Display_origin_bare
    | Fleet_state.Display_origin_row -> Fleet_state.Display_origin_row
  in
  let rec loop prev_minute acc = function
    | [] -> List.rev acc
    | Chat_tool_groups.Grouped (first, related) :: rest ->
        let calls = first :: related in
        let items =
          List.map
            (fun (msg : Wire_chat_history.chat_message) ->
              let tname =
                match msg.tool_call_name with
                | Some n -> n
                | None -> Keeper_transcript_rows.say_in lang ~ko:"도구" ~en:"tool"
              in
              (tname, msg.content))
            calls
        in
        let hhmm =
          Ops_common.format_hhmm ~tz_offset_sec
            (List.fold_left (fun _ (msg : Wire_chat_history.chat_message) -> msg.ts_unix)
               first.ts_unix related)
        in
        let row =
          Keeper_transcript_rows.tool_group_row ~lang ~theme
            ~right_meta:(Printf.sprintf "[Ctrl+O] · %s" hhmm)
            ~count:(List.length calls) items
        in
        let acc = if acc = [] then acc else Keeper_transcript_rows.blank_row ~bg_rgb:base_bg :: acc in
        loop (Some hhmm) (row :: acc) rest
    | Chat_tool_groups.Single (msg : Wire_chat_history.chat_message) :: rest ->
        let hhmm =
          Ops_common.format_hhmm ~tz_offset_sec msg.ts_unix
        in
        let same_min = Option.equal String.equal prev_minute (Some hhmm) in
        let spacing = if acc = [] then [] else [ Keeper_transcript_rows.blank_row ~bg_rgb:base_bg ] in
        let doc_embeds, remaining_media =
          match msg.role with
          | Wire_chat_history.Role_tool -> ([], msg.retained_images)
          | Wire_chat_history.Role_user | Wire_chat_history.Role_peer _
          | Wire_chat_history.Role_assistant | Wire_chat_history.Role_system
          | Wire_chat_history.Role_approval _
          | Wire_chat_history.Role_request_failure ->
              Chat_media.document_embeds_for_message ~lang
                ~height:layout.retained_image_height
                ~document_pages:layout.document_pages ~content:msg.content
                msg.retained_images
        in
        let msg_rows =
          match msg.role with
          | Wire_chat_history.Role_user ->
              (* Claude-Code User Turn: elevated surface_2 block + left ▎ (accent) + Bold Operator + italic timestamp *)
              let header_row =
                match origin_mode with
                | Fleet_state.Display_origin_inline -> []
                | Fleet_state.Display_origin_bare ->
                    [
                      Keeper_transcript_rows.single_span_row ~rail_rgb:theme.accent
                        ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                        ~prefix_fg:theme.accent ~prefix_attrs:Attr.bold
                        ~text:(Keeper_transcript_rows.say_in lang ~ko:"운영자" ~en:"Operator")
                        ~text_fg:theme.text_bright ~attrs:Attr.bold
                        ~right_meta:hhmm ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:user_bg
                        ~full_bleed_bg:true ();
                    ]
                | Fleet_state.Display_origin_row ->
                    let origin_meta =
                      Printf.sprintf "%s · %s"
                        (Keeper_transcript_rows.say_in lang ~ko:"직접 입력" ~en:"direct")
                        hhmm
                    in
                    [
                      Keeper_transcript_rows.single_span_row ~rail_rgb:theme.accent
                        ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                        ~prefix_fg:theme.accent ~prefix_attrs:Attr.bold
                        ~text:(Keeper_transcript_rows.say_in lang ~ko:"운영자" ~en:"Operator")
                        ~text_fg:theme.text_bright ~attrs:Attr.bold
                        ~right_meta:origin_meta ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:user_bg
                        ~full_bleed_bg:true ();
                    ]
              in
              let prefix, cont =
                match origin_mode with
                | Fleet_state.Display_origin_inline ->
                    let ts_col = if same_min then "     " else hhmm in
                    ( Printf.sprintf "%s %s " ts_col
                        (Glyph.to_utf8 Glyph.Prompt_caret)
                    , "        " )
                | Fleet_state.Display_origin_bare
                | Fleet_state.Display_origin_row ->
                    ("  ", "  ")
              in
              header_row
              @ Keeper_transcript_rows.markdown_rows ~rail_rgb:theme.accent ~theme ~width ~prefix
                  ~cont_prefix:cont ~prefix_fg:theme.accent ~bg_rgb:user_bg
                  ~full_bleed_bg:true ~embeds:doc_embeds msg.content
          | Wire_chat_history.Role_peer { peer; surface } ->
              (* Named on a header row in every origin mode: no prefix says who
                 wrote it, and the accent rail stays the operator's.
                 [Chat_transcript.count_history] counts the same rows. *)
              Keeper_transcript_rows.single_span_row ~rail_rgb:theme.border_subtle
                ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
                ~prefix_fg:theme.text_muted ~prefix_attrs:Attr.bold
                ~text:(peer_label lang peer surface)
                ~text_fg:theme.text_primary ~attrs:Attr.bold ~right_meta:hhmm
                ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
                ~bg_rgb:base_bg ~full_bleed_bg:true ()
              :: Keeper_transcript_rows.markdown_rows ~rail_rgb:theme.border_subtle ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  " ~prefix_fg:theme.text_muted
                   ~bg_rgb:base_bg ~full_bleed_bg:true ~embeds:doc_embeds
                   msg.content
          | Wire_chat_history.Role_assistant ->
              (* Claude-Code Assistant Reply: Bare keeps calm surface_1 + HH:MM; Row adds subtle rail + full model provenance *)
              let provenance_meta =
                match msg.model_used with
                | Some m ->
                    let human_m = Runtime_names.human_runtime_slot_label ~runtimes m in
                    Printf.sprintf "%s · %s" human_m hhmm
                | None ->
                    Printf.sprintf "%s · %s"
                      (Keeper_transcript_rows.say_in lang ~ko:"Keeper 응답" ~en:"Keeper")
                      hhmm
              in
              let header_row =
                match origin_mode with
                | Fleet_state.Display_origin_inline -> []
                | Fleet_state.Display_origin_bare ->
                    [
                      Keeper_transcript_rows.single_span_row
                        ~prefix:(Glyph.to_utf8 Glyph.Live_healthy ^ " ")
                        ~prefix_fg:theme.status_ok ~prefix_attrs:Attr.bold
                        ~text:("@" ^ keeper_name) ~text_fg:theme.text_bright
                        ~attrs:Attr.bold ~right_meta:hhmm
                        ~right_meta_fg:theme.text_muted
                        ~right_meta_attrs:Attr.italic ~bg_rgb:base_bg ();
                    ]
                | Fleet_state.Display_origin_row ->
                    [
                      Keeper_transcript_rows.single_span_row ~rail_rgb:theme.border_subtle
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
                | Fleet_state.Display_origin_inline ->
                    let ts_col = if same_min then "     " else hhmm in
                    ( Printf.sprintf "%s %s " ts_col
                        (Glyph.to_utf8 Glyph.Live_healthy)
                    , "      " ^ Glyph.to_utf8 Glyph.Tree_pipe ^ " " )
                | Fleet_state.Display_origin_bare
                | Fleet_state.Display_origin_row ->
                    ("  ", "  ")
              in
              let body_rail =
                match origin_mode with
                | Fleet_state.Display_origin_row -> Some theme.border_subtle
                | Fleet_state.Display_origin_bare
                | Fleet_state.Display_origin_inline ->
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
                        (fun (step : Wire_chat_history.trace_tool_step) ->
                          (step.name, Option.value step.args ~default:""))
                        msg.trace_tools
                    in
                    [
                      Keeper_transcript_rows.tool_group_row ~lang ~theme
                        ~right_meta:(Printf.sprintf "[Ctrl+O] · %s" hhmm)
                        ~count:(List.length msg.trace_tools) items;
                    ]
                | steps, (Slash.Tools_results | Slash.Tools_full) ->
                    List.concat_map
                      (fun (step : Wire_chat_history.trace_tool_step) ->
                        build_history_tool_card ~theme ~lang ~tools_mode ~width
                          ~hhmm ~keeper_state ~tname:step.name ~args:step.args
                          ~inline_result:step.result
                          ~execution_id:step.execution_id ~status:step.status
                          ~dur:step.dur)
                      steps
              in
              thinking_rows @ trace_tool_rows @ header_row
              @ Keeper_transcript_rows.markdown_rows ?rail_rgb:body_rail ~theme ~width ~prefix
                  ~cont_prefix:cont ~prefix_fg:theme.status_ok ~bg_rgb:base_bg
                  ~embeds:doc_embeds msg.content
          | Wire_chat_history.Role_approval step ->
              [
                Keeper_transcript_rows.single_span_row ~rail_rgb:theme.border_subtle
                  ~prefix:(Glyph.to_utf8 Glyph.Separator_dot ^ " ")
                  ~prefix_fg:theme.text_muted
                  ~text:(Say.resolve lang (Approval_step_words.line step))
                  ~text_fg:theme.text_secondary ~right_meta:hhmm
                  ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
                  ~bg_rgb:base_bg ();
              ]
          | Wire_chat_history.Role_system ->
              let src_line =
                Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_active
                  ~prefix:(Glyph.to_utf8 Glyph.External_arrow ^ " ")
                  ~prefix_fg:theme.status_active ~prefix_attrs:Attr.bold
                  ~text:
                    (Keeper_transcript_rows.say_in lang ~ko:"외부 · 브로드캐스트"
                       ~en:"external · broadcast")
                  ~text_fg:theme.text_secondary ~right_meta:hhmm
                  ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
                  ~bg_rgb:base_bg ()
              in
              src_line
              :: Keeper_transcript_rows.markdown_rows ~rail_rgb:theme.status_active ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  "
                   ~prefix_fg:theme.text_secondary ~bg_rgb:base_bg
                   ~embeds:doc_embeds msg.content
          | Wire_chat_history.Role_tool ->
              (* Elevated surface_2 collapsible tool card — untyped history carries no ok:bool,
                 so NEVER fabricate ● (Live_healthy)! *)
              let tname =
                match msg.tool_call_name with
                | Some n -> n
                | None -> Keeper_transcript_rows.say_in lang ~ko:"도구" ~en:"tool"
              in
              let status, dur, inline_result =
                match msg.tool_meta with
                | Some m -> (m.status, m.dur, m.result)
                | None -> (None, None, None)
              in
              build_history_tool_card ~theme ~lang ~tools_mode ~width ~hhmm
                ~keeper_state ~tname ~args:(Some msg.content) ~inline_result
                ~execution_id:msg.execution_id ~status ~dur
          | Wire_chat_history.Role_request_failure ->
              let meta =
                match msg.failure_kind with
                | Some fk -> Printf.sprintf "%s · %s" fk hhmm
                | None -> hhmm
              in
              let hdr =
                Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_critical
                  ~prefix:(Glyph.to_utf8 Glyph.Live_failing ^ " ")
                  ~prefix_fg:theme.status_critical ~prefix_attrs:Attr.bold
                  ~text:(Keeper_transcript_rows.say_in lang ~ko:"요청 실패" ~en:"Request failed")
                  ~text_fg:theme.status_critical ~attrs:Attr.bold
                  ~right_meta:meta ~right_meta_fg:theme.text_muted
                  ~right_meta_attrs:Attr.italic ~bg_rgb:base_bg ()
              in
              (* What the Keeper had streamed before the cut, rebuilt from the
                 operation's journal. Chat_transcript.count_transcript_rows
                 counts the same rows. *)
              let cut_reply_rows =
                match Fleet_state.String_map.find_opt msg.id cut_replies with
                | None -> []
                | Some text ->
                    Keeper_transcript_rows.single_span_row ~rail_rgb:theme.border_inactive
                      ~prefix:(Glyph.to_utf8 Glyph.Tree_corner ^ " ")
                      ~prefix_fg:theme.text_muted
                      ~text:(Keeper_transcript_rows.say_in lang ~ko:"끊긴 답장" ~en:"Cut reply")
                      ~text_fg:theme.text_secondary ~attrs:Attr.italic
                      ~bg_rgb:base_bg ()
                    :: Keeper_transcript_rows.markdown_rows ~rail_rgb:theme.border_inactive ~theme
                         ~width ~prefix:"  " ~cont_prefix:"  "
                         ~prefix_fg:theme.text_secondary ~bg_rgb:base_bg text
              in
              (hdr
              :: Keeper_transcript_rows.markdown_rows ~rail_rgb:theme.status_critical ~theme ~width
                   ~prefix:"  " ~cont_prefix:"  "
                   ~prefix_fg:theme.status_critical ~bg_rgb:base_bg
                   ~embeds:doc_embeds msg.content)
              @ cut_reply_rows
        in
        let media_rows =
          Chat_media.retained_image_rows ~theme ~lang ~width
            ~height:layout.retained_image_height
            ~document_pages:layout.document_pages remaining_media
          |> List.map (fun (line : Markdown.rendered_line) ->
              Keeper_transcript_rows.make_row ~prefix:"  " ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
                ?image_part:line.image_part line.spans)
        in
        loop (Some hhmm) (List.rev_append (spacing @ msg_rows @ media_rows) acc) rest
  in
  loop None []
    (Chat_tool_groups.history_tool_groups ~tools_mode messages)

(* The history rows of the keepers whose chat was drawn last, one keeper per
   slot. A frame asks for the rows of one keeper and gets them back without
   laying the messages out again, as long as the layout and the messages are
   still equal to the ones the entry was built from. A new message, another
   width, theme, language, time zone, origin mode, tools mode or thinking
   mode lays them out again and replaces what was kept for that keeper. The
   program that runs the TUI creates it and hands it to [Keeper_dive.render_tabs_body];
   a caller that hands over none lays the rows out on every call, with the
   same result. *)
module History_rows = struct
  type entry = {
    layout : history_layout;
    messages : Wire_chat_history.chat_message list;
    rows : Keeper_transcript_rows.transcript_row list;
    rows_arr : Keeper_transcript_rows.transcript_row array;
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
            || Fleet_transcript_view.equal_document_pages a.document_pages b.document_pages)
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
