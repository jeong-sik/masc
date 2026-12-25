open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui

let markdown_body_lines ~theme ~width ~rail_present ~prefix ?(embeds = []) text =
  let rail_w = if rail_present then 2 else 0 in
  let body_w = Int.max 10 (width - rail_w - Grapheme.display_width prefix) in
  let rewritten = Chat_tool_output.rewrite_masc_links_for_markdown text in
  Markdown.render_lines ~theme ~width:body_w ~osc8:true ~embeds rewritten

type stream_projection = {
  buf : Fleet_state.chat_stream_buffer;
  show_runtime_meta : string option;
  show_retry : string option;
  show_checkpoint : string option;
  show_protocol_warning : string option;
  show_thinking : bool;
  show_tools : bool;
  show_text : bool;
  show_attachments : bool;
  show_error : string option;
}

type pending_tx_projection = {
  tx : Drafts.pending_message;
  notice_only : bool;
}

type transcript_section =
  | Section_history of Wire_chat_history.chat_message list
  | Section_active_turn of Wire_keeper_turns.active_turn
  | Section_pending of pending_tx_projection list
  | Section_stream of stream_projection

let project_transcript ~(model : Model.t) ~keeper =
  let hist_msgs = Chat_live_phase.history_msgs_for_keeper ~model ~keeper in
  let all_pending = Drafts.pending_txs_for_keeper ~keeper model.drafts in
  let visible_indexed =
    all_pending
    |> List.mapi (fun idx (tx : Drafts.pending_message) ->
           let op_id = Option.value tx.operation_id ~default:tx.request_id in
           match tx.state with
           | Drafts.Delivered ->
               if Chat_live_phase.has_persisted_user_for_op hist_msgs op_id ~body:tx.body then None
               else Some (idx, { tx; notice_only = false })
           | Drafts.No_operation_record ->
               Some (idx, { tx; notice_only = Chat_live_phase.has_persisted_user_for_op hist_msgs op_id ~body:tx.body })
           | Drafts.Failed_retryable _ ->
               if Chat_live_phase.has_persisted_failure_for_op hist_msgs op_id then None
               else
                 let user_in_hist =
                   Chat_live_phase.has_persisted_user_for_op hist_msgs op_id ~body:tx.body
                 in
                 Some (idx, { tx; notice_only = user_in_hist })
           | Drafts.Queued
           | Drafts.Sending
           | Drafts.Pending_processing
           | Drafts.Confirming_delivery
           | Drafts.Interrupting ->
               if Chat_live_phase.has_persisted_user_for_op hist_msgs op_id ~body:tx.body
               then None
               else Some (idx, { tx; notice_only = false }))
    |> List.filter_map Fun.id
  in
  let stream_opt =
    match Fleet_state.String_map.find_opt keeper model.fleet.chat_streams with
    | None -> None
    | Some buf ->
        if (not buf.active) && Chat_live_phase.stream_reply_already_persisted hist_msgs buf then
          None
        else
          let show_runtime_meta =
            if not buf.active then None
            else
              match (buf.active_runtime_id, buf.attempt_index) with
              | Some rid, Some idx when idx > 1 ->
                  Some (Printf.sprintf "%s (attempt #%d)" rid idx)
              | Some rid, Some _ | Some rid, None -> Some rid
              | None, Some idx when idx > 1 ->
                  Some (Printf.sprintf "attempt #%d" idx)
              | None, (Some _ | None) -> None
          in
          let show_retry = if buf.active then buf.retry_notice else None in
          let show_checkpoint = buf.checkpoint_notice in
          let show_protocol_warning = buf.protocol_warning in
          let show_thinking =
            (not (String.equal (String.trim buf.thinking) ""))
            &&
            match model.fleet.chat_thinking_mode with
            | Fleet_state.Thinking_hidden -> false
            | Fleet_state.Thinking_folded | Fleet_state.Thinking_full -> true
          in
          let show_tools = buf.tools <> [] in
          (* A request that waits for an approval keeps its stream open, so its
             tools and notices stay here while its words are already a row. *)
          let show_text =
            (not (String.equal (String.trim buf.text) ""))
            && not (Chat_live_phase.waiting_words_already_persisted hist_msgs buf)
          in
          let show_attachments = buf.attachments <> [] in
          let show_error =
            match buf.last_error with
            | None -> None
            | Some err ->
                let matched_by_pending =
                  List.exists
                    (fun (_, p) ->
                      String.equal p.tx.request_id buf.request_id
                      &&
                      match p.tx.state with
                      | Drafts.No_operation_record | Drafts.Failed_retryable _ -> true
                      | Drafts.Queued
                      | Drafts.Sending
                      | Drafts.Pending_processing
                      | Drafts.Confirming_delivery
                      | Drafts.Interrupting
                      | Drafts.Delivered ->
                          false)
                    visible_indexed
                in
                let superseded =
                  (not buf.active)
                  &&
                  match Drafts.active_tx_for_keeper ~keeper model.drafts with
                  | Some active_tx
                    when not (String.equal active_tx.request_id buf.request_id) ->
                      true
                  | Some _ | None -> false
                in
                if matched_by_pending || superseded then None else Some err
          in
          if
            Option.is_none show_retry && Option.is_none show_checkpoint
            && Option.is_none show_protocol_warning
            && (not show_thinking) && (not show_tools) && (not show_text)
            && (not show_attachments)
            && Option.is_none show_error
          then None
          else
            Some
              {
                buf;
                show_runtime_meta;
                show_retry;
                show_checkpoint;
                show_protocol_warning;
                show_thinking;
                show_tools;
                show_text;
                show_attachments;
                show_error;
              }
  in
  let add_if_nonempty sec acc =
    match sec with
    | Section_history [] | Section_pending [] -> acc
    | Section_history (_ :: _)
    | Section_active_turn _
    | Section_pending (_ :: _)
    | Section_stream _ ->
        sec :: acc
  in
  let active_turn_opt = Chat_live_phase.active_turn_for_progress ~model ~keeper in
  let is_waiting_behind_turn (p : pending_tx_projection) =
    match p.tx.state with
    | Drafts.Queued -> true
    | Drafts.Sending ->
        Drafts.equal_delivery_mode p.tx.mode Drafts.Mode_follow_up
    | Drafts.Pending_processing
    | Drafts.Confirming_delivery
    | Drafts.Interrupting
    | Drafts.Delivered
    | Drafts.No_operation_record
    | Drafts.Failed_retryable _ ->
        false
  in
  let add_pending_with_turn acc indexed =
    match active_turn_opt with
    | None -> acc |> add_if_nonempty (Section_pending (List.map snd indexed))
    | Some turn ->
        let before_turn, after_turn =
          List.partition
            (fun (_, p) -> not (is_waiting_behind_turn p))
            indexed
        in
        acc
        |> add_if_nonempty (Section_pending (List.map snd before_turn))
        |> add_if_nonempty (Section_active_turn turn)
        |> add_if_nonempty (Section_pending (List.map snd after_turn))
  in
  let sections_rev =
    match stream_opt with
    | None ->
        []
        |> add_if_nonempty (Section_history hist_msgs)
        |> fun acc -> add_pending_with_turn acc visible_indexed
    | Some sp ->
        let buf_idx_opt =
          Drafts.tx_position_for_keeper ~keeper ~request_id:sp.buf.request_id
            model.drafts
        in
        let before_stream, after_stream_indexed =
          match buf_idx_opt with
          | Some buf_idx ->
              let b, a =
                List.partition (fun (idx, _) -> idx <= buf_idx) visible_indexed
              in
              (List.map snd b, a)
          | None -> ([], visible_indexed)
        in
        let base =
          []
          |> add_if_nonempty (Section_history hist_msgs)
          |> add_if_nonempty (Section_pending before_stream)
          |> add_if_nonempty (Section_stream sp)
        in
        if sp.buf.active then
          base
          |> add_if_nonempty
               (Section_pending (List.map snd after_stream_indexed))
        else add_pending_with_turn base after_stream_indexed
  in
  List.rev sections_rev

