open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* Cells of the longest value [Format_val.format_age_short] prints for a wait
   under a thousand days: "100d23h". *)
let age_col_width = 7

(* --- Sub-Tab 2: Tasks --- *)

(* The label, the text and the ink of one row above the description. *)
let task_fact_text ~(theme : Theme.t) ~(model : Model.t) (tk : Wire_tasks.task)
    (fact : Task_detail_layout.fact) =
  let say = Ops_common.say model in
  match fact with
  | Started ->
      let started_at =
        Option.value
          (Wire_tasks.started_at tk.status)
          ~default:(Glyph.to_utf8 Glyph.Missing_absent)
      in
      ( say ~ko:"시작 시각" ~en:"Started"
      , started_at
      , theme.text_muted
      , Some Attr.italic )
  | Goal_link -> (
      let key = say ~ko:"목표 연결" ~en:"Goal Link" in
      match tk.goal_link with
      | Wire_tasks.Linked goal_id ->
          (key, Glyph.to_utf8 Glyph.Check_mark ^ " " ^ goal_id, theme.status_ok, None)
      | Wire_tasks.Unlinked ->
          ( key
          , Glyph.to_utf8 Glyph.Warning_triangle ^ " "
            ^ say ~ko:"미연결 (1회 연결 가능)" ~en:"Unlinked (assignable once)"
          , theme.status_attention
          , None ))
  | Awaiting_verification { verification_id; submitted_at } ->
      ( say ~ko:"검증 ID" ~en:"Verify ID"
      , verification_id ^ " · " ^ submitted_at
      , theme.status_attention
      , None )
  | Completed { completed_at; notes } ->
      ( say ~ko:"완료 시각" ~en:"Completed"
      , completed_at ^ Option.fold ~none:"" ~some:(( ^ ) " · ") notes
      , theme.text_muted
      , Some Attr.italic )
  | Evidence { request; notice } ->
      let evidence =
        Option.map
          (fun (request : Wire_verification.verification_request) ->
            match request.submitted_evidence with
            | Wire_verification.Submitted [] ->
                ( say ~ko:"제출된 증거 없음" ~en:"No evidence submitted"
                , theme.status_active )
            | Submitted lines -> (String.concat ", " lines, theme.status_active)
            | Submission_gap gap ->
                ( Work_store.submission_gap_text ~lang:model.lang gap
                , theme.status_attention ))
          request
      in
      let value, ink =
        match Option.map (Say.resolve model.lang) notice, evidence with
        | None, Some evidence -> evidence
        | Some notice, Some (text, _) ->
            (notice ^ Typography.sep_dot ^ text, theme.status_attention)
        | Some notice, None -> (notice, theme.status_attention)
        | None, None -> ("", theme.text_muted)
      in
      (say ~ko:"검증 증거" ~en:"Evidence", value, ink, None)

