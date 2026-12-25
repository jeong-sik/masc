open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let work_read_notice (model : Model.t) ~label read =
  Ops_common.observed_read_notice ~lang:model.lang read
  |> Option.map (fun notice -> label ^ " " ^ notice)

let criterion_badge_text ~lang = function
  | Wire_goals.Criterion_valid ->
      ( Glyph.to_utf8 Glyph.Check_mark ^ " "
        ^ Say.resolve lang
            (Say.make ~ko:"기준 검증 완료"
               ~en:"Criterion validated")
      , Theme.Status_ok )
  | Wire_goals.Criterion_pending ->
      ( Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
        ^ Say.resolve lang
            (Say.make ~ko:"기준 심사 대기" ~en:"Criterion review pending")
      , Theme.Status_active )
  | Wire_goals.Criterion_invalid reason ->
      ( Glyph.to_utf8 Glyph.Live_failing ^ " "
        ^ Say.resolve lang
            (Say.make ~ko:("기준 부적합: " ^ reason) ~en:("Invalid: " ^ reason))
      , Theme.Status_critical )
  | Wire_goals.Criterion_unavailable reason ->
      ( Glyph.to_utf8 Glyph.Missing_unreported ^ " "
        ^ Say.resolve lang
            (Say.make ~ko:("심사 불가: " ^ reason) ~en:("Unavailable: " ^ reason))
      , Theme.Status_attention )

