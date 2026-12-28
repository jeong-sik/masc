open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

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
        (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_attention
           ~prefix:(Glyph.to_utf8 Glyph.Action_required ^ " ")
           ~prefix_fg:theme.status_attention ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("제공자 재시도: " ^ retry_s)
                ~en:("Provider retry: " ^ retry_s))
           ~text_fg:theme.status_attention ~bg_rgb:base_bg ~attrs:Attr.bold ())
  | None -> ());
  (match sp.show_checkpoint with
  | Some ckpt_s ->
      push
        (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_active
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
        (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_critical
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
    | Fleet_state.Thinking_hidden -> ()
    | Fleet_state.Thinking_folded ->
        push
          (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_ai
             ~prefix:
               (Glyph.to_utf8 Glyph.Expand_closed ^ " "
                ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
             ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:label
             ~text_fg:theme.text_muted ~attrs:Attr.italic
             ~right_meta:
               (Ops_common.say model ~ko:"[Alt+T] 펼치기" ~en:"[Alt+T] expand")
             ~right_meta_fg:theme.text_muted ~right_meta_attrs:Attr.italic
             ~bg_rgb:base_bg ())
    | Fleet_state.Thinking_full ->
        push
          (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_ai
             ~prefix:
               (Glyph.to_utf8 Glyph.Expand_open ^ " "
                ^ Glyph.to_utf8 Glyph.Ai_spark ^ " ")
             ~prefix_fg:theme.status_ai ~prefix_attrs:Attr.bold ~text:label
             ~text_fg:theme.status_ai ~attrs:Attr.bold ~bg_rgb:base_bg ());
        let think_lines =
          Chat_tool_output.thinking_body_lines ~theme ~width buf.thinking
        in
        List.iter
          (fun (line : Markdown.rendered_line) ->
            push
              (Keeper_transcript_rows.make_row ~rail_rgb:theme.status_ai ~prefix:"  "
                 ~prefix_fg:theme.status_ai ~bg_rgb:base_bg
                 ~full_bleed_bg:false ?image_part:line.image_part line.spans))
          think_lines
  end;
  (* 2. Collapsible Elevated Tool Cards (surface_2 header + recessed surface_0 preview) *)
  let tools_mode = Chat_tool_groups.tools_mode model in
  let keeper_state =
    Keeper_context_store.get_keeper ~keeper:keeper_name model.keeper_context
  in
  if sp.show_tools then
    List.iter
      (function
        | Chat_tool_groups.Grouped (first, related) ->
            let calls = first :: related in
            let items =
              List.map
                (fun (call : Fleet_state.active_tool_call) ->
                  (call.tool_name, Option.value call.args_preview ~default:""))
                calls
            in
            push
              (Keeper_transcript_rows.tool_group_row ~lang:model.lang ~theme
                 ~count:(List.length calls) items)
        | Chat_tool_groups.Single (tc : Fleet_state.active_tool_call) ->
        let tool_running =
          match tc.tool_state with
          | Fleet_state.Tool_pending | Fleet_state.Tool_result_pending _ -> true
          | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished -> false
        in
        let rail_rgb, pill_txt, pill_fg =
          match tc.tool_state with
          | Fleet_state.Tool_pending ->
            ( theme.status_active
            , Glyph.to_utf8 Glyph.Live_working ^ " " ^ Option.value tc.progress_label ~default:"run"
            , theme.status_active )
          | Fleet_state.Tool_result_pending _ ->
              ( theme.status_active
              , (let waiting = Ops_common.say model ~ko:"결과 대기" ~en:"Awaiting result" in
                 Option.fold ~none:waiting ~some:(fun label -> waiting ^ " · " ^ label) tc.progress_label)
              , theme.status_active )
          | Fleet_state.Tool_unfinished ->
              ( theme.border_inactive
              , Ops_common.say model ~ko:"결과 미확인" ~en:"Result unconfirmed"
              , theme.text_secondary )
          | Fleet_state.Tool_settled -> (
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
          Chat_tool_groups.project_tool_details ~tools_mode ~args:tc.args_preview
            ~inline_result:tc.output_preview ~execution_id:tc.execution_id
            ~tool_running ~keeper_state
        in
        let chevron =
          if sections <> [] then Glyph.to_utf8 Glyph.Expand_open
          else Glyph.to_utf8 Glyph.Expand_closed
        in
        let bg = Color.of_rgb theme.surface_2 in
        let del_opt =
          Chat_tool_groups.extract_delegate_summary ~tool_name:tc.tool_name
            ~raw_json:(Option.value tc.args_preview ~default:"")
        in
        let spans =
          match del_opt with
          | Some del -> Keeper_transcript_rows.delegate_card_spans ~theme ~lang:model.lang ~bg ~width del
          | None ->
              let args_part =
                match tc.args_preview with
                | Some a ->
                    Keeper_transcript_rows.concise_tool_preview ~max_w:(Int.max 10 (width - 30)) a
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
          (Keeper_transcript_rows.make_row ~rail_rgb
             ~prefix:(chevron ^ " " ^ Glyph.to_utf8 Glyph.Tool_square ^ " ")
             ~prefix_fg:rail_rgb ~right_meta:pill_txt ~right_meta_fg:pill_fg
             ~right_meta_attrs:Attr.bold ~bg_rgb:theme.surface_2
             ~full_bleed_bg:true spans);
        push_all
          (Keeper_transcript_rows.render_tool_detail_rows ~theme ~lang:model.lang ~width sections))
      (Chat_tool_groups.stream_tool_groups ~tools_mode buf.tools);
  (* 3. Live Assistant Text Delta *)
  if sp.show_text then begin
    let fg = theme.text_secondary in
    let label = match sp.show_runtime_meta with
      | Some runtime -> "@" ^ keeper_name ^ " · " ^ runtime
      | None -> "@" ^ keeper_name
    in
    push
      (Keeper_transcript_rows.single_span_row ~prefix:(Glyph.to_utf8 Glyph.Live_healthy ^ " ") ~prefix_fg:fg
         ~prefix_attrs:Attr.bold ~text:label
         ~text_fg:theme.text_bright ~attrs:Attr.bold
         ~bg_rgb:base_bg ());
    push_all
      (Keeper_transcript_rows.markdown_rows ~theme ~width ~prefix:"  " ~cont_prefix:"  " ~prefix_fg:fg
         ~bg_rgb:base_bg buf.text)
  end;
  (* 3b. Live Streamed Images / Attachments (KEEPER_ATTACHMENT & KEEPER_MEDIA_DELTA) *)
  if sp.show_attachments then begin
    let height =
      Chat_media.retained_image_height ~model ~keeper:keeper_name ~width
    in
    let media_rows =
      Chat_media.retained_image_rows ~theme ~lang:model.lang ~width ~height
        ~document_pages:model.fleet.document_pages buf.attachments
      |> List.map (fun (line : Markdown.rendered_line) ->
             Keeper_transcript_rows.make_row ~prefix:"  " ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
               ?image_part:line.image_part line.spans)
    in
    push_all media_rows
  end;
  (* 4. Explicit Stream Error (Coral left rail, non-italic Bold) *)
  (match sp.show_error with
  | Some err ->
      push
        (Keeper_transcript_rows.single_span_row ~rail_rgb:theme.status_critical
           ~prefix:(Glyph.to_utf8 Glyph.Live_failing ^ " ")
           ~prefix_fg:theme.status_critical ~prefix_attrs:Attr.bold
           ~text:
             (Ops_common.say model ~ko:("스트림 오류: " ^ err)
                ~en:("Stream error: " ^ err))
           ~text_fg:theme.status_critical ~bg_rgb:base_bg ~attrs:Attr.bold ())
  | None -> ());
  List.rev !rows

(* The keys that take a message that did not go. The letters do not reach the
   chat while they are typed somewhere, and [Up] moves the cursor once something
   is written in the message box. *)
let unsent_keys ~(model : Model.t) ~keeper (tx : Drafts.pending_message) =
  let is_next =
    Option.exists
      (fun (next : Drafts.pending_message) -> String.equal next.request_id tx.request_id)
      (Drafts.newest_unsent ~keeper model.drafts)
  in
  let box_is_free =
    Drafts.is_focused model.drafts
    && (not (Drafts.has_non_empty_draft model.drafts))
    && Option.equal String.equal (Model.target_keeper model) (Some keeper)
  in
  let take_back key =
    if is_next then
      [ Ops_common.say model
          ~ko:(Printf.sprintf "[%s] 입력칸으로" key)
          ~en:(Printf.sprintf "[%s] edit again" key) ]
    else []
  in
  String.concat " · "
    (if box_is_free then take_back "↑"
     else if
       Pane_focus.is_text_capture_active model
       || Sidebar_layout.sidebar_has_focus model
     then []
     else take_back "e" @ [ Ops_common.say model ~ko:"[X] 닫기" ~en:"[X] dismiss" ])

let build_pending_tx_rows ~(theme : Theme.t) ~(model : Model.t) ~keeper ~width
    (items : Chat_transcript.pending_tx_projection list) =
  let base_bg = theme.surface_2 in
  let retained_height =
    Chat_media.retained_image_height ~model ~keeper ~width
  in
  List.concat_map
    (fun (item : Chat_transcript.pending_tx_projection) ->
      let tx = item.tx in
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
      let notice_row ?right_meta ~prefix text =
        Keeper_transcript_rows.single_span_row ~rail_rgb:state_fg ~prefix
          ~prefix_fg:state_fg ~prefix_attrs:Attr.bold ~text ~text_fg:state_fg
          ?right_meta ~right_meta_fg:theme.text_muted ~bg_rgb:theme.surface_1 ()
      in
      let notice = Chat_transcript.unsent_notice_lines ~model ~width item in
      if item.notice_only then
        let mark =
          if Drafts.equal_tx_state tx.state Drafts.No_operation_record then "·"
          else Glyph.to_utf8 Glyph.Live_failing
        in
        List.mapi
          (fun row line ->
            if row = 0 then
              notice_row ~prefix:(mark ^ " ")
                ~right_meta:(unsent_keys ~model ~keeper tx) line
            else notice_row ~prefix:"  " line)
          notice
      else
        let mode_tag =
          match tx.mode with
          | Drafts.Mode_direct -> None
          | Drafts.Mode_steer ->
              Some (Ops_common.say model ~ko:"방향 수정" ~en:"Steer")
          | Drafts.Mode_follow_up ->
              Some (Ops_common.say model ~ko:"후속" ~en:"Queue")
        in
        let raw_body =
          if String.equal (String.trim tx.body) "" && tx.attachments <> [] then
            String.concat " " (List.map Wire_attachment.format_chip tx.attachments)
          else tx.body
        in
        let pill =
          match tx.state with
          | Drafts.No_operation_record | Drafts.Failed_retryable _ ->
              unsent_keys ~model ~keeper tx
          | Drafts.Queued
          | Drafts.Sending
          | Drafts.Pending_processing
          | Drafts.Confirming_delivery
          | Drafts.Interrupting
          | Drafts.Delivered ->
              [ Option.map (Say.resolve model.lang) (Drafts.tx_state_label tx.state); mode_tag ]
              |> List.filter_map Fun.id |> String.concat " · "
        in
        let beside_pill =
          width - Chat_transcript.row_margin_cells - Grapheme.display_width pill - 2
        in
        let body_preview =
          Grapheme.truncate_to_width ~max_width:(Int.max 12 beside_pill)
            (String.map (function '\n' | '\r' -> ' ' | c -> c) raw_body)
        in
        let header =
          Keeper_transcript_rows.single_span_row ~rail_rgb:state_fg
            ~prefix:(Glyph.to_utf8 Glyph.Prompt_caret ^ " ")
            ~prefix_fg:state_fg ~prefix_attrs:Attr.bold ~text:body_preview
            ~text_fg:theme.text_primary ~right_meta:pill ~right_meta_fg:state_fg
            ~right_meta_attrs:Attr.bold ~bg_rgb:base_bg ~full_bleed_bg:true ()
        in
        let att_rows =
          if tx.attachments = [] then []
          else
            let imgs =
              List.map Wire_chat_history.retained_image_of_attachment tx.attachments
            in
            Chat_media.retained_image_rows ~theme ~lang:model.lang ~width
              ~height:retained_height
              ~document_pages:model.fleet.document_pages imgs
            |> List.map (fun (line : Markdown.rendered_line) ->
                   Keeper_transcript_rows.make_row ~rail_rgb:state_fg ~prefix:"  "
                     ~prefix_fg:theme.text_muted ~bg_rgb:base_bg
                     ?image_part:line.image_part line.spans)
        in
        (header :: List.map (fun line -> notice_row ~prefix:"  " line) notice)
        @ att_rows)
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

let format_active_turn_elapsed ~(model : Model.t) (turn : Wire_keeper_turns.active_turn) =
  format_elapsed_since ~model turn.started_at_unix

let reach_label ~(model : Model.t) = function
  | Wire_keeper_turns.Open_tool { reach = Some Wire_keeper_turns.Reach_network; _ } ->
      Some (Ops_common.say model ~ko:"외부 · 네트워크" ~en:"external · network")
  | Wire_keeper_turns.Open_tool { reach = Some Wire_keeper_turns.Reach_model_provider; _ } ->
      Some (Ops_common.say model ~ko:"외부 · 모델" ~en:"external · model")
  | Wire_keeper_turns.Open_tool { reach = Some Wire_keeper_turns.Reach_sandbox; _ } ->
      Some (Ops_common.say model ~ko:"샌드박스" ~en:"sandbox")
  | Wire_keeper_turns.Open_tool { reach = Some Wire_keeper_turns.Reach_masc_state | None; _ }
  | Wire_keeper_turns.Open_response _ ->
      None

(* RFC open-tool-carries-cohort-and-reach D4. The open work, one row each,
   with how long it has been in its current stage. Calls agent core planned
   to run at once sit under one header. A call that leaves MASC says so. *)
let build_progress_rows ~(theme : Theme.t) ~(model : Model.t) ~rail_rgb
    (turn : Wire_keeper_turns.active_turn) =
  let activity_row ~indent activity =
    let glyph, fg =
      match activity with
      | Wire_keeper_turns.Open_response
          { channel = Wire_keeper_turns.Channel_thinking | Wire_keeper_turns.Channel_prefill _; _ } ->
          (Glyph.Ai_spark, theme.status_ai)
      | Wire_keeper_turns.Open_response
          { channel = Wire_keeper_turns.Channel_text | Wire_keeper_turns.Channel_none; _ } ->
          (Glyph.Live_working, theme.status_active)
      | Wire_keeper_turns.Open_tool _ -> (Glyph.Tool_square, theme.status_active)
    in
    let phrase = Say.resolve model.lang (Fleet_live_state.open_activity_phrase activity) in
    let text =
      match reach_label ~model activity with
      | Some label -> phrase ^ "  · " ^ label
      | None -> phrase
    in
    let text_fg =
      match activity with
      | Wire_keeper_turns.Open_tool { reach = Some (Wire_keeper_turns.Reach_network | Wire_keeper_turns.Reach_model_provider); _ } ->
          theme.status_attention
      | Wire_keeper_turns.Open_tool
          { reach = Some (Wire_keeper_turns.Reach_masc_state | Wire_keeper_turns.Reach_sandbox) | None; _ }
      | Wire_keeper_turns.Open_response _ ->
          theme.text_secondary
    in
    Keeper_transcript_rows.single_span_row ~rail_rgb
      ~prefix:(indent ^ Glyph.to_utf8 glyph ^ " ")
      ~prefix_fg:fg ~text ~text_fg
      ?right_meta:
        (format_elapsed_since ~model (Fleet_live_state.open_activity_since activity))
      ~right_meta_fg:theme.text_muted ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()
  in
  match turn.preview with
  | Some { Wire_keeper_turns.open_activities = Some (_ :: _ as activities); _ } ->
      List.concat_map
        (function
          | Chat_tool_groups.Progress_single activity -> [ activity_row ~indent:"  " activity ]
          | Chat_tool_groups.Progress_batch { size; members } ->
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
                Keeper_transcript_rows.single_span_row ~rail_rgb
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
        (Chat_tool_groups.progress_pieces activities)
  | Some { Wire_keeper_turns.open_activities = Some [] | None; _ } | None -> []

let short_turn_ref_tag (turn : Wire_keeper_turns.active_turn) =
  match turn.turn_ref with
  | None -> None
  | Some tr -> (
      match String.rindex_opt tr '#' with
      | Some idx when idx + 1 < String.length tr ->
          Some (String.sub tr idx (String.length tr - idx))
      | Some _ | None -> None)

let build_active_turn_rows ~(theme : Theme.t) ~(model : Model.t) ~keeper ~width
    (turn : Wire_keeper_turns.active_turn) =
  let is_failed =
    match turn.preview with
    | Some { activity = Wire_keeper_turns.Preview_failed; _ } -> true
    | Some
        {
          activity =
            ( Wire_keeper_turns.Preview_preparing
            | Wire_keeper_turns.Preview_waiting
            | Wire_keeper_turns.Preview_streaming
            | Wire_keeper_turns.Preview_tool_observed );
          _;
        }
    | None ->
        false
  in
  let rail_rgb =
    if is_failed then theme.status_attention else theme.status_active
  in
  let tail_rows =
    match Chat_live_phase.active_turn_preview_tail turn with
    | None -> []
    | Some tail ->
        let snippet =
          "… "
          ^ Grapheme.truncate_to_width ~max_width:(Int.max 10 (width - 8)) tail
        in
        [
          Keeper_transcript_rows.single_span_row ~rail_rgb ~prefix:"  " ~prefix_fg:rail_rgb
            ~text:snippet ~text_fg:theme.text_secondary ~attrs:Attr.italic
            ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ();
        ]
  in
  (* The open work shows while the turn runs, whether or not the header
     above it does: the status strip names one thing, these rows name each. *)
  let progress_rows = build_progress_rows ~theme ~model ~rail_rgb turn in
  if not (Chat_live_phase.show_active_turn_summary ~model ~keeper turn) then
    progress_rows @ tail_rows
  else
    let summary =
      Printf.sprintf "%s · %s"
        (Ops_common.say model ~ko:"현재 작업" ~en:"Active turn")
        (Say.resolve model.lang
           (Chat_live_phase.active_turn_detail_summary
              ~open_work_rendered:(not (List.is_empty progress_rows)) turn))
    in
    let hdr_text =
      Grapheme.truncate_to_width ~max_width:(Int.max 12 (width - 24)) summary
    in
    let right_meta =
      match model.fleet.chat_origin_mode with
      | Fleet_state.Display_origin_bare ->
          if is_failed then Ops_common.say model ~ko:"시도 실패" ~en:"failed"
          else Ops_common.say model ~ko:"진행 중" ~en:"running"
      | Fleet_state.Display_origin_inline | Fleet_state.Display_origin_row -> (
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
      Keeper_transcript_rows.single_span_row ~rail_rgb
        ~prefix:(Glyph.to_utf8 Glyph.Live_working ^ " ")
        ~prefix_fg:rail_rgb ~prefix_attrs:Attr.bold ~text:hdr_text
        ~text_fg:theme.text_bright ~attrs:Attr.bold ~right_meta
        ~right_meta_fg:rail_rgb ~right_meta_attrs:Attr.italic
        ~bg_rgb:theme.surface_2 ~full_bleed_bg:true ()
    in
    (hdr_row :: progress_rows) @ tail_rows
