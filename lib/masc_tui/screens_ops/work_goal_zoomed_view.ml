open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* --- Shared Stepper & Rejection Diff Helpers --- *)

let stage_index_of_goal_phase = function
  | Wire_goals.Executing -> (0, None)
  | Wire_goals.Verifying -> (1, None)
  | Wire_goals.Awaiting_confirmation -> (2, None)
  | Wire_goals.Completed -> (4, None)
  | Wire_goals.Dropped ->
      ( 0
      , Some
          ( Glyph.Live_failing
          , Theme.Status_historical
          , Say.make ~ko:"중단됨" ~en:"Dropped" ) )
  | Wire_goals.Paused r ->
      let idx =
        match r with
        | Wire_goals.Resume_executing -> 0
        | Wire_goals.Resume_verifying -> 1
        | Wire_goals.Resume_awaiting_confirmation -> 2
      in
      ( idx
      , Some
          ( Glyph.Live_paused
          , Theme.Status_historical
          , Say.make ~ko:"보류됨" ~en:"Paused" ) )
  | Wire_goals.Blocked r ->
      let idx =
        match r with
        | Wire_goals.Resume_executing -> 0
        | Wire_goals.Resume_verifying -> 1
        | Wire_goals.Resume_awaiting_confirmation -> 2
      in
      ( idx
      , Some
          ( Glyph.Live_failing
          , Theme.Status_critical
          , Say.make ~ko:"차단됨" ~en:"Blocked" ) )

let draw_goal_pipeline_stepper grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) (phase : Wire_goals.goal_phase) =
  if Rect.is_empty rect then 0
  else
    let bg = Color.of_rgb theme.surface_1 in
    let active_idx, hold_opt = stage_index_of_goal_phase phase in
    let stages =
      [
        (0, Ops_common.say model ~ko:"진행" ~en:"Executing");
        (1, Ops_common.say model ~ko:"검증" ~en:"Verifying");
        (2, Ops_common.say model ~ko:"확정" ~en:"Confirm");
        (3, Ops_common.say model ~ko:"완료" ~en:"Completed");
        (4, Ops_common.say model ~ko:"캔들" ~en:"Candle");
      ]
    in
    let cx = ref rect.x in
    let right_edge = Rect.right rect in
    List.iteri
      (fun pos (idx, label) ->
        if !cx < right_edge then begin
          if pos > 0 then begin
            let arrow = " " ^ Glyph.to_utf8 Glyph.Delta_flat ^ "> " in
            let ast = Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg () in
            let adv =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(right_edge - !cx) ~style:ast arrow
            in
            cx := !cx + adv
          end;
          if idx = active_idx then begin
            let pill_bg = Color.of_rgb theme.surface_2 in
            let g, tok =
              match hold_opt with
              | Some (hg, htok, _) -> (hg, htok)
              | None ->
                  let tok =
                    if idx = 2 then Theme.Status_attention
                    else if idx = 4 then Theme.Status_ai
                    else if idx = 3 then Theme.Status_ok
                    else Theme.Status_active
                  in
                  let g = if idx = 4 then Glyph.Ai_spark else Glyph.Live_healthy in
                  (g, tok)
            in
            let adv1 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (right_edge - !cx))
                ~style:(Typography.status ~bg:pill_bg ~bold:true theme tok)
                (" " ^ Glyph.to_utf8 g ^ " ")
            in
            cx := !cx + adv1;
            let adv2 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (right_edge - !cx))
                ~style:(Typography.anchor ~bg:pill_bg theme)
                (label ^ " ")
            in
            cx := !cx + adv2
          end
          else if idx < active_idx then begin
            let adv1 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (right_edge - !cx))
                ~style:(Typography.status ~bg theme Theme.Status_ok)
                (Glyph.to_utf8 Glyph.Check_mark ^ " ")
            in
            cx := !cx + adv1;
            let adv2 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (right_edge - !cx))
                ~style:(Typography.structure ~bg theme)
                label
            in
            cx := !cx + adv2
          end
          else begin
            let adv =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (right_edge - !cx))
                ~style:(Typography.whisper ~bg ~italic:false theme)
                (Printf.sprintf "%s %s" (Glyph.to_utf8 Glyph.Live_idle) label)
            in
            cx := !cx + adv
          end
        end)
      stages;
    match hold_opt with
    | Some (hg, htok, hsay) when rect.h >= 2 ->
        Card.draw_left_rail ~bg ~tone:htok grid ~x:rect.x ~y:(rect.y + 1) ~h:1
          ~theme;
        let note =
          Printf.sprintf "%s %s" (Glyph.to_utf8 hg)
            (Say.resolve model.lang hsay)
        in
        let st =
          match htok with
          | Theme.Status_critical ->
              Typography.status ~bg ~bold:true theme htok
          | Theme.Status_ok
          | Theme.Status_active
          | Theme.Status_attention
          | Theme.Status_ai
          | Theme.Status_historical ->
              Typography.status ~bg ~italic:true theme htok
        in
        ignore
          (Ops_common.put_line ~clip:rect grid ~x:(rect.x + 2) ~y:(rect.y + 1)
             ~max_w:(Int.max 0 (rect.w - 2))
             ~style:st note);
        2
    | Some _ | None -> 1