let render_tasks ?(on_selected = fun _ -> ()) ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let report_selection selected =
      Option.iter (fun (task : Wire_tasks.task) -> on_selected task.id) selected
    in
    if Model.is_zoomed_active model then begin
      Work_task_zoomed_view.render ~model ~cache ~rect ~theme grid;
      report_selection (Work_store.selected_task model.work)
    end
    else
    let bp = Ops_common.layout_bp model in
    let filtered_tasks = Work_store.filtered_tasks model.work in
    let tasks_arr = Array.of_list filtered_tasks in
    let n_tasks = Array.length tasks_arr in
    let task_sel_opt =
      if n_tasks > 0 then
        Some (Int.max 0 (Int.min (n_tasks - 1) model.work.selected_index))
      else None
    in
    let sel_task = Option.map (Array.unsafe_get tasks_arr) task_sel_opt in
    let bg = Color.of_rgb theme.surface_0 in
    let all_tasks = Work_store.tasks model.work in
    let verification_counts = Work_store.verification_pass_summary model.work in
    (* Each chip counts the rows it would show: the same list and the same
       predicate as the rows below. The planning read also carries totals for
       the whole backlog. The task list is a separate read and can hold fewer
       rows, so mixing the two put "All 648" next to "Done 664". *)
    let all_tasks_n, active_n, verify_n, todo_n, unlinked_n, done_n =
      let tot = ref 0
      and act = ref 0
      and ver = ref 0
      and td = ref 0
      and unl = ref 0
      and dn = ref 0 in
      List.iter
        (fun (tk : Wire_tasks.task) ->
          incr tot;
          if Work_store.task_matches_status Work_store.Status_active tk then
            incr act;
          if
            Work_store.task_matches_status
              Work_store.Status_awaiting_verification tk
          then incr ver;
          if Work_store.task_matches_status Work_store.Status_todo tk then
            incr td;
          if Work_store.task_matches_status Work_store.Status_unlinked tk then
            incr unl;
          if Work_store.task_matches_status Work_store.Status_done tk then
            incr dn)
        all_tasks;
      (!tot, !act, !ver, !td, !unl, !dn)
    in
    (* The task list holds every open task and only the latest finished ones.
       When the backlog counts more finished tasks than the list has rows for,
       the chip says both: the rows it would show, of the backlog's total. *)
    let done_text =
      match Work_store.effective_task_counts model.work with
      | Some backlog when backlog.Wire_planning.done_total > done_n ->
          Int.to_string done_n ^ "/"
          ^ Int.to_string backlog.Wire_planning.done_total
      | Some _ | None -> Int.to_string done_n
    in
    let { chips = pill_rect; list = tasks_rect; detail = detail_rect } :
        Work_panes.tasks =
      Work_panes.tasks ~bp rect model
    in
    let status = model.work.task_status_filter in
    let is_status f = Work_store.equal_task_status_filter status f in
    let pills =
      if pill_rect.w < 105 then
        let active_label, active_count, active_tone =
          match status with
          | Work_store.Status_all ->
              ( Ops_common.say model ~ko:"전체" ~en:"All"
              , Int.to_string all_tasks_n
              , None )
          | Work_store.Status_active ->
              ( Ops_common.say model ~ko:"진행" ~en:"Active"
              , Int.to_string active_n
              , Some Theme.Status_active )
          | Work_store.Status_awaiting_verification ->
              ( Ops_common.say model ~ko:"검증 대기" ~en:"Awaiting verification"
              , Int.to_string verify_n
              , Some Theme.Status_attention )
          | Work_store.Status_todo ->
              ( Say.resolve model.lang Ops_common.task_todo_word
              , Int.to_string todo_n
              , None )
          | Work_store.Status_unlinked ->
              ( Ops_common.say model ~ko:"미연결" ~en:"Unlinked"
              , Int.to_string unlinked_n
              , Some Theme.Status_attention )
          | Work_store.Status_done ->
              ( Ops_common.say model ~ko:"완료" ~en:"Done"
              , done_text
              , Some Theme.Status_ok )
        in
        [
          ( (match model.lang with
             | Say.Lang_ko -> "상태: "
             | Say.Lang_en -> "Status: ")
            ^ active_label ^ " (" ^ active_count ^ ") [v]"
          , true
          , active_tone );
        ]
      else
        [
          ( (match model.lang with
             | Say.Lang_ko -> "전체 "
             | Say.Lang_en -> "All ")
            ^ Int.to_string all_tasks_n
          , is_status Work_store.Status_all
          , None );
          ( (match model.lang with
             | Say.Lang_ko -> "진행 "
             | Say.Lang_en -> "Active ")
            ^ Int.to_string active_n
          , is_status Work_store.Status_active
          , Some Theme.Status_active );
          ( (match model.lang with
             | Say.Lang_ko -> "검증 대기 "
             | Say.Lang_en -> "Awaiting verification ")
            ^ Int.to_string verify_n
          , is_status Work_store.Status_awaiting_verification
          , Some Theme.Status_attention );
          ( Say.resolve model.lang Ops_common.task_todo_word
            ^ " " ^ Int.to_string todo_n
          , is_status Work_store.Status_todo
          , None );
          ( (match model.lang with
             | Say.Lang_ko -> "미연결 "
             | Say.Lang_en -> "Unlinked ")
            ^ Int.to_string unlinked_n
          , is_status Work_store.Status_unlinked
          , Some Theme.Status_attention );
          ( (match model.lang with
             | Say.Lang_ko -> "완료 "
             | Say.Lang_en -> "Done ")
            ^ done_text
          , is_status Work_store.Status_done
          , Some Theme.Status_ok );
        ]
    in
    let pill_adv = Ops_common.draw_pills grid ~rect:pill_rect ~theme ~bg pills in
    if Option.is_none (Work_verification_parts.verification_notice model) then begin
      let {
        Work_store.passed = v_pass;
        rejected = v_rej;
        pending = v_wait;
        without_verdict = v_stopped;
        superseded = _;
      } =
        verification_counts
      in
      let three =
        Printf.sprintf "%s%d  %s%d  %s%d"
          (Glyph.to_utf8 Glyph.Check_mark) v_pass
          (Glyph.to_utf8 Glyph.Live_failing) v_rej
          (Glyph.to_utf8 Glyph.Action_required) v_wait
      in
      (* A review that stopped before a decision was committed is in none of
         the three. The store says which lines these counts may draw; the
         first that fits the room beside the chips is drawn. *)
      let line = function
        | Work_store.Decided_counts -> three
        | Work_store.Decided_and_stopped_counts ->
            Printf.sprintf "%s  %s%d" three
              (Glyph.to_utf8 Glyph.Warning_triangle) v_stopped
      in
      let room = pill_rect.w - pill_adv - 2 in
      match
        List.find_opt
          (fun summary -> Grapheme.display_width summary <= room)
          (List.map line
             (Work_store.verification_summary_forms verification_counts))
      with
      | Some summary ->
          let sw = Grapheme.display_width summary in
          ignore
            (Ops_common.put_line ~clip:pill_rect grid
               ~x:(Rect.right pill_rect - sw - 1)
               ~y:pill_rect.y ~max_w:sw
               ~style:(Typography.whisper ~bg theme)
               summary)
      | None -> ()
    end;
    if Rect.is_empty tasks_rect then ()
    else
      (* 1. Tasks Table *)
      let t_spec : Card.spec =
        {
          (Card.default_spec
             ~title:
               ((match model.lang with
                 | Say.Lang_ko -> "작업 목록 ("
                 | Say.Lang_en -> "Tasks (")
                ^ Int.to_string n_tasks ^ ")"))
          with
          hotkey =
            Some
              (Ops_common.say model ~ko:"[v/Space] 상태 · [h] 재정의"
                 ~en:"[v/Space] Status · [h] Overrule");
          focused = Pane_focus.pane_focused model 0;
        }
      in
      let t_inner = Card.draw ~cache grid ~rect:tasks_rect ~theme t_spec in
      if not (Rect.is_empty t_inner) then begin
        if n_tasks = 0 then
          Ops_common.draw_observed_empty grid ~rect:t_inner ~theme
            ~lang:model.lang model.work.planning
            ~empty_msg:(Say.make ~ko:"해당 작업 없음" ~en:"No matching tasks")
        else
          (* The time since the instant the Task's status carries
             ([Work_store.task_state_since_unix]), under the chips that order
             their rows by it. The column is as wide as the longest value the
             formatter prints below a thousand days ("100d23h"), so a value is
             whole or the column is not drawn. Under the other chips the table
             keeps the columns it had. *)
          let by_time_in_state =
            Work_store.tasks_ordered_by_time_in_state model.work
          in
          let age_cols : Table.column list =
            if by_time_in_state then
              [
                {
                  id = "age";
                  header = Say.make ~ko:"경과" ~en:"Age";
                  priority = 1;
                  min_width = age_col_width;
                  max_width = Some age_col_width;
                  weight = 1;
                  align = Table.Right;
                };
              ]
            else []
          in
          let cols : Table.column list =
            [
              {
                Table.id = "st";
                header = Say.make ~ko:"상태" ~en:"Status";
                priority = 0;
                min_width = 10;
                max_width = Some 15;
                weight = 2;
                align = Table.Left;
              };
            ]
            @ age_cols
            @ [
              {
                Table.id = "title";
                header = Say.make ~ko:"작업" ~en:"Task";
                priority = 0;
                min_width = 16;
                max_width = None;
                weight = 5;
                align = Table.Left;
              };
              {
                Table.id = "who";
                header = Say.make ~ko:"담당" ~en:"Assignee";
                priority = 1;
                min_width = 10;
                max_width = Some 18;
                weight = 2;
                align = Table.Left;
              };
              {
                Table.id = "goal";
                header = Say.make ~ko:"목표" ~en:"Goal";
                priority = 2;
                min_width = 8;
                max_width = Some 14;
                weight = 1;
                align = Table.Left;
              };
            ]
          in
          let sec_fg = Color.of_rgb theme.text_secondary in
          let ok_fg = Color.of_rgb theme.status_ok in
          let absent_glyph = Glyph.to_utf8 Glyph.Missing_absent in
          let unlinked_cell =
            Table.Badge
              {
                glyph = Some Glyph.Warning_triangle;
                text = Ops_common.say model ~ko:"미연결" ~en:"Unlinked";
                tone = Theme.Status_attention;
              }
          in
          let goals_list = Work_store.goals model.work in
          let row_at idx =
            let tk = Array.unsafe_get tasks_arr idx in
            let g, tok, lbl = Ops_common.task_badge tk in
            let who =
              match Wire_tasks.assignee tk.status with
              | Some a -> a
              | None -> absent_glyph
            in
            let goal_cell =
              match tk.goal_link with
              | Wire_tasks.Linked gid ->
                  let label =
                    match
                      List.find_opt
                        (fun (goal : Wire_goals.goal) -> String.equal goal.id gid)
                        goals_list
                    with
                    | Some goal -> goal.title
                    | None -> gid
                  in
                  Table.text_cell ~fg:ok_fg label
              | Wire_tasks.Unlinked -> unlinked_cell
            in
            let age_cells =
              if by_time_in_state then
                let age =
                  match Work_store.task_state_since_unix tk with
                  | Some since ->
                      Format_val.format_age_short
                        ~now_unix:model.freshness.last_wall_unix since
                  | None -> absent_glyph
                in
                [ ("age", Table.text_cell ~fg:sec_fg age) ]
              else []
            in
            {
              Table.id = tk.id;
              cells =
                ( "st"
                , Table.Badge
                    {
                      glyph = Some g;
                      text = Say.resolve model.lang lbl;
                      tone = tok;
                    } )
                :: age_cells
                @ [
                    ("title", Table.text_cell tk.title);
                    ("who", Table.text_cell ~fg:sec_fg who);
                    ("goal", goal_cell);
                  ];
            }
          in
          let table = Table.draw_virtual grid ~rect:t_inner ~theme
               ~caps:Ops_common.default_caps ~lang:model.lang
               ~scroll:model.work.scroll_offset ?selected:task_sel_opt
               ~focused:(Pane_focus.pane_focused model 0)
               ~col_gap:(Layout.table_col_gap bp) ~columns:cols
               ~total_rows:n_tasks row_at in
          if table.selected_visible then report_selection sel_task
      end;
      (* 2. Task Detail Inspector *)
      if not (Rect.is_empty detail_rect) then begin
        let d_title, d_badge =
          match sel_task with
          | Some tk ->
              let g, tok, lbl = Ops_common.task_badge tk in
              ( Ops_common.say model ~ko:"작업 상세" ~en:"Task Detail"
              , Some { Card.glyph = Some g; text = Say.resolve model.lang lbl; tone = Some tok } )
          | None ->
              (Ops_common.say model ~ko:"작업 상세" ~en:"Task Detail", None)
        in
        let d_spec : Card.spec =
          {
            (Card.default_spec ~title:d_title) with
            badge = d_badge;
            hotkey =
              Some
                (if model.infra.show_raw_json then
                   Ops_common.say model ~ko:"[Space] 카드 · [↑↓] 스크롤 · [Esc] 닫기"
                     ~en:"[Space] Card · [↑↓] Scroll · [Esc] Close"
                 else
                   Ops_common.say model ~ko:"[Enter/z] 확대 · [Space] JSON · [x] 취소"
                     ~en:"[Enter/z] Zoom · [Space] JSON · [x] Cancel");
            focused = Pane_focus.detail_pane_focused ~detail_index:1 model;
          }
        in
        let d_inner = Card.draw ~cache grid ~rect:detail_rect ~theme d_spec in
        if not (Rect.is_empty d_inner) then
          let pad_x = Ops_common.pad_x_for ~model d_inner in
          let content = Card.pad_inner ~pad_x d_inner in
          report_selection sel_task;
          let card_bg = Color.of_rgb theme.surface_1 in
          match sel_task with
          | None ->
              Ops_common.draw_observed_empty grid ~rect:d_inner ~theme
                ~lang:model.lang model.work.planning
                ~empty_msg:(Say.make ~ko:"작업을 선택하세요" ~en:"Select a task")
          | Some tk when model.infra.show_raw_json ->
              Work_json_card.draw_in grid ~inner:d_inner ~theme ~model (Task tk)
          | Some tk ->
              let layout =
                Task_detail_layout.of_task ~bp d_inner model.work tk
              in
              if not (Rect.is_empty layout.title) then begin
                let who_sub =
                  match Wire_tasks.assignee tk.status with
                  | Some a -> Printf.sprintf "%s · @%s" tk.id a
                  | None -> tk.id
                in
                Card.draw_section_band ~pad_x grid
                  ~rect:{ d_inner with h = layout.title.h }
                  ~theme ~left_title:tk.title
                  ~right_meta:(Printf.sprintf "P%d" tk.priority)
                  ~subtitle:who_sub ()
              end;
              List.iter
                (fun ((row : Rect.t), fact) ->
                  let key, value, val_fg, val_attrs =
                    task_fact_text ~theme ~model tk fact
                  in
                  Ops_common.draw_kv_row grid ~rect:content ~y:row.y ~theme
                    ~bg:card_bg ~label_w:12 ~key ~value ~val_fg ?val_attrs ())
                layout.facts;
              let bot = Rect.bottom d_inner in
              let y = ref layout.below.y in
              Option.iter
                (fun ({ heading; body; markdown } : Task_detail_layout.description) ->
                  if not (Rect.is_empty heading) then
                    Card.draw_hairline ~pad_x:0 ~bg:card_bg
                      ~label:(Ops_common.say model ~ko:"설명" ~en:"Description")
                      grid ~rect:content ~y:heading.y ~theme;
                  let scroll = Int.max 0 model.work.detail_scroll_offset in
                  let total_md =
                    Markdown.draw grid ~rect:body ~theme ~osc8:true ~scroll markdown
                  in
                  let remaining_below = total_md - (scroll + body.h) in
                  if remaining_below > 0 && body.h >= 2 then begin
                    let more_n = remaining_below + 1 in
                    let more_s =
                      Ops_common.say model
                        ~ko:
                          (Printf.sprintf "▼ %d줄 더 · [Enter] 전체 보기" more_n)
                        ~en:
                          (Printf.sprintf "▼ %d more lines · [Enter] Full view"
                             more_n)
                    in
                    let footer_row = { body with y = bot - 1; h = 1 } in
                    Cell_grid.fill_rect ~clip:content grid ~rect:footer_row
                      ~style:(Typography.whisper ~bg:card_bg theme) ();
                    ignore
                      (Ops_common.put_line ~clip:footer_row grid ~x:content.x
                         ~y:(bot - 1) ~max_w:content.w
                         ~style:(Typography.whisper ~bg:card_bg theme)
                         more_s);
                    y := bot
                  end
                  else y := !y + Int.min body.h total_md)
                layout.description;
              if !y + 3 <= bot then begin
                incr y;
                Card.draw_hairline ~pad_x:0 ~bg:card_bg
                  ~label:
                    (Ops_common.say model ~ko:"연관 컨텍스트"
                       ~en:"Task Context")
                  grid ~rect:content ~y:!y ~theme;
                incr y;
                (match tk.created_at with
                | Some ts when !y < bot ->
                    Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                      ~bg:card_bg ~label_w:12
                      ~key:(Ops_common.say model ~ko:"생성 시각" ~en:"Created")
                      ~value:ts ~val_fg:theme.text_muted ~val_attrs:Attr.italic
                      ();
                    incr y
                | Some _ | None -> ());
                (match tk.updated_at with
                | Some ts when !y < bot ->
                    Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                      ~bg:card_bg ~label_w:12
                      ~key:(Ops_common.say model ~ko:"갱신 시각" ~en:"Updated")
                      ~value:ts ~val_fg:theme.text_muted ~val_attrs:Attr.italic
                      ();
                    incr y
                | Some _ | None -> ());
                (match tk.goal_link with
                | Wire_tasks.Linked gid -> (
                    match
                      List.find_opt
                        (fun (g : Wire_goals.goal) -> String.equal g.id gid)
                        (Work_store.goals model.work)
                    with
                    | Some g when !y < bot ->
                        Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                          ~bg:card_bg ~label_w:12
                          ~key:(Ops_common.say model ~ko:"상위 목표" ~en:"Goal")
                          ~value:(Printf.sprintf "P%d %s" g.priority g.title)
                          ~val_fg:theme.status_ok ();
                        incr y;
                        if !y < bot && not (String.equal (String.trim g.measure) "")
                        then begin
                          Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                            ~bg:card_bg ~label_w:12
                            ~key:
                              (Ops_common.say model ~ko:"성공 조건" ~en:"Measure")
                            ~value:g.measure ~val_fg:theme.text_secondary ();
                          incr y
                        end
                    | Some _ | None -> ())
                | Wire_tasks.Unlinked ->
                    if !y < bot then begin
                      Card.draw_left_rail ~bg:card_bg ~tone:Theme.Status_attention
                        grid ~x:content.x ~y:!y ~h:1 ~theme;
                      ignore
                        (Ops_common.put_line ~clip:content grid ~x:(content.x + 2)
                           ~y:!y ~max_w:(Int.max 0 (content.w - 2))
                           ~style:(Typography.whisper ~bg:card_bg theme)
                           (Ops_common.say model
                              ~ko:"Goal 미연결 · 완료 시 Candle 미귀속"
                              ~en:"Unlinked · unattributed Candle on completion"));
                      incr y
                    end);
                (match Work_store.verification_for_task ~task:tk model.work with
                | Some v when !y < bot && v.completion_contract <> [] ->
                    List.iter
                      (fun item ->
                        if !y < bot then begin
                          Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                            ~bg:card_bg ~label_w:12
                            ~key:
                              (Ops_common.say model ~ko:"완료 계약"
                                 ~en:"Contract")
                            ~value:item ~val_fg:theme.text_secondary ();
                          incr y
                        end)
                      (List.take 3 v.completion_contract)
                | Some _ | None -> ())
              end
      end
