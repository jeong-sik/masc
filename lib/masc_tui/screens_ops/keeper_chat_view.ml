open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let render_empty_chat_context grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~name ~hist_obs
    (keeper_opt : Wire_keepers_roster.keeper_summary option) =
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
          let company_s, status_s =
            match keeper_opt with
            | Some k ->
                let g, _, slbl =
                  Ops_common.keeper_live_status ~has_attention:has_attn k
                in
                ( k.company
                , Glyph.to_utf8 g ^ " " ^ Say.resolve model.lang slbl )
            | None ->
                let dash = Glyph.to_utf8 Glyph.Missing_absent in
                (dash, Glyph.to_utf8 Glyph.Live_idle ^ " " ^ dash)
          in
          (* Calm 2-3 row empty chat context *)
          if !y < bot then begin
            let hdr_left = Printf.sprintf "@%s  %s" name status_s in
            let adv =
              Ops_common.put_line ~clip:panel grid ~x:panel.x ~y:!y
                ~max_w:panel.w ~style:(Typography.anchor ~bg theme) hdr_left
            in
            let sub = "  " ^ company_s in
            if panel.w - adv >= 6 then
              ignore
                (Ops_common.put_line ~clip:panel grid ~x:(panel.x + adv) ~y:!y
                   ~max_w:(panel.w - adv) ~style:(Typography.whisper ~bg theme)
                   sub);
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
                Card.draw_left_rail ~bg ~tone grid ~x:panel.x ~y:!y ~h:1 ~theme;
                ignore
                  (Ops_common.put_line ~clip:panel grid ~x:(panel.x + 2) ~y:!y
                     ~max_w:(Int.max 0 (panel.w - 2))
                     ~style:(Typography.status ~bg ~bold:true theme tone)
                     label)
            | Observed.Loading _ -> ()
            | Observed.Value _ | Observed.Absent | Observed.Unreported ->
                ignore
                  (Ops_common.put_line ~clip:panel grid ~x:panel.x ~y:!y
                     ~max_w:panel.w ~style:(Typography.whisper ~bg theme)
                     (Ops_common.say model
                        ~ko:"아직 대화 이력이 없습니다 · [i] 키로 대화를 시작하세요."
                        ~en:"No conversation history yet · press [i] to start chatting.")));
            incr y
          end

let draw_keeper_status_strip grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~activity =
  if not (Rect.is_empty rect) then begin
    let bg = Color.of_rgb theme.surface_1 in
    let activity =
      Option.map
        (Composer.activity_runs ~theme ~bg ~lang:model.lang
           ~animate:(not (Chat_live_phase.reduce_motion model)))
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
      let layout = Keeper_history_rows.history_layout_of ~model ~keeper_name:name ~width:prose_w in
      match history_rows with
      | Some kept -> Keeper_history_rows.History_rows.rows kept ~layout ~messages:msgs
      | None -> Keeper_history_rows.build_history_rows ~layout msgs
    in
    let hist_obs =
      match Fleet_state.String_map.find_opt name model.fleet.chat_histories with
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
                  Keeper_live_turn_rows.build_active_turn_rows ~theme ~model ~keeper:name
                    ~width:prose_w turn
              | Chat_transcript.Section_pending items ->
                  Keeper_live_turn_rows.build_pending_tx_rows ~theme ~model ~keeper:name ~width:prose_w
                    items
              | Chat_transcript.Section_stream sp ->
                  Keeper_live_turn_rows.build_stream_rows ~theme ~model ~keeper_name:name
                    ~width:prose_w sp
            in
            if sec_rows = [] then (first, acc)
            else
              let with_sep =
                if first then sec_rows
                else Keeper_transcript_rows.blank_row ~bg_rgb:theme.surface_1 :: sec_rows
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
                Keeper_history_rows.history_layout_of ~model ~keeper_name:name ~width:prose_w
              in
              match history_rows with
              | Some kept -> Keeper_history_rows.History_rows.rows_array kept ~layout ~messages:msgs
              | None -> Array.of_list (Keeper_history_rows.build_history_rows ~layout msgs))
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
      Keeper_transcript_rows.draw_transcript_rows_arr grid ~rect:body_rect ~theme ~pad_x
        ~scroll:model.fleet.chat_scroll_offset all_rows_arr;
      let win =
        Keeper_transcript_rows.scroll_window ~total:total_r ~rect_h:body_rect.h
          ~scroll:model.fleet.chat_scroll_offset
      in
      if body_rect.h >= 2 && win.hidden_below > 0 then begin
        let cue_y = Rect.bottom body_rect - 1 in
        let cue_r =
          Rect.make ~x:body_rect.x ~y:cue_y ~w:body_rect.w ~h:1
        in
        let cue_bg = Color.of_rgb theme.surface_2 in
        Cell_grid.fill_rect ~clip:body_rect grid ~rect:cue_r
          ~style:(Typography.accent ~bg:cue_bg ~bold:true theme) ();
        let cue_txt =
          Ops_common.say model
            ~ko:(Printf.sprintf "↓ 아래 %d줄 · [End] 최신 따라가기" win.hidden_below)
            ~en:(Printf.sprintf "↓ %d lines below · [End] Follow" win.hidden_below)
        in
        ignore
          (Ops_common.put_line ~clip:cue_r grid ~x:(body_rect.x + pad_x)
             ~y:cue_y ~max_w:(Int.max 0 (body_rect.w - (2 * pad_x)))
             ~style:(Typography.accent ~bg:cue_bg ~bold:true theme) cue_txt)
      end
    end;
    if status_h = 1 then
      draw_keeper_status_strip grid ~rect:status_rect ~theme ~model ~activity
