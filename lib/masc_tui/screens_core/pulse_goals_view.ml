open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
let caps = Presenter.default_capabilities

let top_contributors_summary (m : Model.t) =
  match Observed.to_option m.fleet.keepers with
  | None | Some [] -> ""
  | Some ks ->
      let score (k : Wire_keepers_roster.keeper_summary) =
        match Observed.to_option k.total_turns with Some n -> n | None -> 0
      in
      let rec top3 b1 b2 b3 = function
        | [] -> (b1, b2, b3)
        | (k : Wire_keepers_roster.keeper_summary) :: rest ->
            let s = score k in
            let better b =
              match b with None -> true | Some (_, bs) -> s > bs
            in
            if better b1 then top3 (Some (k.name, s)) b1 b2 rest
            else if better b2 then top3 b1 (Some (k.name, s)) b2 rest
            else if better b3 then top3 b1 b2 (Some (k.name, s)) rest
            else top3 b1 b2 b3 rest
      in
      let b1, b2, b3 = top3 None None None ks in
      let fmt = function
        | None -> None
        | Some (name, s) ->
            Some (if s > 0 then name ^ "(" ^ Render_util.int_s s ^ ")" else name)
      in
      String.concat ", " (List.filter_map fmt [ b1; b2; b3 ])

(* ---------- Panel C: Active Goals & 24h Daily Scorecard (Kills Left Void!) ---------- *)

