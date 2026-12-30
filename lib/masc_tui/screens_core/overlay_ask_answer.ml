open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- Dedicated Question/Ask Answer Modal ---------- *)

let render_study grid ~cache ~rect ~theme (model : Model.t) =
  let modal_rect = Study_layout.modal_rect ~rect in
  let view = Study_layout.layout ~modal_rect model in
  let badge = Option.map (fun text ->
    { Card.glyph = None; text; tone = Some Theme.Status_active }) view.badge in
  let hotkey =
    if view.max_scroll = 0 then "Esc"
    else Printf.sprintf "↕ %d/%d  Esc" (view.offset + 1) (view.max_scroll + 1)
  in
  let spec = { (Card.default_spec ~title:view.title) with
    focused = true; badge; hotkey = Some hotkey; footer_hint = Some view.hint }
  in
  ignore (Card.draw ~cache grid ~rect:modal_rect ~theme spec);
  let style = function
    | Study_layout.Heading -> Typography.accent ~bold:true theme
    | Prompt -> Typography.anchor theme
    | Text -> Typography.primary theme
    | Caption -> Typography.structure theme
    | Status tone -> Typography.status ~bold:true theme tone
  in
  List.iteri (fun i (kind, line) ->
    ignore (Cell_grid.put_text ~clip:view.content grid ~x:view.content.x
              ~y:(view.content.y + i) ~style:(style kind) line)) view.visible

let split_graphemes_for_caret ~max_w ~cursor text =
  let norm_text, clusters = Grapheme.segment text in
  let len = String.length norm_text in
  let target = Int.max 0 (Int.min len cursor) in
  let snap =
    List.fold_left
      (fun best (c : Grapheme.cluster) ->
        if c.end_offset <= target then c.end_offset else best)
      0 clusters
  in
  let before_clusters =
    List.filter (fun (c : Grapheme.cluster) -> c.end_offset <= snap) clusters
  in
  let full_before = String.sub norm_text 0 snap in
  let full_after = String.sub norm_text snap (len - snap) in
  if max_w <= 1 then ("", "")
  else
    let caret_budget = Int.max 0 (max_w - 1) in
    let w_before = Grapheme.display_width full_before in
    let w_after = Grapheme.display_width full_after in
    if w_before + w_after <= caret_budget then (full_before, full_after)
    else
      (* Keep cursor visible inside viewport width *)
      let max_before =
        Int.min w_before (Int.max 0 (caret_budget - Int.min 6 w_after))
      in
      let before_arr = Array.of_list before_clusters in
      let start_off = ref snap in
      let bw = ref 0 in
      let i = ref (Array.length before_arr - 1) in
      while !i >= 0 do
        let c = before_arr.(!i) in
        if !bw + c.cell_width <= max_before then begin
          start_off := c.start_offset;
          bw := !bw + c.cell_width;
          decr i
        end
        else i := -1
      done;
      let vis_before = String.sub norm_text !start_off (snap - !start_off) in
      let rem_after = Int.max 0 (caret_budget - !bw) in
      let vis_after =
        Grapheme.truncate_to_width ~ellipsis:"" ~max_width:rem_after full_after
      in
      (vis_before, vis_after)

