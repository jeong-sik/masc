open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let work_read_notice (model : Model.t) ~label read =
  Ops_common.observed_read_notice ~lang:model.lang read
  |> Option.map (fun notice -> label ^ " " ^ notice)

let render_linked_tasks_card ?precomputed_linked ?precomputed_verifs grid
    ~(rect : Rect.t) ~(theme : Theme.t) ~(model : Model.t) ~cache ~sel_goal
    ~unlinked_n ~total_tasks ~link_warnings =
  if Rect.is_empty rect then ()
  else
    let linked, related_verifs =
      match precomputed_linked, precomputed_verifs with
      | Some lk, Some vs -> (lk, vs)
      | _ -> (
          match sel_goal with
          | Some (g : Wire_goals.goal) ->
              ( Work_store.goal_linked_tasks ~goal_id:g.id model.work
              , Work_store.goal_linked_verifications ~goal_id:g.id model.work )
          | None -> ([], []))
    in
    let task_notice =
      work_read_notice model ~label:(Ops_common.say model ~ko:"작업" ~en:"Tasks")
        model.work.planning
    in
    let verification_notice = Work_verification_parts.verification_notice model in
    let {
      Work_store.passed = passed_v;
      rejected = failed_v;
      pending = _;
      without_verdict = _;
      superseded = _;
    } =
      Work_store.count_verification_outcomes related_verifs
    in
    let badge =
      if Option.is_some task_notice then None
      else if failed_v > 0 && Option.is_none verification_notice then
        Some
          {
            Card.glyph = Some Glyph.Live_failing;
            text = Printf.sprintf "%d/%d" failed_v (List.length related_verifs);
            tone = Some Theme.Status_critical;
          }
      else if passed_v > 0 && Option.is_none verification_notice then
        Some
          {
            Card.glyph = Some Glyph.Check_mark;
            text = Printf.sprintf "%d %s" passed_v (Ops_common.say model ~ko:"통과" ~en:"pass");
            tone = Some Theme.Status_ok;
          }
      else if linked = [] && unlinked_n > 0 then
        Some
          {
            Card.glyph = Some Glyph.Warning_triangle;
            text = Printf.sprintf "%d/%d" unlinked_n total_tasks;
            tone = Some Theme.Status_attention;
          }
      else
        Some
          {
            Card.glyph = None;
            text = Int.to_string (List.length linked);
            tone = None;
          }
    in
    let all_filtered_verifs = Work_store.filtered_verifications model.work in
    let verif_focused = Pane_focus.pane_focused model 1 in
    let card_title =
      match verif_focused, model.work.verification_view with
      | true, `Pending -> Ops_common.say model ~ko:"검증 대기열" ~en:"Awaiting Verifications"
      | true, `All -> Ops_common.say model ~ko:"검증 이력" ~en:"Verification History"
      | false, _ -> Ops_common.say model ~ko:"연결 작업 · 검증" ~en:"Tasks & Verification"
    in
    let card_subtitle =
      let sources =
        if verif_focused then [] else [ task_notice ]
      in
      match List.filter_map Fun.id sources with
      | _ :: _ as notices -> Some (String.concat Typography.sep_dot notices)
      | [] when verif_focused -> None
      | [] -> Option.map (fun (g : Wire_goals.goal) -> g.id) sel_goal
    in
    let card_badge =
      if not verif_focused then badge
      else if Option.is_some verification_notice then None
      else
        Some
          {
            Card.glyph = Some Glyph.Action_required;
            text = Int.to_string (List.length all_filtered_verifs);
            tone = Some Theme.Status_active;
          }
    in
    let spec : Card.spec =
      {
        (Card.default_spec ~title:card_title) with
        subtitle = card_subtitle;
        badge = card_badge;
        hotkey =
          Some
            (if verif_focused && Result.is_ok (Work_store.verification_read_allows_verdict model.work) then
               Ops_common.say model ~ko:"[a] 승인 · [x] 반려 · [v] 전체/대기 · [Enter] 상세"
                 ~en:"[a] Approve · [x] Reject · [v] All/Pending · [Enter] Dive"
             else if verif_focused then
               (match model.work.verification_view with
               | `All -> Ops_common.say model ~ko:"[v] 대기열 · [Enter] 상세"
                           ~en:"[v] Awaiting · [Enter] Dive"
               | `Pending -> Ops_common.say model ~ko:"[v] 이력 · [Enter] 상세"
                               ~en:"[v] History · [Enter] Dive")
             else
               Ops_common.say model ~ko:"[Tab] 검증 선택 · [v] 전체/대기"
                 ~en:"[Tab] Select · [v] All/Pending");
        focused = verif_focused;
      }
    in
    let inner = Card.draw ~cache grid ~rect ~theme spec in
    if Rect.is_empty inner then ()
    else
      let bg = Color.of_rgb theme.surface_1 in
      let pad_x = Ops_common.pad_x_for ~model inner in
      let content = Card.pad_inner ~pad_x inner in
      let show_unlinked_footer =
        link_warnings <> [] && content.h >= 5
      in
      let footer_h = if show_unlinked_footer then 3 else 0 in
      let body_h = Int.max 0 (content.h - footer_h) in
      let verifs_to_render =
        if verif_focused || Option.is_none sel_goal then all_filtered_verifs
        else related_verifs
      in
      let notice_height =
        if verifs_to_render = [] then body_h else Int.max 1 (body_h - 2)
      in
      let notices =
        Ops_common.draw_verification_read_notices grid
          ~rect:{ content with h = Int.min body_h notice_height }
          ~theme ~lang:model.lang model.work
      in
      let y = ref (content.y + notices) in
      let body_bot = content.y + body_h in
      let draw_verifs_section verifs =
        if verifs <> [] && !y + 1 < body_bot then begin
          Card.draw_hairline ~pad_x:0 ~bg
            ~label:
              (Printf.sprintf "%s (%d)"
                 (Ops_common.say model ~ko:"검증 결과" ~en:"Verifications")
                 (List.length verifs))
            grid ~rect:content ~y:!y ~theme;
          incr y;
          let avail = Int.max 0 (body_bot - !y) in
          let arr = Array.of_list verifs in
          let total = Array.length arr in
          let sel_v =
            if total <= 0 then 0
            else
              Int.max 0
                (Int.min (total - 1) model.work.verif_selected_index)
          in
          let start, _ =
            Table.compute_viewport ~total_rows:total ~viewport_rows:avail
              ~scroll:model.work.verif_scroll_offset ~selected:(Some sel_v)
          in
          let max_show = Int.min avail (Int.max 0 (total - start)) in
          for i = 0 to max_show - 1 do
            let idx = start + i in
            let v : Wire_verification.verification_request = arr.(idx) in
            let py = !y in
            let is_sel = verif_focused && Int.equal idx sel_v in
            let rbg =
              Color.of_rgb
                (if is_sel then theme.selection_bg else theme.surface_1)
            in
            let row_full = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
            if is_sel then begin
              Cell_grid.fill_rect ~clip:inner grid ~rect:row_full
                ~style:(Typography.primary ~bg:rbg theme) ();
              Cell_grid.put_glyph ~clip:row_full grid ~x:inner.x ~y:py
                ~style:(Typography.accent ~bg:rbg ~bold:true theme)
                Glyph.Left_rail
            end;
            let vg, vtok, vlbl, detail =
              match v.review_observation with
              | Some obs ->
                  let g, t, l = Ops_common.review_state_badge obs.state in
                  (g, t, l, obs.detail)
              | None ->
                  ( Glyph.Action_required
                  , Theme.Status_attention
                  , Say.make ~ko:"대기" ~en:"Pending"
                  , match v.evidence_projection_error with
                    | Some e -> e
                    | None -> v.task_title )
            in
            let head =
              Printf.sprintf "%s %s  %s  " (Glyph.to_utf8 vg)
                (Say.resolve model.lang vlbl) v.task_id
            in
            let adv =
              Ops_common.put_line ~clip:content grid ~x:content.x ~y:py
                ~max_w:content.w
                ~style:(Typography.status ~bg:rbg ~bold:true theme vtok)
                head
            in
            let det_st =
              if is_sel then Typography.anchor ~bg:rbg theme
              else
                match vtok with
                | Theme.Status_critical ->
                    Typography.status ~bg:rbg theme Theme.Status_critical
                | Theme.Status_ok
                | Theme.Status_active
                | Theme.Status_attention
                | Theme.Status_ai
                | Theme.Status_historical ->
                    Typography.whisper ~bg:rbg theme
            in
            ignore
              (Ops_common.put_line ~clip:content grid
                 ~x:(content.x + adv) ~y:py
                 ~max_w:(Int.max 0 (content.w - adv))
                 ~style:det_st detail);
            incr y
          done
        end
      in
      let remaining = { content with y = !y; h = Int.max 0 (body_bot - !y) } in
      (* 1. Linked tasks rows *)
      (match sel_goal with
      | _ when verif_focused && verifs_to_render = [] ->
          Ops_common.draw_observed_empty grid ~rect:remaining ~theme
            ~lang:model.lang model.work.verifications
            ~empty_msg:
              (if Option.is_some verification_notice then
                 Say.make ~ko:"이 조회에서 표시할 수 있는 검증 항목이 없습니다"
                   ~en:"This read has no displayable verification rows"
               else Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows")
      | None ->
          if verifs_to_render <> [] then draw_verifs_section verifs_to_render
          else
            Ops_common.draw_observed_empty grid ~rect:remaining ~theme
              ~lang:model.lang (Work_store.goals_read model.work)
              ~empty_msg:
                (Say.make ~ko:"목표를 선택하면 연결 작업이 표시됩니다"
                   ~en:"Select a goal to view linked tasks")
      | Some _ when linked = [] && Option.is_some task_notice ->
          draw_verifs_section verifs_to_render
      | Some _ ->
          if linked = [] then begin
            let verif_reserve =
              if verifs_to_render <> [] && body_bot - !y >= 4 then
                Int.min (List.length verifs_to_render + 1)
                  (Int.max 2 ((body_bot - !y) / 2))
              else 0
            in
            if !y < body_bot - verif_reserve then begin
              Ops_common.draw_observed_empty grid
                ~rect:(Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
                ~theme ~lang:model.lang model.work.planning
                ~empty_msg:
                  (Say.make ~ko:"표시할 연결 작업이 없습니다"
                     ~en:"No linked tasks in this read");
              incr y
            end;
            let cand_cap = Int.max 0 (body_bot - verif_reserve - !y - 1) in
            let candidates =
              if cand_cap <= 0 then []
              else
                let rec take_active rem acc = function
                  | [] -> List.rev acc
                  | _ when rem <= 0 -> List.rev acc
                  | (tk : Wire_tasks.task) :: rest -> (
                      match tk.goal_link with
                      | Wire_tasks.Unlinked when Ops_common.task_is_active tk.status ->
                          take_active (rem - 1) (tk :: acc) rest
                      | Wire_tasks.Unlinked | Wire_tasks.Linked _ ->
                          take_active rem acc rest)
                in
                take_active cand_cap [] (Work_store.tasks model.work)
            in
            if candidates <> [] && !y < body_bot - verif_reserve then begin
              Card.draw_hairline ~pad_x:0 ~bg
                ~label:
                  (Ops_common.say model ~ko:"연결 가능 활성 작업"
                     ~en:"Active Unlinked Candidates")
                grid ~rect:content ~y:!y ~theme;
              incr y;
              let pri_st = Typography.primary ~bg theme in
              let whisper_st = Typography.whisper ~bg theme in
              List.iter
                (fun (tk : Wire_tasks.task) ->
                  if !y < body_bot - verif_reserve then begin
                    let tg, ttok, _ = Ops_common.task_badge tk in
                    let who =
                      match Ops_common.task_assignee_opt tk.status with
                      | Some a -> "@" ^ a
                      | None -> ""
                    in
                    let who_w = Grapheme.display_width who in
                    let adv1 =
                      Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                        ~max_w:content.w
                        ~style:(Typography.status ~bg theme ttok)
                        (Glyph.to_utf8 tg ^ " ")
                    in
                    let mid_w =
                      Int.max 0
                        (content.w - adv1 - (if who_w > 0 then who_w + 2 else 0))
                    in
                    ignore
                      (Ops_common.put_line ~clip:content grid
                         ~x:(content.x + adv1) ~y:!y ~max_w:mid_w
                         ~style:pri_st
                         (tk.id ^ "  " ^ tk.title));
                    if who_w > 0 && content.w > adv1 + who_w + 4 then
                      ignore
                        (Ops_common.put_line ~clip:content grid
                           ~x:(Rect.right content - who_w)
                           ~y:!y ~max_w:who_w
                           ~style:whisper_st
                           who);
                    incr y
                  end)
                candidates
            end;
            draw_verifs_section verifs_to_render
          end
          else begin
            let verif_reserve =
              if verifs_to_render <> [] && body_bot - !y >= 3 then
                Int.min (List.length verifs_to_render + 1)
                  (Int.max 3 ((body_bot - !y) / 2))
              else 0
            in
            let task_limit = Int.max 1 (body_bot - !y - verif_reserve) in
            List.iter
              (fun (tk : Wire_tasks.task) ->
                if !y < body_bot - verif_reserve then begin
                  let tg, ttok, tlbl = Ops_common.task_badge tk in
                  let v_opt =
                    List.find_opt
                      (fun (v : Wire_verification.verification_request) ->
                        String.equal v.task_id tk.id)
                      related_verifs
                  in
                  let v_badge =
                    match v_opt with
                    | Some { review_observation = Some obs; _ } ->
                        let vg, vtok, vlbl = Ops_common.review_state_badge obs.state in
                        Some (Glyph.to_utf8 vg ^ " " ^ Say.resolve model.lang vlbl, vtok)
                    | Some _ ->
                        Some
                          ( Glyph.to_utf8 Glyph.Action_required ^ " "
                            ^ Ops_common.say model ~ko:"검증" ~en:"verify"
                          , Theme.Status_attention )
                    | None -> None
                  in
                  let who =
                    match Ops_common.task_assignee_opt tk.status with
                    | Some a -> "@" ^ a
                    | None -> ""
                  in
                  let right_w =
                    let vb_w =
                      match v_badge with
                      | Some (s, _) -> Grapheme.display_width s + 2
                      | None -> 0
                    in
                    let w_w =
                      if String.length who > 0 then Grapheme.display_width who + 2
                      else 0
                    in
                    vb_w + w_w
                  in
                  let adv_g =
                    Ops_common.put_line ~clip:content grid ~x:content.x ~y:!y
                      ~max_w:content.w
                      ~style:(Typography.status ~bg ~bold:true theme ttok)
                      (Glyph.to_utf8 tg ^ " ")
                  in
                  let title_max = Int.max 8 (content.w - adv_g - right_w) in
                  let adv_id =
                    Ops_common.put_line ~clip:content grid ~x:(content.x + adv_g)
                      ~y:!y ~max_w:(Int.min 12 title_max)
                      ~style:(Typography.structure ~bg theme)
                      (tk.id ^ " ")
                  in
                  let rem_t = Int.max 0 (title_max - adv_id) in
                  ignore
                    (Ops_common.put_line ~clip:content grid
                       ~x:(content.x + adv_g + adv_id) ~y:!y ~max_w:rem_t
                       ~style:(Typography.primary ~bg theme)
                       (if rem_t >= 6 then tk.title
                        else Say.resolve model.lang tlbl));
                  let rx = ref (Rect.right content) in
                  (match v_badge with
                  | Some (bs, btok) ->
                      let bw = Grapheme.display_width bs in
                      if !rx - bw > content.x + adv_g + adv_id + 4 then begin
                        rx := !rx - bw;
                        ignore
                          (Ops_common.put_line ~clip:content grid ~x:!rx ~y:!y
                             ~max_w:bw
                             ~style:(Typography.status ~bg ~bold:true theme btok)
                             bs);
                        rx := !rx - 2
                      end
                  | None -> ());
                  if String.length who > 0 then begin
                    let ww = Grapheme.display_width who in
                    if !rx - ww > content.x + adv_g + adv_id + 6 then begin
                      rx := !rx - ww;
                      ignore
                        (Ops_common.put_line ~clip:content grid ~x:!rx ~y:!y
                           ~max_w:ww ~style:(Typography.whisper ~bg theme) who)
                    end
                  end;
                  incr y
                end)
              (List.take task_limit linked);
            (* 2. Verifications subsection *)
            draw_verifs_section verifs_to_render
          end);
      (* 3. Pinned bottom unlinked backlog bar (hairline + Amber left rail, ZERO nested box!) *)
      if show_unlinked_footer then begin
        let fy = Rect.bottom content - 3 in
        Card.draw_hairline ~pad_x:0 ~bg grid ~rect:content ~y:fy ~theme;
        Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid ~x:content.x
          ~y:(fy + 1) ~h:2 ~theme;
        let line1 = String.concat Typography.sep_dot link_warnings
        in
        ignore
          (Ops_common.put_line ~clip:content grid ~x:(content.x + 2) ~y:(fy + 1)
             ~max_w:(Int.max 0 (content.w - 2))
             ~style:(Typography.status ~bg theme Theme.Status_attention)
             line1);
        let line2 =
          Ops_common.say model
            ~ko:"Goal 미연결 Task는 완료 시 Candle 미귀속 상태로 기록됩니다"
            ~en:"Tasks without goal_id record unattributed Candles on completion"
        in
        ignore
          (Ops_common.put_line ~clip:content grid ~x:(content.x + 2) ~y:(fy + 2)
             ~max_w:(Int.max 0 (content.w - 2))
             ~style:(Typography.whisper ~bg theme)
             line2)
      end

let render_pipeline ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let goals = Work_store.filtered_goals model.work in
    let goals_read = Work_store.goals_read model.work in
    let goal_notice =
      work_read_notice model ~label:(Ops_common.say model ~ko:"목표" ~en:"Goals")
        goals_read
    in
    let task_notice =
      work_read_notice model ~label:(Ops_common.say model ~ko:"작업" ~en:"Tasks")
        model.work.planning
    in
    let goals_arr = Array.of_list goals in
    let n_goals = Array.length goals_arr in
    let zoomed = Model.is_zoomed_active model in
    let sel_goal_idx =
      let index = model.work.selected_index in
      if index < 0 || n_goals = 0 then None
      else Some (Int.min (n_goals - 1) index)
    in
    let sel_goal = Option.map (Array.unsafe_get goals_arr) sel_goal_idx in
    if zoomed then
      Work_goal_zoomed_view.render_goal_zoomed ~sel_goal ~model ~cache ~rect ~theme grid
    else
    let panes = Work_panes.goals ~bp rect model in
    let total_tasks = List.length (Work_store.tasks model.work) in
    let unlinked_n, unattributed_n = Goal_detail_layout.link_warnings model in
    let of_selected linked =
      match sel_goal with
      | None -> []
      | Some (g : Wire_goals.goal) -> linked ~goal_id:g.id model.work
    in
    let sel_linked = of_selected Work_store.goal_linked_tasks in
    let sel_related_verifs = of_selected Work_store.goal_linked_verifications in
    let link_warnings =
      let missing_links =
        if unlinked_n > 0 then
          let ratio_s =
            Int.to_string unlinked_n ^ "/" ^ Int.to_string total_tasks
          in
          Some
            (match model.lang with
             | Say.Lang_ko -> "표시 작업 " ^ ratio_s ^ "건 목표 미연결"
             | Say.Lang_en -> ratio_s ^ " shown tasks lack goal links")
        else None
      in
      let unattributed =
        if unattributed_n > 0 then
          let cs = Int.to_string unattributed_n in
          Some
            (match model.lang with
             | Say.Lang_ko -> "미귀속 Candle " ^ cs ^ "건"
             | Say.Lang_en -> cs ^ " unattributed Candles")
        else None
      in
      List.filter_map Fun.id [ missing_links; unattributed ]
    in
    let done_goals =
      List.length
        (List.filter
           (fun (g : Wire_goals.goal) ->
             match g.phase with
             | Wire_goals.Completed -> true
             | Wire_goals.Executing | Wire_goals.Verifying
             | Wire_goals.Awaiting_confirmation | Wire_goals.Dropped
             | Wire_goals.Paused _ | Wire_goals.Blocked _ ->
                 false)
           goals)
    in
    let filter_badge_lbl =
      match model.work.goal_phase_filter with
      | Work_store.Goal_filter_all -> Ops_common.say model ~ko:"전체" ~en:"All"
      | Work_store.Goal_filter_active -> Ops_common.say model ~ko:"진행" ~en:"Active"
      | Work_store.Goal_filter_verifying ->
          Ops_common.say model ~ko:"검증" ~en:"Verifying"
      | Work_store.Goal_filter_held -> Ops_common.say model ~ko:"보류" ~en:"Held"
      | Work_store.Goal_filter_closed -> Ops_common.say model ~ko:"종료" ~en:"Closed"
    in
    let sort_badge_lbl =
      match model.work.goal_sort_mode with
      | Work_store.Goal_sort_default -> Ops_common.say model ~ko:"기본순" ~en:"Default"
      | Work_store.Goal_sort_phase -> Ops_common.say model ~ko:"단계순" ~en:"Phase"
      | Work_store.Goal_sort_progress ->
          Ops_common.say model ~ko:"표시 작업 완료율순" ~en:"Task completion"
      | Work_store.Goal_sort_recent -> Ops_common.say model ~ko:"최신순" ~en:"Recent"
    in
    let filter_tone =
      if
        Work_store.equal_goal_phase_filter model.work.goal_phase_filter
          Work_store.Goal_filter_all
      then None
      else Some Theme.Status_active
    in
    let left_spec : Card.spec =
      {
        (Card.default_spec
           ~title:
             (let title =
                Ops_common.say model ~ko:"목표 파이프라인" ~en:"Goals Pipeline"
              in
              if Option.is_some goal_notice then title
              else
                title ^ " (" ^ Int.to_string done_goals ^ "/"
                ^ Int.to_string n_goals ^ ")"))
        with
        subtitle = goal_notice;
        badge =
          Some
            {
              Card.glyph = None;
              text = filter_badge_lbl ^ " · " ^ sort_badge_lbl;
              tone = filter_tone;
            };
        hotkey =
          Some
            (Ops_common.say model
               ~ko:"[Space] 단계 필터 · [S] 정렬 · [/] 검색 · [n] 새 목표"
               ~en:"[Space] Filter · [S] Sort · [/] Search · [n] New");
        focused = Pane_focus.pane_focused model 0;
      }
    in
    let l_inner = Card.draw ~cache grid ~rect:panes.list ~theme left_spec in
    if not (Rect.is_empty l_inner) then begin
      if n_goals = 0 then
        Ops_common.draw_observed_empty grid ~rect:l_inner ~theme ~lang:model.lang
          goals_read
          ~empty_msg:(Say.make ~ko:"조건에 맞는 목표가 없습니다" ~en:"No matching goals")
      else
        let cols : Table.column list =
          [
            {
              id = "phase";
              header = Say.make ~ko:"단계" ~en:"Phase";
              priority = 0;
              min_width = 10;
              max_width = Some 15;
              weight = 2;
              align = Table.Left;
            };
            {
              id = "goal";
              header = Say.make ~ko:"목표" ~en:"Goal";
              priority = 0;
              min_width = 14;
              max_width = None;
              weight = 5;
              align = Table.Left;
            };
            {
              id = "prog";
              header = Say.make ~ko:"완료/표시" ~en:"Done/Shown";
              priority = 1;
              min_width = 11;
              max_width = Some 16;
              weight = 2;
              align = Table.Right;
            };
            {
              id = "links";
              header = Say.make ~ko:"표시" ~en:"Shown";
              priority = 2;
              min_width = 5;
              max_width = Some 8;
              weight = 1;
              align = Table.Right;
            };
          ]
        in
        let sec_fg = Color.of_rgb theme.text_secondary in
        let dash_cell = Table.text_cell "—" in
        let row_at idx =
          let g = Array.unsafe_get goals_arr idx in
          let pg, ptok, plbl = Ops_common.goal_phase_badge g.phase in
          let linked = Work_store.goal_linked_tasks ~goal_id:g.id model.work in
          let progress_cell =
            match Work_store.linked_task_completion model.work linked with
            | None -> dash_cell
            | Some (done_count, total) ->
                Table.Gauge
                  {
                    ratio = Float.of_int done_count /. Float.of_int total;
                    gradient = Chart.Gradient.Efficiency;
                    label =
                      Some (Int.to_string done_count ^ "/" ^ Int.to_string total);
                  }
          in
          let link_cell =
            match task_notice with
            | Some _ -> dash_cell
            | None ->
                Table.text_cell ~fg:sec_fg (Int.to_string (List.length linked))
          in
          {
            Table.id = g.id;
            cells =
              [
                ( "phase"
                , Table.Badge
                    {
                      glyph = Some pg;
                      text = Say.resolve model.lang plbl;
                      tone = ptok;
                    } );
                ( "goal"
                , Table.text_cell ("P" ^ Int.to_string g.priority ^ " " ^ g.title) );
                ("prog", progress_cell);
                ("links", link_cell);
              ];
          }
        in
        ignore
          (Table.draw_virtual grid ~rect:l_inner ~theme
             ~caps:Ops_common.default_caps ~lang:model.lang
             ~scroll:model.work.scroll_offset ?selected:sel_goal_idx
             ~focused:(Pane_focus.pane_focused model 0)
             ~col_gap:(Layout.table_col_gap bp) ~columns:cols
             ~total_rows:n_goals row_at)
    end;
    (* Bottom-left peer card: Linked Tasks & Verifications for selected goal *)
    if not (Rect.is_empty panes.linked) then
      render_linked_tasks_card ~precomputed_linked:sel_linked
        ~precomputed_verifs:sel_related_verifs grid ~rect:panes.linked ~theme
        ~model ~cache ~sel_goal ~unlinked_n ~total_tasks ~link_warnings;
    ignore
      (Ops_common.draw_verification_read_notices grid ~rect:panes.notices ~theme
         ~lang:model.lang model.work);
    (* Right/Bottom: Rich Goal Detail Inspector (54% Wide/Std) *)
    if not (Rect.is_empty panes.detail) then
      match sel_goal with
      | None ->
          let r_spec : Card.spec =
            {
              (Card.default_spec
                 ~title:
                   (Ops_common.say model ~ko:"선택된 목표 상세"
                      ~en:"Selected Goal Detail"))
              with
              focused =
                Pane_focus.detail_pane_focused
                  ~detail_index:(if Rect.is_empty panes.linked then 1 else 2)
                  model;
            }
          in
          let r_inner = Card.draw ~cache grid ~rect:panes.detail ~theme r_spec in
          Ops_common.draw_observed_empty grid ~rect:r_inner ~theme
            ~lang:model.lang goals_read
            ~empty_msg:
              (Say.make ~ko:"목표를 선택하세요" ~en:"Select a goal to inspect")
      | Some g ->
          let pg, ptok, plbl = Ops_common.goal_phase_badge g.phase in
          let r_spec : Card.spec =
            {
              (Card.default_spec
                 ~title:(Ops_common.say model ~ko:"목표 상세" ~en:"Goal Detail"))
              with
              subtitle =
                Some
                  (match List.filter_map Fun.id [ task_notice; goal_notice ] with
                  | [] -> g.id
                  | notices -> String.concat Typography.sep_dot notices);
              badge =
                Some
                  {
                    Card.glyph = Some pg;
                    text = Say.resolve model.lang plbl;
                    tone = Some ptok;
                  };
              hotkey =
                Some
                  (if model.infra.show_raw_json then
                     Ops_common.say model ~ko:"[Space] 카드 · [↑↓] 스크롤 · [Esc] 닫기"
                       ~en:"[Space] Card · [↑↓] Scroll · [Esc] Close"
                   else
                     Ops_common.say model ~ko:"[Enter/z] 확대 · [Space] JSON · [→/Tab] 스크롤"
                       ~en:"[Enter/z] Zoom · [Space] JSON · [→/Tab] Scroll");
              focused =
                Pane_focus.detail_pane_focused
                  ~detail_index:(if Rect.is_empty panes.linked then 1 else 2)
                  model;
            }
          in
          let r_inner = Card.draw ~cache grid ~rect:panes.detail ~theme r_spec in
          if not (Rect.is_empty r_inner) then
            if model.infra.show_raw_json then
              let scrubbed = Ops_common.scrub_json_secrets (Work_dive_content.json_of_goal g) in
              let lines =
                Json_tree.flatten ~max_depth:4 ~redact_secrets:true scrubbed
              in
              let pad_x = Ops_common.pad_x_for ~model r_inner in
              ignore
                (Json_tree.draw grid ~rect:(Card.pad_inner ~pad_x r_inner) ~theme
                   ~scroll:model.nav.json_scroll_offset lines)
            else
              Goal_detail_layout.of_goal ~bp
                ~warn_links:(Rect.is_empty panes.linked)
                ~linked:sel_linked ~verifications:sel_related_verifs r_inner model g
              |> Work_goal_detail_view.draw grid ~theme ~model ~inner:r_inner
                   ~warnings:link_warnings g
