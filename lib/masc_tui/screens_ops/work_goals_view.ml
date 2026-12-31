open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let work_read_notice (model : Model.t) ~label read =
  Ops_common.observed_read_notice ~lang:model.lang read
  |> Option.map (fun notice -> label ^ " " ^ notice)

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
      Work_goal_zoomed_view.render_goal_zoomed ~model ~cache ~rect ~theme grid
    else
    let panes = Work_panes.goals ~bp rect model in
    let total_tasks = List.length (Work_store.tasks model.work) in
    let unlinked_n, unattributed_n = Goal_detail_layout.link_warnings model in
    let links = Goal_links_layout.links_of sel_goal model.work in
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
          Ops_common.say model ~ko:"작업 완료율순" ~en:"Task completion"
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
        let sec_fg = Color.of_rgb theme.text_secondary in
        let dash_cell = Table.text_cell "—" in
        let row_at idx =
          let g = Array.unsafe_get goals_arr idx in
          let pg, ptok, plbl = Ops_common.goal_phase_badge g.phase in
          let counts = Work_store.goal_task_counts ~goal_id:g.id model.work in
          let progress_cell =
            match counts with
            | None -> dash_cell
            | Some (Error _) ->
                Table.text_cell
                  ~fg:(Color.of_rgb (Theme.status_color theme Theme.Status_attention))
                  (Ops_common.say model ~ko:"집계 실패" ~en:"not counted")
            | Some (Ok ({ total; done_count } as counts)) -> (
                match Work_store.completion_ratio counts with
                | None -> dash_cell
                | Some ratio ->
                    Table.Gauge
                      {
                        ratio;
                        gradient = Chart.Gradient.Efficiency;
                        label =
                          Some (Int.to_string done_count ^ "/" ^ Int.to_string total);
                      })
          in
          let link_cell =
            match counts with
            | None | Some (Error _) -> dash_cell
            | Some (Ok { total; _ }) -> Table.text_cell ~fg:sec_fg (Int.to_string total)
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
             ~col_gap:(Layout.table_col_gap bp)
             ~columns:Work_table_columns.goals
             ~total_rows:n_goals row_at)
    end;
    (* Bottom-left peer card: Linked Tasks & Verifications for selected goal *)
    if not (Rect.is_empty panes.linked) then
      Work_goal_links_view.draw { grid; theme; model } ~cache ~rect:panes.linked
        ~warnings:link_warnings links;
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
              Work_json_card.draw_in grid ~inner:r_inner ~theme ~model (Goal g)
            else
              Goal_detail_layout.of_goal ~bp
                ~warn_links:(Rect.is_empty panes.linked)
                ~verifications:links.verifications r_inner model g
              |> Work_goal_detail_view.draw grid ~theme ~model ~inner:r_inner
                   ~warnings:link_warnings g