let render_ask_answer_modal grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  match model.ask_modal with
  | None when Study_window.active model -> render_study grid ~cache ~rect ~theme model
  | None -> ()
  | Some modal ->
      let modal_r = Study_layout.modal_rect ~rect in
      if Rect.is_empty modal_r then ()
      else
        let lang = model.lang in
        let q_count = List.length modal.ask.questions in
        let live_status = Ask_modal_draft.ask_live_status model modal in
        let all_done = Ask_modal_draft.ask_modal_all_answered model modal in
        let from_addon = Option.is_some modal.lane_addon_declaration_id in
        let recovery = Study_window.recovery model in
        let title =
          if from_addon then modal.ask.keeper
          else Say.resolve lang
            (Say.make ~ko:("@" ^ modal.ask.keeper ^ " · 질문 답변")
               ~en:("@" ^ modal.ask.keeper ^ " · Answer Ask"))
        in
        let is_sending =
          modal.submitting
          || Ask_modal_draft.equal_ask_live_status live_status Model.Ask_live_in_flight
        in
        let badge_tone =
          if recovery = Checking then Theme.Status_active else match live_status with
          | Model.Ask_live_closed -> Theme.Status_critical
          | Model.Ask_live_in_flight -> Theme.Status_attention
          | Model.Ask_live_open ->
              if modal.submitting then Theme.Status_attention
              else if Option.is_some modal.error then Theme.Status_critical
              else if all_done then Theme.Status_ok
              else Theme.Status_attention
        in
        let badge_text =
          Printf.sprintf "Q %d/%d"
            (Int.min (Int.max 1 q_count) (modal.question_idx + 1))
            (Int.max 1 q_count)
        in
        let hotkey =
          if recovery = Checking then "Esc" else match live_status with
          | Model.Ask_live_closed when from_addon -> "Esc"
          | Model.Ask_live_closed ->
              Say.resolve lang
                (Say.make ~ko:"[C] 대화 · [Esc] 닫기"
                   ~en:"[C] Chat · [Esc] Close")
          | Model.Ask_live_in_flight ->
              Say.resolve lang
                (Say.make ~ko:"전송 중 · [Esc] 닫기"
                   ~en:"Sending · [Esc] Close")
          | Model.Ask_live_open when modal.submitting ->
              Say.resolve lang
                (Say.make ~ko:"전송 중 · [Esc] 닫기"
                   ~en:"Sending · [Esc] Close")
          | Model.Ask_live_open when modal.editing_free_text ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 확정 · [Esc] 선택으로"
                   ~en:"[Enter] Confirm · [Esc] Back")
          | Model.Ask_live_open when modal.study_notes <> [] ->
              Say.resolve lang
                (if modal.notes_open then Say.make ~ko:"[B] 노트 닫기 · [J/K] 읽기" ~en:"[B] Close notes · [J/K] Scroll"
                 else Say.make ~ko:"[B] 노트 열기 · [Esc] 닫기" ~en:"[B] Open notes · [Esc] Close")
          | Model.Ask_live_open when from_addon ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 확인/제출 · [Esc] 닫기" ~en:"[Enter] Confirm/Submit · [Esc] Close")
          | Model.Ask_live_open ->
              Say.resolve lang
                (Say.make ~ko:"[Enter] 확인/제출 · [C] 대화 · [Esc] 닫기"
                   ~en:"[Enter] Confirm/Submit · [C] Chat · [Esc] Close")
        in
        let footer_hint =
          if Option.is_some (Study_window.next_question model) then
            let key = "[" ^ Masc_tui_keymap.Keymap.question_key ^ "] " in
            Some (key ^ Say.resolve lang (Say.make ~ko:"다음 질문 묶음" ~en:"Next set of questions"))
          else None
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    Card.glyph = Some Glyph.Action_required;
                    text = badge_text;
                    tone = Some badge_tone;
                  };
              hotkey = Some hotkey;
              footer_hint;
              focused = true;
              elevated = true;
            }
        in
        if not (Rect.is_empty inner) then begin
          let pad_x = if inner.w >= 48 then 2 else 1 in
          let bg = Color.of_rgb theme.surface_2 in
          let pri_st = Typography.primary ~bg theme in
          let struct_st = Typography.structure ~bg theme in
          let whisper_st = Typography.whisper ~bg theme in
          let acc_st = Typography.accent ~bg ~bold:true theme in
          let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
          let attn_st =
            Typography.status ~bg ~bold:true theme Theme.Status_attention
          in
          let crit_st =
            Typography.status ~bg ~bold:true theme Theme.Status_critical
          in
          let content_w = Int.max 0 (inner.w - (2 * pad_x)) in
          let x0 = inner.x + pad_x in
          let y = ref inner.y in
          let bot = Rect.bottom inner in
          (* 1. Honest Live Status / Submitting / Error Banner *)
          let draw_banner ~tone msg =
            if !y < bot then begin
              let br = Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:1 in
              let b_bg = Color.of_rgb theme.surface_1 in
              Cell_grid.fill_rect ~clip:br grid ~rect:br
                ~style:(Typography.primary ~bg:b_bg theme) ();
              ignore
                (Cell_grid.put_text ~clip:br grid ~x:x0 ~y:!y
                   ~style:(Typography.status ~bg:b_bg ~bold:true theme tone)
                   (Grapheme.truncate_to_width ~max_width:content_w msg));
              incr y
            end
          in
          (match recovery with
          | Checking ->
              draw_banner ~tone:Theme.Status_active
                (Say.resolve lang (Say.make ~ko:"이 퀴즈의 답안 기록을 확인 중입니다."
                                     ~en:"Checking the recorded answer for this quiz."))
          | Check_record ->
              let key = "[" ^ Masc_tui_keymap.Keymap.review_key ^ "] " in
              let check = Say.resolve lang (Say.make ~ko:"이 퀴즈 기록 확인" ~en:"Check this quiz") in
              let reason = match modal.error with
                | Some message -> Chat_secrets.scrub_secrets_in_text (Say.resolve lang message)
                | None -> Say.resolve lang (Say.make ~ko:"종료된 퀴즈" ~en:"Quiz closed")
              in
              draw_banner ~tone:Theme.Status_attention (key ^ check ^ " · " ^ reason)
          | Unavailable -> match live_status with
          | Model.Ask_live_closed ->
              draw_banner ~tone:Theme.Status_critical
                (Say.resolve lang
                   (Say.make
                      ~ko:"⊘ 이미 응답되었거나 철회된 질문입니다 — 제출 비활성화"
                      ~en:"⊘ This Ask was already answered or withdrawn — submission disabled"))
          | Model.Ask_live_in_flight ->
              draw_banner ~tone:Theme.Status_attention
                (Say.resolve lang
                   (Say.make ~ko:"… 응답 전송 중입니다..."
                      ~en:"… Submission in flight..."))
          | Model.Ask_live_open when modal.submitting ->
              draw_banner ~tone:Theme.Status_attention
                (Say.resolve lang
                   (Say.make ~ko:"… 응답 전송 중입니다..."
                      ~en:"… Submission in flight..."))
          | Model.Ask_live_open -> (
              match modal.error with
              | Some err ->
                  draw_banner ~tone:Theme.Status_critical
                    (Printf.sprintf "✕ %s"
                       (Chat_secrets.scrub_secrets_in_text
                          (Say.resolve lang err)))
              | None -> ()));
          (* 2. Question Progress Chips Row *)
          if q_count > 0 && !y < bot then begin
            let chip_r = Rect.make ~x:x0 ~y:!y ~w:content_w ~h:1 in
            let cx = ref x0 in
            List.iteri
              (fun idx (qi : Wire_approvals.ask_question) ->
                if !cx < x0 + content_w then begin
                  let is_act = Int.equal idx modal.question_idx in
                  let mark, mark_st =
                    match Ask_modal_draft.ask_question_response model modal qi with
                    | Some Wire_approvals.Ask_skipped -> ("⊘", whisper_st)
                    | Some (Wire_approvals.Ask_chose _ | Wire_approvals.Ask_wrote _) ->
                        ("✓", ok_st)
                    | None -> ("○", attn_st)
                  in
                  let lbl = Printf.sprintf "Q%d %s" (idx + 1) mark in
                  if is_act then begin
                    let a0 =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:acc_st (Glyph.to_utf8 Glyph.Left_rail ^ " ")
                    in
                    cx := !cx + a0;
                    let a1 =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:(Typography.anchor ~bg ~underline:true theme) lbl
                    in
                    cx := !cx + a1 + 2
                  end
                  else begin
                    let a =
                      Cell_grid.put_text ~clip:chip_r grid ~x:!cx ~y:!y
                        ~style:mark_st lbl
                    in
                    cx := !cx + a + 2
                  end
                end)
              modal.ask.questions;
            if q_count > 1 then begin
              let nav_hint =
                Say.resolve lang
                  (Say.make ~ko:"[ / ]·Tab 질문 전환" ~en:"[ / ]·Tab Questions")
              in
              let hw = Grapheme.display_width nav_hint in
              let hx = x0 + content_w - hw in
              if hx > !cx then
                ignore
                  (Cell_grid.put_text ~clip:chip_r grid ~x:hx ~y:!y
                     ~style:whisper_st nav_hint)
            end;
            incr y;
            if !y < bot then begin
              Card.draw_hairline ~pad_x ~bg grid ~rect:inner ~y:!y ~theme;
              incr y
            end
          end;
          (* 3. Active Question Prompt + Interactive Rows + Footer *)
          match Ask_modal_draft.ask_modal_current_question modal with
          | None ->
              if !y < bot then
                ignore
                  (Cell_grid.put_text ~clip:inner grid ~x:x0 ~y:!y
                     ~style:crit_st
                     (Grapheme.truncate_to_width ~max_width:content_w
                        (Say.resolve lang
                           (Say.make ~ko:"표시할 질문이 없습니다."
                              ~en:"No questions available in this Ask."))))
          | Some q ->
              let draft = Ask_modal_draft.ask_question_draft_for model modal q in
              let answer = Ask_modal_draft.ask_question_response model modal q in
              let rows = Ask_modal_draft.ask_modal_rows q in
              let total_rows = List.length rows in
              let footer_h = if bot - !y >= 5 then 1 else 0 in
              let body_bot = Int.max !y (bot - footer_h) in
              let body_h = Int.max 0 (body_bot - !y) in
              let sep_h = if body_h >= 6 then 1 else 0 in
              let avail_h = Int.max 0 (body_h - sep_h) in
              let min_rows_h =
                Int.min (Int.max 2 total_rows) (Int.max 2 ((avail_h + 1) / 2))
              in
              let md_h =
                if avail_h <= min_rows_h then 0
                else Int.min (avail_h - min_rows_h) (Int.max 2 (avail_h / 3))
              in
              let prompt_overflow = ref None in
              if md_h > 0 then begin
                let prompt_md =
                  Ask_modal_draft.ask_modal_prompt_markdown ~lang ~compact:(md_h <= 4) modal q
                in
                let total_md_lines =
                  List.length
                    (Markdown.render_lines ~theme ~width:content_w
                       ~osc8:caps.osc8_hyperlinks prompt_md)
                in
                let md_max_scroll = Int.max 0 (total_md_lines - md_h) in
                let eff_scroll =
                  Int.max 0 (Int.min md_max_scroll modal.prompt_scroll)
                in
                if total_md_lines > md_h then
                  prompt_overflow := Some (eff_scroll + 1, md_max_scroll + 1);
                let md_r = Rect.make ~x:x0 ~y:!y ~w:content_w ~h:md_h in
                ignore
                  (Markdown.draw grid ~rect:md_r ~theme
                     ~osc8:caps.osc8_hyperlinks ~scroll:eff_scroll prompt_md);
                y := !y + md_h
              end;
              if sep_h > 0 && !y < body_bot then begin
                let base_lbl =
                  match q.mode with
                  | Wire_approvals.Ask_single ->
                      Say.resolve lang
                        (Say.make ~ko:"선택지 (단일 선택)"
                           ~en:"Choices (single-select)")
                  | Wire_approvals.Ask_multi ->
                      Say.resolve lang
                        (Say.make ~ko:"선택지 (다중 선택 · Space 토글)"
                           ~en:"Choices (multi-select · Space toggle)")
                in
                let mode_lbl =
                  match !prompt_overflow with
                  | Some (cur_p, tot_p) ->
                      Printf.sprintf "%s · %s %d/%d [J/K]" base_lbl
                        (Say.resolve lang (Say.make ~ko:"본문" ~en:"Prompt"))
                        cur_p tot_p
                  | None -> base_lbl
                in
                Card.draw_hairline ~pad_x ~bg ~label:mode_lbl ~focused:false
                  grid ~rect:inner ~y:!y ~theme;
                incr y
              end;
              let list_h = Int.max 0 (body_bot - !y) in
              let start_idx =
                if total_rows <= list_h || list_h <= 0 then 0
                else
                  let s = modal.cursor - (list_h / 2) in
                  Int.max 0 (Int.min (total_rows - list_h) s)
              in
              let rows_arr = Array.of_list rows in
              for offset = 0 to list_h - 1 do
                let row_idx = start_idx + offset in
                if row_idx < total_rows && !y + offset < body_bot then begin
                  let ry = !y + offset in
                  let row_r = Rect.make ~x:inner.x ~y:ry ~w:inner.w ~h:1 in
                  let is_cur = Int.equal row_idx modal.cursor in
                  let r_bg =
                    if is_cur then Color.of_rgb theme.selection_bg else bg
                  in
                  Cell_grid.fill_rect ~clip:row_r grid ~rect:row_r
                    ~style:(Typography.primary ~bg:r_bg theme) ();
                  if is_cur then
                    Card.draw_left_rail ~bg:r_bg
                      ~tone:
                        (if modal.editing_free_text then Theme.Status_ok
                         else Theme.Status_active)
                      grid ~x:(x0 - 1) ~y:ry ~theme ~h:1;
                  let text_r = Rect.make ~x:x0 ~y:ry ~w:content_w ~h:1 in
                  let row_pri =
                    if is_cur then Typography.primary ~bg:r_bg ~bold:true theme
                    else { pri_st with bg = r_bg }
                  in
                  let row_wh = { whisper_st with bg = r_bg } in
                  let row_ok = { ok_st with bg = r_bg } in
                  let row_acc = { acc_st with bg = r_bg } in
                  match rows_arr.(row_idx) with
                  | Model.Ask_row_choice (idx, ch) ->
                      let selected =
                        match answer with
                        | Some (Wire_approvals.Ask_chose ids) ->
                            List.exists (String.equal ch.choice_id) ids
                        | Some (Wire_approvals.Ask_wrote _ | Wire_approvals.Ask_skipped)
                        | None ->
                            false
                      in
                      let mark =
                        match q.mode with
                        | Wire_approvals.Ask_single -> if selected then "●" else "○"
                        | Wire_approvals.Ask_multi ->
                            if selected then "[x]" else "[ ]"
                      in
                      let key_s =
                        match Ask_modal_draft.ask_choice_hotkey_char idx with
                        | Some kc -> Printf.sprintf "[%c] " kc
                        | None -> ""
                      in
                      let cx = ref x0 in
                      let a0 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:(if selected then row_ok else row_acc)
                          (mark ^ " ")
                      in
                      cx := !cx + a0;
                      let a1 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:row_acc key_s
                      in
                      cx := !cx + a1;
                      let rem_w = Int.max 0 (x0 + content_w - !cx) in
                      let a2 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:row_pri
                          (Grapheme.truncate_to_width ~max_width:rem_w ch.label)
                      in
                      cx := !cx + a2;
                      (match ch.description with
                      | Some desc
                        when not (String.equal (String.trim desc) "") ->
                          let rem2 = Int.max 0 (x0 + content_w - !cx) in
                          if rem2 > 4 then
                            ignore
                              (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                                 ~style:row_wh
                                 (Grapheme.truncate_to_width ~max_width:rem2
                                    (" — " ^ desc)))
                      | Some _ | None -> ())
                  | Model.Ask_row_free_text ->
                      let is_active_ft =
                        match answer with
                        | Some (Wire_approvals.Ask_wrote _) -> true
                        | Some (Wire_approvals.Ask_chose _ | Wire_approvals.Ask_skipped)
                        | None ->
                            false
                      in
                      let prefix =
                        if modal.editing_free_text then "✎ "
                        else if is_active_ft then "✓ ✎ "
                        else "✎ [i] "
                      in
                      let cx = ref x0 in
                      let a0 =
                        Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                          ~style:
                            (if modal.editing_free_text || is_active_ft then
                               row_ok
                             else row_acc)
                          prefix
                      in
                      cx := !cx + a0;
                      let rem_w = Int.max 0 (x0 + content_w - !cx) in
                      if modal.editing_free_text then begin
                        let vis_before, vis_after =
                          split_graphemes_for_caret ~max_w:rem_w
                            ~cursor:draft.free_text_cursor draft.free_text
                        in
                        let ab =
                          Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                            ~style:row_pri vis_before
                        in
                        cx := !cx + ab;
                        let ac =
                          Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                            ~style:row_ok "│"
                        in
                        cx := !cx + ac;
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_pri vis_after)
                      end
                      else if not (String.equal (String.trim draft.free_text) "")
                      then
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_pri
                             (Grapheme.truncate_to_width ~max_width:rem_w
                                draft.free_text))
                      else
                        let ph =
                          match q.free_text_hint with
                          | Some h when not (String.equal (String.trim h) "") ->
                              h
                          | Some _ | None ->
                              Say.resolve lang
                                (Say.make ~ko:"직접 입력 ([i] 또는 [Enter])"
                                   ~en:"Type custom answer ([i] or [Enter])")
                        in
                        ignore
                          (Cell_grid.put_text ~clip:text_r grid ~x:!cx ~y:ry
                             ~style:row_wh
                             (Grapheme.truncate_to_width ~max_width:rem_w ph))
                  | Model.Ask_row_skip ->
                      let is_skipped =
                        match answer with
                        | Some Wire_approvals.Ask_skipped -> true
                        | Some (Wire_approvals.Ask_chose _ | Wire_approvals.Ask_wrote _)
                        | None ->
                            false
                      in
                      let lbl =
                        Say.resolve lang
                          (Say.make ~ko:"이 질문 건너뛰기"
                             ~en:"Skip this question")
                      in
                      let txt =
                        if is_skipped then "⊘ [✓] " ^ lbl else "⊘ " ^ lbl
                      in
                      ignore
                        (Cell_grid.put_text ~clip:text_r grid ~x:x0 ~y:ry
                           ~style:(if is_skipped then row_ok else row_wh)
                           (Grapheme.truncate_to_width ~max_width:content_w txt))
                end
              done;
              (* 4. Bottom Keycap Footer *)
              if footer_h > 0 && body_bot < bot then begin
                let fr = Rect.make ~x:x0 ~y:body_bot ~w:content_w ~h:1 in
                let hint =
                  if recovery = Checking then
                    Say.resolve lang (Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close")
                  else match live_status with
                  | Model.Ask_live_closed when from_addon ->
                      Say.resolve lang (Say.make ~ko:"[Esc] 닫기" ~en:"[Esc] Close")
                  | Model.Ask_live_closed ->
                      Say.resolve lang
                        (Say.make ~ko:"[C] Keeper 대화 · [Esc] 닫기"
                           ~en:"[C] Keeper Chat · [Esc] Close")
                  | Model.Ask_live_in_flight ->
                      Say.resolve lang
                        (Say.make ~ko:"응답 전송 중... · [Esc] 닫기"
                           ~en:"Submitting... · [Esc] Close")
                  | Model.Ask_live_open when is_sending ->
                      Say.resolve lang
                        (Say.make ~ko:"응답 전송 중... · [Esc] 닫기"
                           ~en:"Submitting... · [Esc] Close")
                  | Model.Ask_live_open ->
                      if modal.editing_free_text then
                        Say.resolve lang
                          (Say.make
                             ~ko:"[←→/Home/End] 커서 · [Enter] 확정 · [Ctrl+Enter] 제출 · [Esc] 선택으로"
                             ~en:"[←→/Home/End] Cursor · [Enter] Confirm · [Ctrl+Enter] Submit · [Esc] Back")
                      else
                        let parts =
                          [
                            Say.resolve lang
                              (Say.make ~ko:"[↑↓/jk] 이동" ~en:"[↑↓/jk] Move");
                            Say.resolve lang
                              (Say.make ~ko:"[Space] 선택" ~en:"[Space] Toggle");
                            Say.resolve lang
                              (Say.make ~ko:"[Enter] 확인" ~en:"[Enter] Confirm");
                          ]
                          @ (if Option.is_some !prompt_overflow then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[J/K] 본문" ~en:"[J/K] Prompt");
                               ]
                             else [])
                          @ (if q.allow_free_text then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[i] 입력" ~en:"[i] Type");
                               ]
                             else [])
                          @ (if q_count > 1 then
                               [
                                 Say.resolve lang
                                   (Say.make ~ko:"[ / ]·Tab 질문"
                                      ~en:"[ / ]·Tab Q");
                               ]
                             else [])
                          @ [
                              Say.resolve lang
                                (Say.make ~ko:"[^↵] 전체제출" ~en:"[^↵] Submit");
                            ]
                          @ (if from_addon then []
                             else [Say.resolve lang (Say.make ~ko:"[C] 대화" ~en:"[C] Chat")])
                        in
                        String.concat " · " parts
                in
                ignore
                  (Cell_grid.put_text ~clip:fr grid ~x:x0 ~y:body_bot
                     ~style:struct_st
                     (Grapheme.truncate_to_width ~max_width:content_w hint))
              end
        end