type viewport_geometry = {
  body_h : int;
  prose_w : int;
}

let model_breakpoint_of_layout = function
  | Layout.Wide -> Model.Wide
  | Layout.Standard -> Model.Standard
  | Layout.Compact -> Model.Compact
  | Layout.Micro -> Model.Micro

let voice_state_of_drafts (drafts : Drafts.t) =
  match drafts.voice with
  | Drafts.Voice_off | Drafts.Voice_error _ ->
      Composer.Voice_off
  | Drafts.Voice_recording { levels; elapsed_s; _ } ->
      Composer.Voice_recording { levels = Array.of_list levels; elapsed_s }
  | Drafts.Voice_transcribing -> Composer.Voice_transcribing

let keeper_content_rect_size ~embedded ~(model : Model.t) =
  let cols = Int.max 0 model.viewport.cols in
  let rows = Int.max 0 model.viewport.rows in
  let breakpoint = Layout.classify_viewport ~cols ~rows in
  let top_h = (if rows >= 1 then 1 else 0) + (if rows >= 5 then 1 else 0) in
  let footer_h = if rows >= 2 then 1 else 0 in
  let sized_model =
    {
      model with
      viewport = { cols; rows };
      breakpoint = model_breakpoint_of_layout breakpoint;
    }
  in
  let comp_mode = Model.composer_mode sized_model in
  let comp_h_raw =
    match comp_mode with
    | Model.Auto_folded_pill -> 0
    | Model.Collapsed_bar -> 1
    | Model.Expanded_multiline ->
        let max_h = Int.max 2 (Int.min 6 (rows / 4)) in
        let draft = Drafts.current_draft sized_model.drafts in
        let keeper =
          match sized_model.drafts.active_keeper with
          | Some k when not (String.equal (String.trim k) "") -> String.trim k
          | Some _ | None -> (
              match Model.selected_keeper_name sized_model with
              | Some name -> name
              | None -> Drafts.target_keeper_key sized_model.drafts)
        in
        let phase = Chat_live_phase.live_chat_phase ~model:sized_model ~keeper in
        let comp_st : Composer.state =
          {
            target_keeper = keeper;
            draft = draft.text;
            cursor = draft.cursor;
            focused = Drafts.is_focused sized_model.drafts;
            pending_tx = Chat_live_phase.composer_pending_tx_of_phase phase;
            voice = voice_state_of_drafts sized_model.drafts;
            popup = Composer.Popup_none;
            draft_count_other_keepers =
              Drafts.other_keepers_draft_count sized_model.drafts;
            attachments = List.map Wire_attachment.format_chip draft.attachments;
            uploading_count = draft.uploading_count;
          }
        in
        Composer.desired_height ~breakpoint ~max_height:max_h comp_st
  in
  let has_approval = Option.is_some (Fast_approval_strip.fast_approval_strip_item model) in
  let avail_after_top_footer = Int.max 0 (rows - top_h - footer_h) in
  let comp_h = Int.min comp_h_raw (Int.max 0 (avail_after_top_footer - 3)) in
  let approval_h =
    if has_approval && avail_after_top_footer - comp_h >= 4 then 1 else 0
  in
  let footer_sep_h =
    if
      Layout.equal_breakpoint breakpoint Layout.Wide
      && rows >= 36
      && avail_after_top_footer - comp_h - approval_h >= 24
    then 1
    else 0
  in
  let approval_y = rows - footer_h - footer_sep_h - comp_h - approval_h in
  let body_outer_h = Int.max 0 (approval_y - top_h) in
  let full_body =
    Layout.inset_body breakpoint
      (Rect.make ~x:0 ~y:top_h ~w:cols ~h:body_outer_h)
  in
  let body_outer =
    let sw = Sidebar_layout.effective_sidebar_width sized_model in
    if Sidebar_layout.sidebar_docked sized_model && full_body.w >= sw + 20 then
      let gap = Sidebar_layout.sidebar_gap in
      Rect.make ~x:(full_body.x + sw + gap) ~y:full_body.y
        ~w:(Int.max 0 (full_body.w - sw - gap))
        ~h:full_body.h
    else full_body
  in
  let target_rect =
    if
      embedded && Model.uses_keeper_split ~width:body_outer.w sized_model
    then
      let split_gap = Layout.card_gap_x breakpoint in
      let left_w =
        Sidebar_layout.keeper_split_left_width ~total_w:body_outer.w ~gap:split_gap
          sized_model
      in
      match
        Layout.split_h_bp breakpoint body_outer
          [ Layout.Fixed left_w; Layout.Flex 1 ]
      with
      | [ _; right_rect ] -> right_rect
      | _ -> body_outer
    else body_outer
  in
  (* Card.draw removes 1 cell border on each side when w >= 2 && h >= 2 *)
  let card_inner_w =
    if target_rect.w >= 2 && target_rect.h >= 2 then target_rect.w - 2 else 0
  in
  let card_inner_h =
    if target_rect.w >= 2 && target_rect.h >= 2 then target_rect.h - 2 else 0
  in
  let has_keeper =
    Option.is_some (Fleet_roster.selected_keeper_summary model.fleet)
  in
  let hero_h =
    Keeper_banner.keeper_hero_height ~embedded ~tab:model.fleet.keeper_dive_tab
      ~has_keeper ~inner_h:card_inner_h
  in
  let after_hero_h = card_inner_h - hero_h in
  let raw_content_h = after_hero_h in
  let active_name_opt = Model.selected_keeper_name model in
  let banner_h =
    match active_name_opt with
    | Some name ->
        Keeper_banner.keeper_diagnostic_banner_height ~name ~avail_h:raw_content_h model
    | None -> 0
  in
  (card_inner_w, Int.max 0 (raw_content_h - banner_h))