let render_goal_zoomed ~sel_goal ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) grid =
  let main_card_rect, json_card_rect =
    match sel_goal with
    | Some _ -> Work_json_card.split_dive_with_json ~model rect
    | None -> (rect, Rect.empty)
  in
  if not (Rect.is_empty main_card_rect) then begin
    let title =
      match sel_goal with
      | Some (g : Wire_goals.goal) ->
          Printf.sprintf "%s %s %s: %s"
            (Say.resolve model.lang (Nav.workspace_label Nav.Work))
            (Glyph.to_utf8 Glyph.Prompt_caret)
            (Ops_common.say model ~ko:"목표" ~en:"Goal")
            g.id
      | None ->
          Ops_common.say model ~ko:"선택된 목표 상세" ~en:"Selected Goal Detail"
    in
    let badge =
      match sel_goal with
      | Some (g : Wire_goals.goal) ->
          let pg, ptok, plbl = Ops_common.goal_phase_badge g.phase in
          Some
            {
              Card.glyph = Some pg;
              text = Say.resolve model.lang plbl;
              tone = Some ptok;
            }
      | None -> None
    in
    let main_focused =
      Model.body_has_focus model
      &&
      match Model.dive_work_json_pane_index model with
      | Some idx -> not (Model.pane_focused model idx)
      | None -> true
    in
    let header_hotkey =
      match sel_goal with
      | None ->
          Ops_common.say model ~ko:"[z/Esc] 목록으로" ~en:"[z/Esc] Back"
      | Some (g : Wire_goals.goal) -> (
          match g.phase with
          | Wire_goals.Awaiting_confirmation ->
              Ops_common.say model
                ~ko:"[a] 완료 확정 · [x] 일시정지 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[a] Confirm · [x] Pause · [J/K] Measure · [Space] JSON · [z/Esc] Back"
          | Wire_goals.Paused _ ->
              Ops_common.say model
                ~ko:"[a] 재개 · [x] 중단 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[a] Resume · [x] Drop · [J/K] Measure · [Space] JSON · [z/Esc] Back"
          | Wire_goals.Blocked _ ->
              Ops_common.say model
                ~ko:"[a] 차단 해제 · [x] 일시정지 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[a] Unblock · [x] Pause · [J/K] Measure · [Space] JSON · [z/Esc] Back"
          | Wire_goals.Executing ->
              Ops_common.say model
                ~ko:"[a] 검증 요청 · [x] 일시정지 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[a] Verify · [x] Pause · [J/K] Measure · [Space] JSON · [z/Esc] Back"
          | Wire_goals.Verifying ->
              Ops_common.say model
                ~ko:"[x] 일시정지 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[x] Pause · [J/K] Measure · [Space] JSON · [z/Esc] Back"
          | Wire_goals.Completed | Wire_goals.Dropped ->
              Ops_common.say model
                ~ko:"[a] 다시 열기 · [J/K] 본문 · [Space] JSON · [z/Esc] 뒤로"
                ~en:"[a] Reopen · [J/K] Measure · [Space] JSON · [z/Esc] Back")
    in
    let spec : Card.spec =
      {
        (Card.default_spec ~title) with
        subtitle = (match sel_goal with Some (g : Wire_goals.goal) -> Some g.title | None -> None);
        badge;
        hotkey = Some header_hotkey;
        focused = main_focused;
      }
    in
    let inner = Card.draw ~cache grid ~rect:main_card_rect ~theme spec in
    if not (Rect.is_empty inner) then
      match sel_goal with
      | None ->
          Ops_common.draw_observed_empty grid ~rect:inner ~theme
            ~lang:model.lang (Work_store.goals_read model.work)
            ~empty_msg:
              (Say.make ~ko:"목표를 선택하세요" ~en:"Select a goal to inspect")
      | Some (g : Wire_goals.goal) ->
          let bg = Color.of_rgb theme.surface_1 in
          let pad_x = Ops_common.pad_x_for ~model inner in
          let y = ref inner.y in
          let bot = Rect.bottom inner in
          if inner.h >= 8 then begin
            let right_meta =
              match g.due_date, g.updated_at with
              | Some d, _ ->
                  Ops_common.say model
                    ~ko:(Printf.sprintf "마감 %s" d)
                    ~en:(Printf.sprintf "due %s" d)
              | None, Some u -> u
              | None, None -> g.id
            in
            let sub =
              match g.last_review_note with
              | Some n when not (String.equal (String.trim n) "") -> Some n
              | Some _ | None -> g.criterion_revision
            in
            let band_h = match sub with Some _ -> 2 | None -> 1 in
            Card.draw_section_band ~pad_x grid
              ~rect:(Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:band_h)
              ~theme
              ~left_title:(Printf.sprintf "P%d  %s" g.priority g.title)
              ~right_meta ?subtitle:sub ();
            y := !y + band_h + (if inner.h >= 14 then 1 else 0)
          end;
          let content = Card.pad_inner ~pad_x inner in
          let action_h = if bot - !y >= 6 then 1 else 0 in
          let body_bot = bot - action_h in
          if !y < body_bot then begin
            let step_h =
              draw_goal_pipeline_stepper grid
                ~rect:
                  (Rect.make ~x:content.x ~y:!y ~w:content.w
                     ~h:(Int.min 2 (body_bot - !y)))
                ~theme ~model g.phase
            in
            y := !y + step_h
          end;
          let linked = Work_store.goal_linked_tasks ~goal_id:g.id model.work in
          let verifs = Work_store.goal_linked_verifications ~goal_id:g.id model.work in
          let task_notice =
            Ops_common.observed_read_notice ~lang:model.lang model.work.planning
          in
          let verification_notice =
            List.nth_opt (Work_store.verification_read_notices model.work) 0
            |> Option.map (Say.resolve model.lang)
          in
          let rem_h = Int.max 0 (body_bot - !y) in
          let md_h =
            if rem_h <= 0 then 0
            else
              Int.min 7
                (Int.min rem_h (if rem_h >= 2 then Int.max 2 (rem_h / 3) else rem_h))
          in
          if md_h > 0 then begin
            let md_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:md_h in
            let md_src =
              Printf.sprintf "**%s:** %s\n\n**%s:** %s"
                (Ops_common.say model ~ko:"성공 조건" ~en:"Measure")
                (Ops_common.rewrite_masc_links_for_markdown g.measure)
                (Ops_common.say model ~ko:"측정 절차" ~en:"Procedure")
                (Ops_common.rewrite_masc_links_for_markdown g.procedure)
            in
            ignore
              (Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                 ~scroll:model.work.detail_scroll_offset md_src);
            y := !y + md_h
          end;
          let rest_rect =
            Rect.make ~x:content.x ~y:!y ~w:content.w
              ~h:(Int.max 0 (body_bot - !y))
          in
          if not (Rect.is_empty rest_rect) then begin
            let tasks_focused = Model.pane_focused model 0 in
            let verifs_focused = Model.pane_focused model 1 in
            let tasks_r, verif_r =
              match
                Layout.split_v ~gap:0 rest_rect [ Layout.Ratio 0.42; Layout.Flex 1 ]
              with
              | [ t; b ] -> (t, b)
              | _ -> (rest_rect, Rect.empty)
            in
            let t_body =
              Rect.make ~x:tasks_r.x ~y:(tasks_r.y + 1) ~w:tasks_r.w
                ~h:(Int.max 0 (tasks_r.h - 1))
            in
            let t_total = List.length linked in
            let t_sel =
              Store_scroll.clamp_index t_total model.work.goal_dive_task_index
            in
            let t_skip =
              if t_total <= 0 || t_body.h <= 0 then 0
              else
                let max_s = Int.max 0 (t_total - t_body.h) in
                let s0 = Int.min max_s (Int.max 0 model.work.goal_dive_task_scroll) in
                if t_sel < s0 then t_sel
                else if t_sel >= s0 + t_body.h then Int.min max_s (t_sel - t_body.h + 1)
                else s0
            in
            let t_pos_suffix =
              if t_total > t_body.h && t_body.h > 0 then
                Printf.sprintf " · %d/%d" (t_sel + 1) t_total
              else ""
            in
            Card.draw_hairline ~pad_x:0 ~bg ~focused:tasks_focused
              ~label:
                (let status =
                   match task_notice with
                   | Some notice -> notice
                   | None -> Printf.sprintf "%d%s" t_total t_pos_suffix
                 in
                 let open_hint =
                   if t_total = 0 then ""
                   else
                     Ops_common.say model ~ko:" · [Enter] 작업 열기"
                       ~en:" · [Enter] Open Task"
                 in
                 Printf.sprintf "%s · %s%s"
                   (Ops_common.say model ~ko:"표시된 연결 작업" ~en:"Linked Tasks Shown")
                   status open_hint)
              grid ~rect:tasks_r ~y:tasks_r.y ~theme;
            if linked = [] then
              Ops_common.draw_observed_empty grid ~rect:t_body ~theme
                ~lang:model.lang model.work.planning
                ~empty_msg:(Say.make ~ko:"표시할 연결 작업이 없습니다"
                              ~en:"No linked tasks in this read")
            else
              List.iteri
                (fun idx (tk : Wire_tasks.task) ->
                  let py = t_body.y + idx in
                  if py < Rect.bottom t_body then begin
                    let abs_idx = t_skip + idx in
                    let is_sel = Int.equal abs_idx t_sel in
                    let rbg =
                      if is_sel && tasks_focused then Color.of_rgb theme.selection_bg
                      else if is_sel then Color.of_rgb theme.surface_2
                      else bg
                    in
                    let row_r =
                      Rect.make ~x:t_body.x ~y:py ~w:t_body.w ~h:1
                    in
                    if is_sel then begin
                      Cell_grid.fill_rect ~clip:t_body grid ~rect:row_r
                        ~style:(Typography.primary ~bg:rbg theme) ();
                      if tasks_focused then
                        Card.draw_left_rail ~bg:rbg ~tone:Theme.Status_active
                          grid ~x:t_body.x ~y:py ~h:1 ~theme
                      else
                        Card.draw_left_rail ~bg:rbg ~color:theme.border_inactive
                          grid ~x:t_body.x ~y:py ~h:1 ~theme
                    end;
                    let tg, ttok, tlbl = Ops_common.task_badge tk in
                    let who =
                      match Ops_common.task_assignee_opt tk.status with
                      | Some a -> " @" ^ a
                      | None -> ""
                    in
                    let badge_s =
                      Printf.sprintf "%s %s  " (Glyph.to_utf8 tg)
                        (Say.resolve model.lang tlbl)
                    in
                    let start_x = t_body.x + 2 in
                    let avail_w = Int.max 0 (t_body.w - 2) in
                    let adv =
                      Ops_common.put_line ~clip:row_r grid ~x:start_x ~y:py
                        ~max_w:avail_w
                        ~style:(Typography.status ~bg:rbg ~bold:true theme ttok)
                        badge_s
                    in
                    let line = Printf.sprintf "%s  %s" tk.id tk.title in
                    let who_w = Grapheme.display_width who in
                    let mid_w =
                      Int.max 0
                        (avail_w - adv - (if who_w > 0 then who_w + 1 else 0))
                    in
                    let title_st =
                      if is_sel && tasks_focused then Typography.anchor ~bg:rbg theme
                      else Typography.primary ~bg:rbg theme
                    in
                    ignore
                      (Ops_common.put_line ~clip:row_r grid ~x:(start_x + adv)
                         ~y:py ~max_w:mid_w ~style:title_st line);
                    if who_w > 0 && avail_w > adv + who_w + 4 then
                      ignore
                        (Ops_common.put_line ~clip:row_r grid
                           ~x:(Rect.right row_r - who_w)
                           ~y:py ~max_w:who_w
                           ~style:(Typography.whisper ~bg:rbg theme)
                           who)
                  end)
                (Store_scroll.drop t_skip linked |> List.take t_body.h);
            if not (Rect.is_empty verif_r) then begin
              let v_total = List.length verifs in
              let v_sel =
                Store_scroll.clamp_index v_total model.work.goal_dive_verif_index
              in
              let v_pos_suffix =
                if v_total > 1 then Printf.sprintf " · %d/%d" (v_sel + 1) v_total
                else ""
              in
              Card.draw_hairline ~pad_x:0 ~bg ~focused:verifs_focused
                ~label:
                  (let status =
                     match verification_notice, task_notice with
                     | Some notice, _ | None, Some notice -> notice
                     | None, None -> Printf.sprintf "%d%s" v_total v_pos_suffix
                   in
                   let open_hint =
                     if v_total = 0 then ""
                     else
                       Ops_common.say model ~ko:" · [Enter] 검증 상세"
                         ~en:" · [Enter] Inspect"
                   in
                   Printf.sprintf "%s · %s%s"
                     (Ops_common.say model ~ko:"검증 실행 · 증거"
                        ~en:"Verifier Runs & Evidence")
                     status open_hint)
                grid ~rect:verif_r ~y:verif_r.y ~theme;
              let v_body =
                Rect.make ~x:verif_r.x ~y:(verif_r.y + 1) ~w:verif_r.w
                  ~h:(Int.max 0 (verif_r.h - 1))
              in
              let notices =
                Ops_common.draw_verification_read_notices grid
                  ~rect:{ v_body with h = Int.min 3 v_body.h }
                  ~theme ~lang:model.lang model.work
              in
              let v_body = { v_body with y = v_body.y + notices; h = v_body.h - notices } in
              match verifs with
              | [] ->
                  Ops_common.draw_observed_empty grid ~rect:v_body ~theme
                    ~lang:model.lang model.work.verifications
                    ~empty_msg:
                      (match task_notice with
                      | Some _ ->
                          Say.make ~ko:"연결 작업을 읽은 뒤 검증을 대조할 수 있습니다"
                            ~en:"Linked tasks needed to match verification rows"
                      | None ->
                          Say.make ~ko:"조회된 연결 작업의 검증 항목이 없습니다"
                            ~en:"No verification rows for the linked tasks shown")
              | _ :: _ ->
                  let list_h =
                    if v_body.h <= 3 then v_body.h
                    else Int.min (Int.max 2 v_total) (Int.max 2 (v_body.h / 2))
                  in
                  let vlist_r =
                    Rect.make ~x:v_body.x ~y:v_body.y ~w:v_body.w ~h:list_h
                  in
                  let preview_r =
                    Rect.make ~x:v_body.x ~y:(v_body.y + list_h) ~w:v_body.w
                      ~h:(Int.max 0 (v_body.h - list_h))
                  in
                  let v_skip =
                    if v_total <= 0 || vlist_r.h <= 0 then 0
                    else
                      let max_s = Int.max 0 (v_total - vlist_r.h) in
                      let s0 =
                        Int.min max_s (Int.max 0 model.work.goal_dive_verif_scroll)
                      in
                      if v_sel < s0 then v_sel
                      else if v_sel >= s0 + vlist_r.h then
                        Int.min max_s (v_sel - vlist_r.h + 1)
                      else s0
                  in
                  List.iteri
                    (fun idx (vr : Wire_verification.verification_request) ->
                      let py = vlist_r.y + idx in
                      if py < Rect.bottom vlist_r then begin
                        let abs_idx = v_skip + idx in
                        let is_sel = Int.equal abs_idx v_sel in
                        let rbg =
                          if is_sel && verifs_focused then
                            Color.of_rgb theme.selection_bg
                          else if is_sel then Color.of_rgb theme.surface_2
                          else bg
                        in
                        let row_r =
                          Rect.make ~x:vlist_r.x ~y:py ~w:vlist_r.w ~h:1
                        in
                        if is_sel then begin
                          Cell_grid.fill_rect ~clip:vlist_r grid ~rect:row_r
                            ~style:(Typography.primary ~bg:rbg theme) ();
                          if verifs_focused then
                            Card.draw_left_rail ~bg:rbg ~tone:Theme.Status_active
                              grid ~x:vlist_r.x ~y:py ~h:1 ~theme
                          else
                            Card.draw_left_rail ~bg:rbg
                              ~color:theme.border_inactive grid ~x:vlist_r.x
                              ~y:py ~h:1 ~theme
                        end;
                        let vg, vtok, vlbl =
                          match vr.review_observation with
                          | Some obs -> Ops_common.review_state_badge obs.state
                          | None ->
                              ( Glyph.Action_required
                              , Theme.Status_attention
                              , Say.make ~ko:"검증대기" ~en:"Pending" )
                        in
                        let start_x = vlist_r.x + 2 in
                        let avail_w = Int.max 0 (vlist_r.w - 2) in
                        let badge_s =
                          Printf.sprintf "%s %s  " (Glyph.to_utf8 vg)
                            (Say.resolve model.lang vlbl)
                        in
                        let adv =
                          Ops_common.put_line ~clip:row_r grid ~x:start_x ~y:py
                            ~max_w:avail_w
                            ~style:
                              (Typography.status ~bg:rbg ~bold:true theme vtok)
                            badge_s
                        in
                        let by_s = " @" ^ vr.submitted_by in
                        let by_w = Grapheme.display_width by_s in
                        let mid_w =
                          Int.max 0
                            (avail_w - adv - (if by_w > 0 then by_w + 1 else 0))
                        in
                        let line = Printf.sprintf "%s  %s" vr.request_id vr.task_title in
                        let title_st =
                          if is_sel && verifs_focused then
                            Typography.anchor ~bg:rbg theme
                          else Typography.primary ~bg:rbg theme
                        in
                        ignore
                          (Ops_common.put_line ~clip:row_r grid
                             ~x:(start_x + adv) ~y:py ~max_w:mid_w
                             ~style:title_st line);
                        if by_w > 0 && avail_w > adv + by_w + 4 then
                          ignore
                            (Ops_common.put_line ~clip:row_r grid
                               ~x:(Rect.right row_r - by_w)
                               ~y:py ~max_w:by_w
                               ~style:(Typography.whisper ~bg:rbg theme)
                               by_s)
                      end)
                    (Store_scroll.drop v_skip verifs |> List.take vlist_r.h);
                  (match List.nth_opt verifs v_sel with
                  | Some v when not (Rect.is_empty preview_r) ->
                      let check_r, diff_r =
                        match
                          Layout.split_v ~gap:0 preview_r
                            [ Layout.Ratio 0.50; Layout.Flex 1 ]
                        with
                        | [ a; b ] -> (a, b)
                        | _ -> (preview_r, Rect.empty)
                      in
                      Work_verification_parts.draw_evidence_checklist ~scroll:0 grid ~rect:check_r ~theme
                        ~model v;
                      if not (Rect.is_empty diff_r) then
                        ignore
                          (Diff.draw grid ~rect:diff_r ~theme ~scroll:0
                             (Work_verification_parts.build_rejection_diff_rows ~model v))
                  | Some _ | None -> ())
            end
          end;
          if action_h = 1 then
            let phase_keys =
              match g.phase with
              | Wire_goals.Awaiting_confirmation ->
                  [
                    ("a", Ops_common.say model ~ko:"완료 확정" ~en:"Confirm");
                    ("x", Ops_common.say model ~ko:"일시정지" ~en:"Pause");
                  ]
              | Wire_goals.Paused _ ->
                  [
                    ("a", Ops_common.say model ~ko:"재개" ~en:"Resume");
                    ("x", Ops_common.say model ~ko:"중단" ~en:"Drop");
                  ]
              | Wire_goals.Blocked _ ->
                  [
                    ("a", Ops_common.say model ~ko:"차단 해제" ~en:"Unblock");
                    ("x", Ops_common.say model ~ko:"일시정지" ~en:"Pause");
                  ]
              | Wire_goals.Executing ->
                  [
                    ("a", Ops_common.say model ~ko:"검증 요청" ~en:"Verify");
                    ("x", Ops_common.say model ~ko:"일시정지" ~en:"Pause");
                  ]
              | Wire_goals.Verifying ->
                  [ ("x", Ops_common.say model ~ko:"일시정지" ~en:"Pause") ]
              | Wire_goals.Completed | Wire_goals.Dropped ->
                  [ ("a", Ops_common.say model ~ko:"다시 열기" ~en:"Reopen") ]
            in
            let nav_keys =
              [
                ("←/→/Tab", Ops_common.say model ~ko:"섹션" ~en:"Section");
                ("↑↓", Ops_common.say model ~ko:"선택" ~en:"Select");
                ("Enter", Ops_common.say model ~ko:"열기" ~en:"Open");
              ]
              @ phase_keys
              @ [
                  ("Space", "JSON");
                  ("z/Esc", Ops_common.say model ~ko:"뒤로" ~en:"Back");
                ]
            in
            ignore
              (Ops_common.draw_keycap_bar grid
                 ~rect:(Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w ~h:1)
                 ~theme ~bg nav_keys)
  end;
  match sel_goal with
  | Some g when not (Rect.is_empty json_card_rect) ->
      Work_json_card.render_opt_in_json_tree grid ~rect:json_card_rect ~theme ~model ~cache
        (Work_json_card.json_of_goal g)
  | Some _ | None -> ()