(* --- Sub-Tab 1: Pipeline (Adaptive Goals + Linked Tasks & Verifications + Rich Goal Inspector) --- *)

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
    let left_rect, right_rect =
      if rect.w >= 96 then
        let ratio =
          Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.46 model
        in
        match
          Layout.split_h_bp bp rect [ Layout.Ratio ratio; Layout.Flex 1 ]
        with
        | [ l; r ] -> (l, r)
        | _ -> (rect, Rect.empty)
      else
        let top_h =
          Int.min (Int.max 5 (rect.h / 2))
            (Layout.adaptive_list_height ~items:n_goals ~overhead:4
               ~min_h:5 ~max_h:10 ())
        in
        match Layout.split_v_bp bp rect [ Layout.Fixed top_h; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (rect, Rect.empty)
    in
    (* Single pass over all tasks: total count, unlinked count, per-goal
       completion counts, and selected goal's linked tasks. *)
    let sel_goal_id = Option.map (fun (g : Wire_goals.goal) -> g.id) sel_goal in
    let goal_task_counts : (string, int ref * int ref) Hashtbl.t =
      Hashtbl.create 16
    in
    let total_tasks_r = ref 0 in
    let unlinked_r = ref 0 in
    let sel_linked_rev = ref [] in
    List.iter
      (fun (tk : Wire_tasks.task) ->
        incr total_tasks_r;
        match tk.goal_link with
        | Wire_tasks.Unlinked -> incr unlinked_r
        | Wire_tasks.Linked gid ->
            let d = if Ops_common.task_is_done tk.status then 1 else 0 in
            (match Hashtbl.find_opt goal_task_counts gid with
            | Some (done_r, tot_r) ->
                done_r := !done_r + d;
                incr tot_r
            | None -> Hashtbl.add goal_task_counts gid (ref d, ref 1));
            (match sel_goal_id with
            | Some sg when String.equal sg gid ->
                sel_linked_rev := tk :: !sel_linked_rev
            | Some _ | None -> ()))
      (Work_store.tasks model.work);
    let total_tasks = !total_tasks_r in
    let unlinked_n = !unlinked_r in
    let sel_linked = List.rev !sel_linked_rev in
    let sel_related_verifs =
      match sel_linked with
      | [] -> []
      | linked -> (
          match Work_store.verifications_list model.work with
          | [] -> []
          | verifs ->
              let id_tbl = Hashtbl.create (Int.max 8 (List.length linked)) in
              List.iter
                (fun (tk : Wire_tasks.task) -> Hashtbl.replace id_tbl tk.id ())
                linked;
              List.filter
                (fun (v : Wire_verification.verification_request) ->
                  Hashtbl.mem id_tbl v.task_id)
                verifs)
    in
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
        match Observed.to_option model.work.candle_ledger with
        | Some ledger when ledger.diagnostics.unattributed_count > 0 ->
            let cs = Int.to_string ledger.diagnostics.unattributed_count in
            Some
              (match model.lang with
               | Say.Lang_ko -> "미귀속 Candle " ^ cs ^ "건"
               | Say.Lang_en -> cs ^ " unattributed Candles")
        | Some _ | None -> None
      in
      List.filter_map Fun.id [ missing_links; unattributed ]
    in
    let done_goals =
      let acc = ref 0 in
      for i = 0 to n_goals - 1 do
        match (Array.unsafe_get goals_arr i).phase with
        | Wire_goals.Completed -> incr acc
        | Wire_goals.Executing
        | Wire_goals.Verifying
        | Wire_goals.Awaiting_confirmation
        | Wire_goals.Dropped
        | Wire_goals.Paused _
        | Wire_goals.Blocked _ ->
            ()
      done;
      !acc
    in
    (* Anti-Void Adaptive Height: clamp(goal_count + 4, 6, 12) for Goals,
       reclaiming the entire bottom-left space for Linked Tasks & Verifications! *)
    let goals_rect, linked_card_rect =
      if
        Pane_layout.work_pipeline_has_linked_card model
        && rect.w >= 96 && left_rect.h >= 14
      then
        let want_h =
          Layout.adaptive_list_height ~items:n_goals ~overhead:4
            ~min_h:6 ~max_h:12 ()
        in
        let clamped_h = Int.min want_h (left_rect.h - 6) in
        match
          Layout.split_v_bp bp left_rect
            [ Layout.Fixed clamped_h; Layout.Flex 1 ]
        with
        | [ t; b ] -> (t, b)
        | _ -> (left_rect, Rect.empty)
      else (left_rect, Rect.empty)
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
    let l_inner = Card.draw ~cache grid ~rect:goals_rect ~theme left_spec in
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
        let planning_fresh =
          match model.work.planning with
          | Observed.Value { freshness = Observed.Fresh; _ } -> true
          | Observed.Value { freshness = Observed.Stale; _ } | Observed.Failed _ | Observed.Loading _
          | Observed.Unreported | Observed.Absent -> false
        in
        let sec_fg = Color.of_rgb theme.text_secondary in
        let dash_cell = Table.text_cell "—" in
        let row_at idx =
          let g = Array.unsafe_get goals_arr idx in
          let pg, ptok, plbl = Ops_common.goal_phase_badge g.phase in
          let done_count, total_linked =
            match Hashtbl.find_opt goal_task_counts g.id with
            | Some (d, tot) -> (!d, !tot)
            | None -> (0, 0)
          in
          let progress_cell =
            if (not planning_fresh) || total_linked = 0 then dash_cell
            else
              Table.Gauge
                {
                  ratio = Float.of_int done_count /. Float.of_int total_linked;
                  gradient = Chart.Gradient.Efficiency;
                  label =
                    Some
                      (Int.to_string done_count ^ "/"
                      ^ Int.to_string total_linked);
                }
          in
          let link_cell =
            match task_notice with
            | Some _ -> dash_cell
            | None -> Table.text_cell ~fg:sec_fg (Int.to_string total_linked)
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
    if not (Rect.is_empty linked_card_rect) then
      render_linked_tasks_card ~precomputed_linked:sel_linked
        ~precomputed_verifs:sel_related_verifs grid ~rect:linked_card_rect ~theme
        ~model ~cache ~sel_goal ~unlinked_n ~total_tasks ~link_warnings;
    let right_rect =
      if Rect.is_empty linked_card_rect && not (Rect.is_empty right_rect) then
        let notices =
          Ops_common.draw_verification_read_notices grid
            ~rect:{ right_rect with h = Int.min 3 (Int.max 1 (right_rect.h - 3)) }
            ~theme ~lang:model.lang model.work
        in
        { right_rect with y = right_rect.y + notices; h = right_rect.h - notices }
      else right_rect
    in
    (* Right/Bottom: Rich Goal Detail Inspector (54% Wide/Std) *)
    if not (Rect.is_empty right_rect) then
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
                  ~detail_index:(if Rect.is_empty linked_card_rect then 1 else 2)
                  model;
            }
          in
          let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme r_spec in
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
                  ~detail_index:(if Rect.is_empty linked_card_rect then 1 else 2)
                  model;
            }
          in
          let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme r_spec in
          if not (Rect.is_empty r_inner) then begin
            let bg = Color.of_rgb theme.surface_1 in
            let pad_x = Ops_common.pad_x_for ~model r_inner in
            let content = Card.pad_inner ~pad_x r_inner in
            if model.infra.show_raw_json then begin
              let scrubbed = Ops_common.scrub_json_secrets (Work_dive_content.json_of_goal g) in
              let lines =
                Json_tree.flatten ~max_depth:4 ~redact_secrets:true scrubbed
              in
              ignore
                (Json_tree.draw grid ~rect:content ~theme
                   ~scroll:model.nav.json_scroll_offset lines)
            end
            else begin
            let y = ref r_inner.y in
            let bottom = Rect.bottom r_inner in
            let linked = sel_linked in
            let related_verifs = sel_related_verifs in
            let rejected_verif =
              List.find_opt
                (fun v -> Wire_verification.verification_outcome v = Verification_rejected)
                related_verifs
            in
            let crit_txt, crit_tok =
              criterion_badge_text ~lang:model.lang g.criterion_verdict
            in
            (* 1. Elevated Summary Header Band (surface_2) *)
            if r_inner.h >= 8 then begin
              let right_meta =
                match g.due_date, g.updated_at with
                | Some d, _ ->
                    Ops_common.say model
                      ~ko:(Printf.sprintf "마감 %s" d)
                      ~en:(Printf.sprintf "due %s" d)
                | None, Some u -> u
                | None, None -> ""
              in
              Card.draw_section_band ~pad_x grid
                ~rect:(Rect.make ~x:r_inner.x ~y:!y ~w:r_inner.w ~h:2)
                ~theme
                ~left_title:(Printf.sprintf "P%d  %s" g.priority g.title)
                ~right_meta
                ~subtitle:crit_txt
                ();
              y := !y + 2 + (if r_inner.h >= 16 then 1 else 0)
            end
            else if !y < bottom then begin
              Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg
                ~label_w:12
                ~key:(Ops_common.say model ~ko:"성공조건" ~en:"Criterion")
                ~value:crit_txt ~val_fg:(Theme.status_color theme crit_tok) ();
              incr y
            end;
            let action_h = if bottom - !y >= 4 then 2 else if bottom - !y >= 2 then 1 else 0 in
            let body_bot = bottom - action_h in
            (* 2. Pipeline Stage Stepper *)
            if !y < body_bot then begin
              let step_rect =
                Rect.make ~x:content.x ~y:!y ~w:content.w
                  ~h:(Int.min 2 (body_bot - !y))
              in
              let step_used =
                Work_goal_zoomed_view.draw_goal_pipeline_stepper grid ~rect:step_rect ~theme ~model
                  g.phase
              in
              y := !y + step_used + (if body_bot - !y >= 12 then 1 else 0)
            end;
            (match Work_store.linked_task_completion model.work linked,
                   Observed.observed_at model.work.planning with
            | Some (done_count, total), Some observed_at when body_bot - !y >= 5 ->
              let gauge_rect = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:2 in
              let gauge_spec : Chart.Spec.t =
                {
                  title = Say.make ~ko:"표시된 연결 작업" ~en:"Linked Task Rows";
                  kind =
                    Chart.Spec.Ratio_gauge
                      {
                        used = Observed.known ~observed_at (Float.of_int done_count);
                        limit = Observed.known ~observed_at (Float.of_int total);
                        unit = Format_val.Count;
                        gradient = Chart.Gradient.Efficiency;
                        reset_hint = None;
                      };
                  hotkey_hint = None;
                }
              in
              ignore
                (Chart.draw grid ~rect:gauge_rect ~theme
                   ~caps:Ops_common.default_caps ~lang:model.lang
                   ~show_title:false gauge_spec);
              y := !y + gauge_rect.h
            | Some _, (Some _ | None) | None, (Some _ | None) -> ());
            (* 4. Tier-4 italic review note & timestamps *)
            (match Wire_goals.review_text g with
            | Some note
              when !y < body_bot && not (String.equal (String.trim note) "") ->
                let ts_part =
                  match g.last_review_at with
                  | Some t -> Typography.sep_dot ^ t
                  | None -> ""
                in
                Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg
                  ~label_w:12
                  ~key:(Ops_common.say model ~ko:"심사 노트" ~en:"Review Note")
                  ~value:(note ^ ts_part) ~val_fg:theme.text_muted
                  ~val_attrs:Attr.italic ();
                incr y
            | Some _ | None -> ());
            (* 5. Compact unlinked warning on narrow viewports where bottom-left card isn't shown *)
            if
              Rect.is_empty linked_card_rect
              && link_warnings <> []
              && !y < body_bot
            then begin
              Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid
                ~x:content.x ~y:!y ~h:1 ~theme;
              let w_line = String.concat Typography.sep_dot link_warnings in
              ignore
                (Ops_common.put_line ~clip:content grid ~x:(content.x + 2) ~y:!y
                   ~max_w:(Int.max 0 (content.w - 2))
                   ~style:(Typography.status ~bg theme Theme.Status_attention)
                   w_line);
              incr y
            end;
            (* 6. Criteria breakdown hairline + Markdown Measure & Procedure *)
            let rem_h = Int.max 0 (body_bot - !y) in
            let diff_h =
              match rejected_verif with
              | Some _ when rem_h >= 10 -> Int.min 6 (rem_h / 3)
              | Some _ | None -> 0
            in
            let ev_h =
              match rejected_verif, related_verifs with
              | None, _ :: _ when rem_h >= 9 -> Int.min 4 (rem_h / 3)
              | _ -> 0
            in
            let md_avail = Int.max 0 (rem_h - diff_h - ev_h) in
            if md_avail >= 3 then begin
              Card.draw_hairline ~pad_x:0 ~bg
                ~label:
                  (Ops_common.say model ~ko:"성공 조건 · 측정 절차"
                     ~en:"Success Criteria & Procedure")
                grid ~rect:content ~y:!y ~theme;
              incr y;
              let md_h = Int.max 0 (md_avail - 1) in
              let md_rect =
                Rect.make ~x:content.x ~y:!y ~w:content.w ~h:md_h
              in
              let md_src =
                "**"
                ^ (match model.lang with
                   | Say.Lang_ko -> "성공 조건"
                   | Say.Lang_en -> "Success Measure")
                ^ ":** "
                ^ Ops_common.rewrite_masc_links_for_markdown g.measure
                ^ "\n\n**"
                ^ (match model.lang with
                   | Say.Lang_ko -> "측정 절차"
                   | Say.Lang_en -> "Procedure")
                ^ ":** "
                ^ Ops_common.rewrite_masc_links_for_markdown g.procedure
              in
              ignore
                (Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                   ~scroll:model.work.detail_scroll_offset md_src);
              y := !y + md_h
            end
            else if md_avail >= 1 then begin
              let md_rect =
                Rect.make ~x:content.x ~y:!y ~w:content.w ~h:md_avail
              in
              let md_src =
                Ops_common.rewrite_masc_links_for_markdown
                  (g.measure ^ " · " ^ g.procedure)
              in
              ignore
                (Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                   ~scroll:model.work.detail_scroll_offset md_src);
              y := !y + md_avail
            end;
            (* 7. Acceptance Evidence or Structured Rejection Diff (strictly scoped to THIS goal!) *)
            (match rejected_verif with
            | Some rv when diff_h >= 2 && !y < body_bot ->
                Card.draw_hairline ~pad_x:0 ~bg
                  ~label:
                    (Ops_common.say model ~ko:"검증 반려 Diff"
                       ~en:"Rejection Diff")
                  grid ~rect:content ~y:!y ~theme;
                incr y;
                let drect =
                  Rect.make ~x:content.x ~y:!y ~w:content.w
                    ~h:(Int.max 0 (Int.min (diff_h - 1) (body_bot - !y)))
                in
                let rows = Work_verification_parts.build_rejection_diff_rows ~model rv in
                ignore
                  (Diff.draw grid ~rect:drect ~theme
                     ~scroll:model.work.detail_scroll_offset rows);
                y := !y + drect.h
            | Some _ | None -> (
                match related_verifs with
                | v :: _ when ev_h >= 2 && !y < body_bot ->
                    Card.draw_hairline ~pad_x:0 ~bg
                      ~label:
                        (Ops_common.say model ~ko:"제출 증거"
                           ~en:"Submitted Evidence")
                      grid ~rect:content ~y:!y ~theme;
                    incr y;
                    let lines, tone, glyph =
                      match v.submitted_evidence with
                      | Wire_verification.Submitted [] ->
                          ([Ops_common.say model ~ko:"제출된 증거 없음" ~en:"No evidence submitted"],
                           Theme.Status_historical, Glyph.Missing_unreported)
                      | Submitted lines -> (lines, Theme.Status_active, Glyph.Separator_dot)
                      | Submission_gap gap ->
                          ([Work_store.submission_gap_text ~lang:model.lang gap],
                           Theme.Status_attention, Glyph.Missing_unreported)
                    in
                    List.iter
                      (fun ev ->
                        if !y < body_bot then begin
                          ignore
                            (Ops_common.put_line ~clip:content grid ~x:content.x
                               ~y:!y ~max_w:content.w
                               ~style:(Typography.status ~bg theme tone)
                               (Glyph.to_utf8 glyph ^ " " ^ ev));
                          incr y
                        end)
                      (List.take (Int.max 0 (body_bot - !y)) lines)
                | _ -> ()));
            (* 8. Pinned Keycap Action Bar *)
            if action_h >= 1 then begin
              if action_h >= 2 then
                Card.draw_hairline ~pad_x:0 ~bg grid ~rect:content
                  ~y:(bottom - 2) ~theme;
              let stop_lbl =
                match g.phase with
                | Wire_goals.Paused _ -> Ops_common.say model ~ko:"중단" ~en:"Drop"
                | Wire_goals.Executing
                | Wire_goals.Verifying
                | Wire_goals.Awaiting_confirmation
                | Wire_goals.Blocked _
                | Wire_goals.Completed
                | Wire_goals.Dropped ->
                    Ops_common.say model ~ko:"일시정지" ~en:"Pause"
              in
              let keys =
                match g.phase with
                | Wire_goals.Awaiting_confirmation ->
                    [
                      ("a", Ops_common.say model ~ko:"완료 확정" ~en:"Confirm");
                      ("Enter/z", Ops_common.say model ~ko:"확대" ~en:"Zoom");
                      ("x", stop_lbl);
                    ]
                | Wire_goals.Paused _ ->
                    [
                      ("a", Ops_common.say model ~ko:"재개" ~en:"Resume");
                      ("Enter/z", Ops_common.say model ~ko:"확대" ~en:"Zoom");
                      ("x", stop_lbl);
                    ]
                | Wire_goals.Blocked _ ->
                    [
                      ("a", Ops_common.say model ~ko:"차단 해제" ~en:"Unblock");
                      ("Enter/z", Ops_common.say model ~ko:"확대" ~en:"Zoom");
                      ("x", stop_lbl);
                    ]
                | Wire_goals.Completed | Wire_goals.Dropped ->
                    [
                      ("a", Ops_common.say model ~ko:"다시 열기" ~en:"Reopen");
                      ("Enter/z", Ops_common.say model ~ko:"확대" ~en:"Zoom");
                    ]
                | Wire_goals.Executing | Wire_goals.Verifying ->
                    [
                      ("Enter/z", Ops_common.say model ~ko:"확대" ~en:"Zoom");
                      ("c", Ops_common.say model ~ko:"검증 요청" ~en:"Verify");
                      ("x", stop_lbl);
                    ]
              in
              ignore
                (Ops_common.draw_keycap_bar grid
                   ~rect:
                     (Rect.make ~x:content.x ~y:(bottom - 1) ~w:content.w ~h:1)
                   ~theme ~bg keys)
            end
            end
          end