(* The prose column fills the card; text wraps at the card's inner edge. *)
let prose_width ~content_w = Int.max 16 content_w

let chat_viewport_geometry_for ~embedded ~(model : Model.t) =
  let cols = Int.max 0 model.viewport.cols in
  let rows = Int.max 0 model.viewport.rows in
  let breakpoint = Layout.classify_viewport ~cols ~rows in
  let card_inner_w, card_inner_h = keeper_content_rect_size ~embedded ~model in
  (* render_chat_tab reserves 1 bottom status strip when card_inner_h >= 2 *)
  let status_h = if card_inner_h >= 2 then 1 else 0 in
  let body_h = Int.max 1 (Int.max 0 (card_inner_h - status_h)) in
  let pad_x =
    if card_inner_w < 20 then 0
    else if card_inner_w < 44 then 1
    else Layout.card_pad_x breakpoint
  in
  let prose_w = prose_width ~content_w:(card_inner_w - (2 * pad_x)) in
  { body_h; prose_w }

let chat_viewport_geometry ~(model : Model.t) =
  chat_viewport_geometry_for ~embedded:false ~model

let count_markdown_rows ~theme ~width ~rail_present ~prefix ?(embeds = []) text =
  let lines =
    markdown_body_lines ~theme ~width ~rail_present ~prefix ~embeds text
  in
  Int.max 1 (List.length lines)

let count_transcript_rows ~(model : Model.t) ~keeper ~width =
  let theme = Theme.of_preset model.theme_preset in
  let origin_mode =
    match model.fleet.chat_origin_mode with
    | Fleet_state.Display_origin_inline ->
        if width < 56 then Fleet_state.Display_origin_row
        else Fleet_state.Display_origin_inline
    | Fleet_state.Display_origin_bare -> Fleet_state.Display_origin_bare
    | Fleet_state.Display_origin_row -> Fleet_state.Display_origin_row
  in
  let tools_mode = Chat_tool_groups.tools_mode model in
  let expanded_tools =
    match tools_mode with
    | Slash.Tools_compact -> false
    | Slash.Tools_results | Slash.Tools_full -> true
  in
  let keeper_state =
    Keeper_context_store.get_keeper ~keeper model.keeper_context
  in
  let inline_user_prefix =
    Printf.sprintf "00:00 %s " (Glyph.to_utf8 Glyph.Prompt_caret)
  in
  let inline_asst_prefix =
    Printf.sprintf "00:00 %s " (Glyph.to_utf8 Glyph.Live_healthy)
  in
  let cut_replies = Fleet_transcript_view.cut_replies_by_row ~keeper model.fleet in
  let retained_height = Chat_media.retained_image_height ~model ~keeper ~width in
  let count_trace_tools steps =
    match steps with
    | [] -> 0
    | _ :: _ when not expanded_tools -> 1
    | _ :: _ ->
        List.fold_left
          (fun acc (step : Wire_chat_history.trace_tool_step) ->
            let tool_running =
              match step.status with
              | Some Wire_chat_history.Trace_tool_pending -> true
              | Some (Wire_chat_history.Trace_tool_ok | Wire_chat_history.Trace_tool_err)
              | None ->
                  false
            in
            let sections =
              Chat_tool_groups.project_tool_details ~tools_mode ~args:step.args
                ~inline_result:step.result ~execution_id:step.execution_id
                ~tool_running ~keeper_state
            in
            acc + 1 + Chat_tool_groups.count_tool_detail_rows ~theme ~width sections)
          0 steps
  in
  let count_history hist_msgs =
    let _, total =
      List.fold_left
        (fun (first, acc) item ->
          let spacing = if first then 0 else 1 in
          match item with
          | Chat_tool_groups.Grouped _ -> (false, acc + spacing + 1)
          | Chat_tool_groups.Single (msg : Wire_chat_history.chat_message) ->
          let doc_embeds, remaining_media =
            match msg.role with
            | Wire_chat_history.Role_tool -> ([], msg.retained_images)
            | Wire_chat_history.Role_user | Wire_chat_history.Role_peer _
            | Wire_chat_history.Role_assistant | Wire_chat_history.Role_system
            | Wire_chat_history.Role_approval _
            | Wire_chat_history.Role_request_failure ->
                Chat_media.document_embeds_for_message ~lang:model.lang
                  ~height:retained_height
                  ~document_pages:model.fleet.document_pages
                  ~content:msg.content msg.retained_images
          in
          let msg_r =
            match msg.role with
            | Wire_chat_history.Role_user ->
                let hdr =
                  match origin_mode with
                  | Fleet_state.Display_origin_inline -> 0
                  | Fleet_state.Display_origin_bare
                  | Fleet_state.Display_origin_row ->
                      1
                in
                let prefix =
                  match origin_mode with
                  | Fleet_state.Display_origin_inline -> inline_user_prefix
                  | Fleet_state.Display_origin_bare
                  | Fleet_state.Display_origin_row ->
                      "  "
                in
                hdr
                + count_markdown_rows ~theme ~width ~rail_present:true ~prefix
                    ~embeds:doc_embeds msg.content
            | Wire_chat_history.Role_peer _ ->
                (* Keeper_dive names the author on a header row in every
                   origin mode and draws the body with a rail and "  ". *)
                1
                + count_markdown_rows ~theme ~width ~rail_present:true
                    ~prefix:"  " ~embeds:doc_embeds msg.content
            | Wire_chat_history.Role_assistant ->
                let hdr =
                  match origin_mode with
                  | Fleet_state.Display_origin_inline -> 0
                  | Fleet_state.Display_origin_bare
                  | Fleet_state.Display_origin_row ->
                      1
                in
                let prefix =
                  match origin_mode with
                  | Fleet_state.Display_origin_inline -> inline_asst_prefix
                  | Fleet_state.Display_origin_bare
                  | Fleet_state.Display_origin_row ->
                      "  "
                in
                let rail_present =
                  match origin_mode with
                  | Fleet_state.Display_origin_row -> true
                  | Fleet_state.Display_origin_bare
                  | Fleet_state.Display_origin_inline ->
                      false
                in
                let think_r =
                  Chat_tool_groups.count_history_thinking_rows ~theme
                    ~mode:model.fleet.chat_thinking_mode ~width msg.thinking
                in
                let trace_r = count_trace_tools msg.trace_tools in
                think_r + trace_r + hdr
                + count_markdown_rows ~theme ~width ~rail_present ~prefix
                    ~embeds:doc_embeds msg.content
            | Wire_chat_history.Role_approval _ -> 1
            | Wire_chat_history.Role_system ->
                1
                + count_markdown_rows ~theme ~width ~rail_present:true
                    ~prefix:"  " ~embeds:doc_embeds msg.content
            | Wire_chat_history.Role_tool ->
                let inline_result, tool_running =
                  match msg.tool_meta with
                  | Some m ->
                      ( m.result
                      , match m.status with
                        | Some Wire_chat_history.Trace_tool_pending -> true
                        | Some
                            (Wire_chat_history.Trace_tool_ok | Wire_chat_history.Trace_tool_err)
                        | None ->
                            false )
                  | None -> (None, false)
                in
                let sections =
                  Chat_tool_groups.project_tool_details ~tools_mode ~args:(Some msg.content)
                    ~inline_result ~execution_id:msg.execution_id ~tool_running
                    ~keeper_state
                in
                1 + Chat_tool_groups.count_tool_detail_rows ~theme ~width sections
            | Wire_chat_history.Role_request_failure ->
                let cut_reply_r =
                  match Fleet_state.String_map.find_opt msg.id cut_replies with
                  | Some text ->
                      1
                      + count_markdown_rows ~theme ~width ~rail_present:true
                          ~prefix:"  " text
                  | None -> 0
                in
                1
                + count_markdown_rows ~theme ~width ~rail_present:true
                    ~prefix:"  " ~embeds:doc_embeds msg.content
                + cut_reply_r
          in
          let media_r =
            List.fold_left
              (fun sum img ->
                sum + Chat_media.retained_item_row_count ~height:retained_height img)
              0 remaining_media
          in
          (false, acc + spacing + msg_r + media_r))
        (true, 0) (Chat_tool_groups.history_tool_groups ~tools_mode hist_msgs)
    in
    total
  in
  let count_stream (sp : stream_projection) =
    let buf = sp.buf in
    let think_r =
      if not sp.show_thinking then 0
      else
        match model.fleet.chat_thinking_mode with
        | Fleet_state.Thinking_hidden -> 0
        | Fleet_state.Thinking_folded -> 1
        | Fleet_state.Thinking_full ->
            1
            + List.length
                (Chat_tool_output.thinking_body_lines ~theme ~width buf.thinking)
    in
    let tools_r =
      if not sp.show_tools then 0
      else
        List.fold_left
          (fun acc -> function
            | Chat_tool_groups.Grouped _ -> acc + 1
            | Chat_tool_groups.Single (tc : Fleet_state.active_tool_call) ->
                let tool_running =
                  match tc.tool_state with
                  | Fleet_state.Tool_pending
                  | Fleet_state.Tool_result_pending _ ->
                      true
                  | Fleet_state.Tool_settled | Fleet_state.Tool_unfinished ->
                      false
                in
                let sections =
                  Chat_tool_groups.project_tool_details ~tools_mode ~args:tc.args_preview
                    ~inline_result:tc.output_preview
                    ~execution_id:tc.execution_id ~tool_running ~keeper_state
                in
                acc + 1 + Chat_tool_groups.count_tool_detail_rows ~theme ~width sections)
          0 (Chat_tool_groups.stream_tool_groups ~tools_mode buf.tools)
    in
    let text_r =
      if not sp.show_text then 0
      else
        1
        + count_markdown_rows ~theme ~width ~rail_present:false ~prefix:"  "
            buf.text
    in
    let att_r =
      if not sp.show_attachments then 0
      else
        List.fold_left
          (fun sum img ->
            sum + Chat_media.retained_item_row_count ~height:retained_height img)
          0 buf.attachments
    in
    let retry_r = match sp.show_retry with Some _ -> 1 | None -> 0 in
    let ckpt_r = match sp.show_checkpoint with Some _ -> 1 | None -> 0 in
    let proto_r = match sp.show_protocol_warning with Some _ -> 1 | None -> 0 in
    let err_r = match sp.show_error with Some _ -> 1 | None -> 0 in
    retry_r + ckpt_r + proto_r + think_r + tools_r + text_r + att_r + err_r
  in
  let sections = project_transcript ~model ~keeper in
  let _, total =
    List.fold_left
      (fun (first, acc) sec ->
        let rows =
          match sec with
          | Section_history msgs -> count_history msgs
          | Section_active_turn turn ->
              let summary =
                if Chat_live_phase.show_active_turn_summary ~model ~keeper turn then 1 else 0
              in
              summary + Chat_tool_groups.progress_row_count turn
              + if Option.is_some (Chat_live_phase.active_turn_preview_tail turn) then 1 else 0
          | Section_pending txs ->
              List.fold_left
                (fun sum (item : pending_tx_projection) ->
                  let att_rows =
                    if item.notice_only then 0
                    else
                      List.fold_left
                        (fun a att ->
                          let img = Wire_chat_history.retained_image_of_attachment att in
                          a + Chat_media.retained_item_row_count ~height:retained_height img)
                        0 item.tx.attachments
                  in
                  sum + 1 + att_rows)
                0 txs
          | Section_stream sp -> count_stream sp
        in
        if rows = 0 then (first, acc)
        else
          let sep = if first then 0 else 1 in
          (false, acc + sep + rows))
      (true, 0) sections
  in
  total

let max_scroll_for_model_in ~embedded ~(model : Model.t) ~keeper =
  let { body_h; prose_w } = chat_viewport_geometry_for ~embedded ~model in
  let total = count_transcript_rows ~model ~keeper ~width:prose_w in
  Int.max 0 (total - body_h)

let max_scroll_for_model ~(model : Model.t) ~keeper =
  max_scroll_for_model_in ~embedded:false ~model ~keeper