let render_goals_and_scorecard_panel grid ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~(model : Model.t) ~bp =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let goals = Work_store.pulse_active_goals model.work in
    let goals_read = Work_store.goals_read model.work in
    let goals_notice =
      let text ~ko ~en = Some (Say.resolve lang (Say.make ~ko ~en)) in
      match goals_read with
      | Observed.Loading _ -> text ~ko:"목표 불러오는 중" ~en:"Loading goals"
      | Observed.Failed _ -> text ~ko:"목표 조회 실패" ~en:"Goals unavailable"
      | Observed.Value { freshness = Observed.Stale; _ } ->
          text ~ko:"목표 마지막 조회" ~en:"Last goal read"
      | Observed.Unreported | Observed.Absent ->
          text ~ko:"목표 미관측" ~en:"Goals not observed"
      | Observed.Value { freshness = Observed.Fresh; _ } -> None
    in
    let pane_focused =
      Pane_focus.body_has_focus model
      && Model.equal_pulse_pane (Model.active_pulse_pane model) Model.Pulse_goals
    in
    let title =
      Say.resolve lang
        (Say.make ~ko:"진행 중인 목표" ~en:"Active Goals")
    in
    let badge =
      if goals <> [] && Option.is_none goals_notice then
        let n_s = Render_util.int_s (List.length goals) in
        Some
          {
            Card.glyph = None;
            text =
              (match lang with
               | Say.Lang_ko -> n_s ^ " 진행"
               | Say.Lang_en -> n_s ^ " active");
            tone = Some Theme.Status_active;
          }
      else None
    in
    let inner =
      Card.draw ~cache grid ~rect ~theme
        {
          (Card.default_spec ~title) with
          badge;
          subtitle = (if goals = [] then None else goals_notice);
          hotkey =
            (if pane_focused then
               Some
                 (Say.resolve lang
                    (Say.make ~ko:"[2] 목표" ~en:"[2] Goals"))
             else None);
          focused = pane_focused;
        }
    in
    let pad_x = Layout.card_pad_x_for_width bp inner.w in
    let content = Card.pad_inner ~pad_x inner in
    if not (Rect.is_empty content) then begin
      let bg = Color.of_rgb theme.surface_1 in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let attn_st =
        Typography.status ~bg ~bold:true theme Theme.Status_attention
      in
      let planning_fresh =
        match model.work.planning with
        | Observed.Value { freshness = Observed.Fresh; _ } -> true
        | Observed.Value { freshness = Observed.Stale; _ } | Observed.Failed _ | Observed.Loading _
        | Observed.Unreported | Observed.Absent -> false
      in
      let goal_completion_tbl =
        if planning_fresh && goals <> [] then Some (Hashtbl.create 16) else None
      in
      let unlinked =
        let acc = ref 0 in
        List.iter
          (fun (tk : Wire_tasks.task) ->
            match tk.goal_link with
            | Wire_tasks.Unlinked -> incr acc
            | Wire_tasks.Linked gid -> (
                match goal_completion_tbl with
                | None -> ()
                | Some tbl ->
                    let is_done =
                      match tk.status with
                      | Wire_tasks.Done _ -> 1
                      | Wire_tasks.Todo
                      | Wire_tasks.Claimed _
                      | Wire_tasks.InProgress _
                      | Wire_tasks.AwaitingVerification _
                      | Wire_tasks.Cancelled _ -> 0
                    in
                    (match Hashtbl.find_opt tbl gid with
                     | Some (d, tot) ->
                         d := !d + is_done;
                         incr tot
                     | None -> Hashtbl.add tbl gid (ref is_done, ref 1))))
          (Work_store.tasks model.work);
        !acc
      in
      let top_c = top_contributors_summary model in
      let top_line =
        if String.equal top_c "" then ""
        else
          Say.resolve lang
            (Say.make ~ko:("상위: " ^ top_c) ~en:("Top: " ^ top_c))
      in
      let vel_line =
        match Pulse_hero_view.latest_velocity_pair model with
        | Some (u, d) ->
            Printf.sprintf "%s %s %s %s"
              (Glyph.to_utf8 Glyph.Delta_up)
              (Format_val.format_value Format_val.Count u)
              (Glyph.to_utf8 Glyph.Delta_down)
              (Format_val.format_value Format_val.Count d)
        | None -> ""
      in
      let has_top_vel =
        (not (String.equal top_line "")) || not (String.equal vel_line "")
      in
      let has_warn = unlinked > 0 in
      (* Reserve only non-redundant footer rows (top contributors / velocity
         and unlinked/unattributed warnings); 24h KPIs already live in the top
         Hero KPI Band. *)
      let score_rows =
        let want =
          (if has_top_vel then 1 else 0) + (if has_warn then 1 else 0)
        in
        if content.h >= want + 2 then want
        else if content.h >= 3 && has_warn then 1
        else 0
      in
      let goals_budget = Int.max 0 (content.h - score_rows) in
      let y = ref content.y in
      let goals_bottom = content.y + goals_budget in
      if goals_budget > 0 then begin
        if goals = [] then begin
          ignore
            (Cell_grid.put_text ~clip:content grid ~x:content.x ~y:!y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:content.w
                  (match goals_notice with
                  | Some notice -> notice
                  | None ->
                      Say.resolve lang
                        (Say.make
                           ~ko:"진행 중인 목표 없음 · [2] 파이프라인에서 생성"
                           ~en:"No active goals · create in [2] Pipeline"))));
          incr y
        end
        else
          let arr = Array.of_list goals in
          let n_goals = Array.length arr in
          let sel_goal_idx =
            if n_goals <= 0 then 0
            else Int.max 0 (Int.min (n_goals - 1) model.work.pulse_goal_index)
          in
          let show_measure = goals_budget >= (n_goals * 2) in
          let rows_per_goal = if show_measure then 2 else 1 in
          let vis_goals = Int.max 1 (goals_budget / rows_per_goal) in
          let start_goal_idx =
            if n_goals <= vis_goals then 0
            else
              Int.max 0
                (Int.min (n_goals - vis_goals) (sel_goal_idx - vis_goals + 1))
          in
          let base_pri_st = Typography.primary ~bg theme in
          let base_anchor_st = Typography.anchor ~bg theme in
          let base_ok_bold_st =
            Typography.status ~bg ~bold:true theme Theme.Status_ok
          in
          let base_act_bold_st =
            Typography.status ~bg ~bold:true theme Theme.Status_active
          in
          for i = start_goal_idx to n_goals - 1 do
            if !y < goals_bottom then begin
              let g = arr.(i) in
              let py = !y in
              let is_row_selected = Int.equal i sel_goal_idx in
              let is_sel = pane_focused && is_row_selected in
              let rbg, row_pri_st, row_anchor_st, row_struct_st,
                  row_ok_st, row_act_st, row_attn_st =
                if is_sel || is_row_selected then begin
                  let rbg =
                    Color.of_rgb
                      (if is_sel then theme.selection_bg else theme.surface_2)
                  in
                  let pri = Typography.primary ~bg:rbg theme in
                  let row_full = Rect.make ~x:inner.x ~y:py ~w:inner.w ~h:1 in
                  Cell_grid.fill_rect ~clip:inner grid ~rect:row_full ~style:pri ();
                  let rail_st =
                    if is_sel then Typography.accent ~bg:rbg ~bold:true theme
                    else
                      Style.make ~fg:(Color.of_rgb theme.border_inactive)
                        ~bg:rbg ()
                  in
                  Cell_grid.put_glyph ~clip:row_full grid ~x:inner.x ~y:py
                    ~style:rail_st Glyph.Left_rail;
                  ( rbg,
                    pri,
                    Typography.anchor ~bg:rbg theme,
                    Typography.structure ~bg:rbg theme,
                    Typography.status ~bg:rbg ~bold:true theme Theme.Status_ok,
                    Typography.status ~bg:rbg ~bold:true theme Theme.Status_active,
                    Typography.status ~bg:rbg ~bold:true theme
                      Theme.Status_attention )
                end
                else
                  ( bg,
                    base_pri_st,
                    base_anchor_st,
                    struct_st,
                    base_ok_bold_st,
                    base_act_bold_st,
                    attn_st )
              in
              let row_r = Rect.make ~x:content.x ~y:py ~w:content.w ~h:1 in
              let phase_g, phase_st =
                match g.phase with
                | Wire_goals.Awaiting_confirmation ->
                    (Glyph.Action_required, row_attn_st)
                | Wire_goals.Verifying -> (Glyph.Live_working, row_act_st)
                | Wire_goals.Executing
                | Wire_goals.Completed
                | Wire_goals.Dropped
                | Wire_goals.Paused _
                | Wire_goals.Blocked _ ->
                    (Glyph.Live_healthy, row_ok_st)
              in
              let completion =
                match goal_completion_tbl with
                | None -> None
                | Some tbl -> (
                    match Hashtbl.find_opt tbl g.id with
                    | Some (d, tot) when !tot > 0 -> Some (!d, !tot)
                    | Some _ | None -> None)
              in
              let cnt_txt =
                match completion, g.phase with
                | Some (done_count, total), _ -> (
                    match lang with
                    | Say.Lang_ko ->
                        "표시 " ^ Render_util.int_s done_count ^ "/" ^ Render_util.int_s total
                    | Say.Lang_en ->
                        Render_util.int_s done_count ^ "/" ^ Render_util.int_s total ^ " shown")
                | None, Wire_goals.Awaiting_confirmation ->
                    Say.resolve lang (Say.make ~ko:"확정 대기" ~en:"confirm")
                | None, Wire_goals.Verifying ->
                    Say.resolve lang (Say.make ~ko:"검증 단계" ~en:"verification")
                | None, (Wire_goals.Executing | Wire_goals.Completed | Wire_goals.Dropped
                        | Wire_goals.Paused _ | Wire_goals.Blocked _) ->
                    Glyph.to_utf8 Glyph.Missing_absent
              in
              let cnt_w = Grapheme.display_width cnt_txt in
              let bar_w = if content.w >= 42 && Option.is_some completion then 8 else 0 in
              let right_total_w =
                cnt_w + (if bar_w > 0 then bar_w + 1 else 0)
              in
              let p_adv =
                Cell_grid.put_text ~clip:row_r grid ~x:content.x ~y:py
                  ~style:phase_st
                  (Glyph.to_utf8 phase_g ^ " P" ^ Render_util.int_s g.priority ^ " ")
              in
              let tx = content.x + p_adv in
              let right_x = Rect.right content - right_total_w in
              let title_w = Int.max 0 (right_x - tx - 2) in
              if title_w > 3 then
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:tx ~y:py
                     ~style:
                       (if is_sel then row_anchor_st
                        else
                          match g.phase with
                          | Wire_goals.Awaiting_confirmation -> row_anchor_st
                          | Wire_goals.Executing
                          | Wire_goals.Verifying
                          | Wire_goals.Completed
                          | Wire_goals.Dropped
                          | Wire_goals.Paused _
                          | Wire_goals.Blocked _ ->
                              row_pri_st)
                     (Grapheme.truncate_to_width ~max_width:title_w g.title));
              (match completion with
              | Some (done_count, total) when bar_w > 0 && right_x > tx ->
                  ignore
                    (Chart.draw_ratio_bar_run ~clip:row_r grid ~x:right_x ~y:py
                       ~width:bar_w ~theme ~bg:rbg ~unicode:caps.unicode_blocks
                       ~gradient:Chart.Gradient.Efficiency
                       ~ratio:(float_of_int done_count /. float_of_int total))
              | Some _ | None -> ());
              let cx = Rect.right content - cnt_w in
              if cx > tx then
                ignore
                  (Cell_grid.put_text ~clip:row_r grid ~x:cx ~y:py
                     ~style:row_struct_st cnt_txt);
              incr y;
              if show_measure && !y < goals_bottom && not (String.equal (String.trim g.measure) "") then begin
                let mr = Rect.make ~x:(content.x + 2) ~y:!y ~w:(Int.max 0 (content.w - 2)) ~h:1 in
                ignore
                  (Cell_grid.put_text ~clip:mr grid ~x:mr.x ~y:!y ~style:whisper_st
                     (Grapheme.truncate_to_width ~max_width:mr.w g.measure));
                incr y
              end
            end
          done
      end;
      if score_rows > 0 then begin
        let cy = ref (Rect.bottom content - score_rows) in
        let show_top_row =
          has_top_vel && ((not has_warn) || score_rows >= 2)
        in
        if show_top_row && !cy < Rect.bottom content then begin
          let r2 = Rect.make ~x:content.x ~y:!cy ~w:content.w ~h:1 in
          Render_util.put_left_right grid ~clip:r2 ~y:!cy ~left_text:top_line
            ~left_style:struct_st ~right_text:vel_line ~right_style:whisper_st;
          incr cy
        end;
        if has_warn && !cy < Rect.bottom content then begin
          let r3 = Rect.make ~x:content.x ~y:!cy ~w:content.w ~h:1 in
          Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid ~x:content.x
            ~y:!cy ~h:1 ~theme;
          let warn =
            Printf.sprintf "%s %s"
              (Glyph.to_utf8 Glyph.Warning_triangle)
              (match lang with
               | Say.Lang_ko -> "미연결 작업 " ^ Render_util.int_s unlinked ^ "건"
               | Say.Lang_en -> Render_util.int_s unlinked ^ " unlinked tasks")
          in
          ignore
            (Cell_grid.put_text ~clip:r3 grid ~x:(content.x + 2) ~y:!cy
               ~style:attn_st
               (Grapheme.truncate_to_width
                  ~max_width:(Int.max 0 (content.w - 2))
                  warn))
        end
      end
    end
