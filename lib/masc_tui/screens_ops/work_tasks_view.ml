open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

(* Cells of the longest value [Format_val.format_age_short] prints for a wait
   under a thousand days: "100d23h". *)
let age_col_width = 7

let draw_task_stepper grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) (st : Wire_tasks.task_status) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let cur =
      match st with
      | Wire_tasks.Todo -> 0
      | Wire_tasks.Claimed _ -> 1
      | Wire_tasks.InProgress _ -> 2
      | Wire_tasks.AwaitingVerification _ -> 3
      | Wire_tasks.Done _ -> 4
      | Wire_tasks.Cancelled _ -> -1
    in
    let steps =
      [
        (0, Say.resolve model.lang Ops_common.task_todo_word);
        (1, Ops_common.say model ~ko:"배정" ~en:"Claimed");
        (2, Say.resolve model.lang Ops_common.task_in_progress_word);
        (3, Ops_common.say model ~ko:"검증 대기" ~en:"Awaiting verification");
        (4, Ops_common.say model ~ko:"완료" ~en:"Done");
      ]
    in
    let cx = ref rect.x in
    let re = Rect.right rect in
    List.iteri
      (fun pos (i, lbl) ->
        if !cx < re then begin
          if pos > 0 then begin
            let adv =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(re - !cx)
                ~style:(Style.make ~fg:(Color.of_rgb theme.border_subtle) ~bg ())
                " ─> "
            in
            cx := !cx + adv
          end;
          if i = cur then begin
            let pill_bg = Color.of_rgb theme.surface_2 in
            let tok =
              if i = 4 then Theme.Status_ok
              else if i = 3 then Theme.Status_attention
              else Theme.Status_active
            in
            let dot = " " ^ Glyph.to_utf8 Glyph.Live_healthy ^ " " in
            let adv1 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (re - !cx))
                ~style:(Typography.status ~bg:pill_bg ~bold:true theme tok)
                dot
            in
            cx := !cx + adv1;
            let adv2 =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (re - !cx))
                ~style:(Typography.anchor ~bg:pill_bg theme)
                (lbl ^ " ")
            in
            cx := !cx + adv2
          end
          else begin
            let g, st_s =
              if cur < 0 then
                (Glyph.Live_failing, Typography.status ~bg theme Theme.Status_historical)
              else if i < cur then
                (Glyph.Check_mark, Typography.status ~bg theme Theme.Status_ok)
              else
                (Glyph.Live_idle, Typography.whisper ~bg ~italic:false theme)
            in
            let adv =
              Ops_common.put_line ~clip:rect grid ~x:!cx ~y:rect.y
                ~max_w:(Int.max 0 (re - !cx))
                ~style:st_s
                (Printf.sprintf "%s %s" (Glyph.to_utf8 g) lbl)
            in
            cx := !cx + adv
          end
        end)
      steps

(* --- Sub-Tab 2: Tasks --- *)

let render_task_zoomed ~sel_task ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) grid =
  let main_card_rect, json_card_rect =
    match sel_task with
    | Some _ -> Work_json_card.split_dive_with_json ~model rect
    | None -> (rect, Rect.empty)
  in
  if not (Rect.is_empty main_card_rect) then begin
    let title =
      match sel_task with
      | Some (tk : Wire_tasks.task) ->
          Printf.sprintf "%s %s %s: %s"
            (Say.resolve model.lang (Nav.workspace_label Nav.Work))
            (Glyph.to_utf8 Glyph.Prompt_caret)
            (Ops_common.say model ~ko:"작업" ~en:"Task")
            tk.id
      | None -> Ops_common.say model ~ko:"작업 상세" ~en:"Task Detail"
    in
    let badge =
      match sel_task with
      | Some (tk : Wire_tasks.task) ->
          let g, tok, lbl = Ops_common.task_badge tk in
          Some
            {
              Card.glyph = Some g;
              text = Say.resolve model.lang lbl;
              tone = Some tok;
            }
      | None -> None
    in
    let task_main_focused =
      Pane_focus.body_has_focus model
      &&
      match Pane_layout.dive_work_json_pane_index model with
      | Some idx -> not (Pane_focus.pane_focused model idx)
      | None -> true
    in
    let spec : Card.spec =
      {
        (Card.default_spec ~title) with
        subtitle = (match sel_task with Some (tk : Wire_tasks.task) -> Some tk.title | None -> None);
        badge;
        hotkey =
          Some
            (let can_link_goal =
               match sel_task with
               | Some (tk : Wire_tasks.task) -> (
                   match tk.status, tk.goal_link with
                   | (Wire_tasks.Done _ | Wire_tasks.Cancelled _), _ -> false
                   | ( Wire_tasks.Todo
                     | Wire_tasks.Claimed _
                     | Wire_tasks.InProgress _
                     | Wire_tasks.AwaitingVerification _ ),
                     Wire_tasks.Unlinked ->
                       true
                   | ( Wire_tasks.Todo
                     | Wire_tasks.Claimed _
                     | Wire_tasks.InProgress _
                     | Wire_tasks.AwaitingVerification _ ),
                     Wire_tasks.Linked _ ->
                       false)
               | None -> false
             in
             if can_link_goal then
               Ops_common.say model
                 ~ko:"[x] 취소 · [g] 목표 연결 · [Space] JSON · [z/Esc] 뒤로"
                 ~en:"[x] Cancel · [g] Link Goal · [Space] JSON · [z/Esc] Back"
             else
               Ops_common.say model ~ko:"[x] 취소 · [Space] JSON · [z/Esc] 뒤로"
                 ~en:"[x] Cancel · [Space] JSON · [z/Esc] Back");
        focused = task_main_focused;
      }
    in
    let inner = Card.draw ~cache grid ~rect:main_card_rect ~theme spec in
    if not (Rect.is_empty inner) then
      match sel_task with
      | None ->
          Ops_common.draw_observed_empty grid ~rect:inner ~theme
            ~lang:model.lang model.work.planning
            ~empty_msg:(Say.make ~ko:"작업을 선택하세요" ~en:"Select a task")
      | Some (tk : Wire_tasks.task) ->
          let bg = Color.of_rgb theme.surface_1 in
          let pad_x = Ops_common.pad_x_for ~model inner in
          let content = Card.pad_inner ~pad_x inner in
          let y = ref inner.y in
          let bot = Rect.bottom inner in
          if inner.h >= 8 then begin
            let who_sub =
              match Ops_common.task_assignee_opt tk.status with
              | Some a -> Some ("@" ^ a)
              | None -> None
            in
            let right_meta =
              match tk.updated_at with
              | Some u -> Printf.sprintf "P%d · %s" tk.priority u
              | None -> Printf.sprintf "P%d" tk.priority
            in
            let band_h = match who_sub with Some _ -> 2 | None -> 1 in
            Card.draw_section_band ~pad_x grid
              ~rect:(Rect.make ~x:inner.x ~y:!y ~w:inner.w ~h:band_h)
              ~theme ~left_title:tk.title ~right_meta ?subtitle:who_sub ();
            y := !y + band_h + (if inner.h >= 14 then 1 else 0)
          end;
          let action_h = if bot - !y >= 6 then 1 else 0 in
          let body_bot = bot - action_h in
          if !y < body_bot then begin
            draw_task_stepper grid
              ~rect:(Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
              ~theme ~model tk.status;
            incr y
          end;
          if !y < body_bot then begin
            Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"담당자" ~en:"Assignee")
              ~value:
                (match Ops_common.task_assignee_opt tk.status with
                | Some a -> "@" ^ a
                | None -> Glyph.to_utf8 Glyph.Missing_absent)
              ();
            incr y
          end;
          if !y < body_bot then begin
            Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"시작 시각" ~en:"Started")
              ~value:
                (match Ops_common.task_started_at_opt tk.status with
                | Some s -> s
                | None -> Glyph.to_utf8 Glyph.Missing_absent)
              ~val_fg:theme.text_muted ~val_attrs:Attr.italic ();
            incr y
          end;
          if !y < body_bot then begin
            let gl_s, gl_fg =
              match tk.goal_link with
              | Wire_tasks.Linked gid ->
                  (Glyph.to_utf8 Glyph.Check_mark ^ " " ^ gid, theme.status_ok)
              | Wire_tasks.Unlinked ->
                  ( Glyph.to_utf8 Glyph.Warning_triangle ^ " "
                    ^ Ops_common.say model ~ko:"미연결" ~en:"Unlinked"
                  , theme.status_attention )
            in
            Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme ~bg
              ~label_w:14
              ~key:(Ops_common.say model ~ko:"목표 연결" ~en:"Goal Link")
              ~value:gl_s ~val_fg:gl_fg ();
            incr y
          end;
          let v_opt = Work_store.verification_for_task ~task:tk model.work in
          let has_two_panes =
            Option.is_some tk.description && Option.is_some v_opt
          in
          let desc_focused = Option.is_some tk.description && Pane_focus.pane_focused model 0 in
          let verif_focused =
            (has_two_panes && Pane_focus.pane_focused model 1)
            || ((not has_two_panes) && Option.is_some v_opt && Pane_focus.pane_focused model 0)
          in
          let rest_h = Int.max 0 (body_bot - !y) in
          let empty_v_notice_h =
            match v_opt with
            | Some _ -> 0
            | None ->
                Work_store.verification_notice_rows
                  ~max_rows:(Int.min 2 rest_h) model.work
          in
          let desc_h =
            if rest_h <= 0 then 0
            else
              match tk.description, v_opt with
              | Some _, Some _ -> Int.min rest_h (Int.max 1 (rest_h / 2))
              | Some _, None -> Int.max 0 (rest_h - empty_v_notice_h)
              | None, _ -> 0
          in
          (match tk.description with
          | Some d when desc_h > 0 ->
              let md_src = Ops_common.rewrite_masc_links_for_markdown d in
              let total_lines =
                if content.w <= 0 then 0
                else List.length (Markdown.render_lines ~width:content.w ~theme md_src)
              in
              let hdr_rows = if desc_h >= 3 then 1 else 0 in
              let actual_h =
                Int.max 0 (Int.min (desc_h - hdr_rows) (body_bot - !y - hdr_rows))
              in
              let max_d_scroll = Int.max 0 (total_lines - Int.max 1 actual_h) in
              let d_scroll =
                Int.min max_d_scroll (Int.max 0 model.work.task_dive_desc_scroll)
              in
              if hdr_rows = 1 then begin
                let base_lbl =
                  Ops_common.say model ~ko:"작업 설명" ~en:"Description"
                in
                let pos_lbl =
                  if total_lines > actual_h && actual_h > 0 then
                    let vis_start = d_scroll + 1 in
                    let vis_end = Int.min total_lines (d_scroll + actual_h) in
                    let rem = Int.max 0 (total_lines - vis_end) in
                    if rem > 0 then
                      Ops_common.say model
                        ~ko:(Printf.sprintf " · L%d-%d/%d · ↓ +%d줄" vis_start vis_end total_lines rem)
                        ~en:(Printf.sprintf " · L%d-%d/%d · ↓ +%dL" vis_start vis_end total_lines rem)
                    else
                      Printf.sprintf " · L%d-%d/%d" vis_start vis_end total_lines
                  else ""
                in
                Card.draw_hairline ~pad_x:0 ~bg ~focused:desc_focused
                  ~label:(base_lbl ^ pos_lbl)
                  grid ~rect:content ~y:!y ~theme;
                incr y
              end;
              let dr =
                Rect.make ~x:content.x ~y:!y ~w:content.w ~h:actual_h
              in
              ignore
                (Markdown.draw grid ~rect:dr ~theme ~osc8:true
                   ~scroll:d_scroll md_src);
              y := !y + actual_h
          | Some _ | None -> ());
          (match v_opt with
          | Some v when !y < body_bot ->
              let notices =
                Ops_common.draw_verification_read_notices grid
                  ~rect:{ content with y = !y; h = Int.min 2 (body_bot - !y - 1) }
                  ~theme ~lang:model.lang model.work
              in
              y := !y + notices;
              let v_scroll = Int.max 0 model.work.task_dive_verif_scroll in
              let vr_h = Int.max 0 (body_bot - !y - 1) in
              let diff_rows = Work_verification_parts.build_rejection_diff_rows ~model v in
              let chk_r, diff_r =
                let vr = Rect.make ~x:content.x ~y:(!y + 1) ~w:content.w ~h:vr_h in
                match
                  Layout.split_v ~gap:0 vr [ Layout.Ratio 0.45; Layout.Flex 1 ]
                with
                | [ a; b ] -> (a, b)
                | _ -> (vr, Rect.empty)
              in
              let v_overflow =
                let total_d = List.length diff_rows in
                if not (Rect.is_empty diff_r) && total_d > diff_r.h && diff_r.h > 0
                then
                  let cs = Int.min (Int.max 0 (total_d - diff_r.h)) v_scroll in
                  let vis_end = Int.min total_d (cs + diff_r.h) in
                  let rem = Int.max 0 (total_d - vis_end) in
                  if rem > 0 then
                    Printf.sprintf " · L%d-%d/%d · ↓ +%d" (cs + 1) vis_end total_d rem
                  else Printf.sprintf " · L%d-%d/%d" (cs + 1) vis_end total_d
                else ""
              in
              Card.draw_hairline ~pad_x:0 ~bg ~focused:verif_focused
                ~label:
                  (Printf.sprintf "%s%s · [Enter] %s"
                     (Ops_common.say model ~ko:"검증 증거 · 반려 Diff"
                        ~en:"Verification Evidence & Rejection Diff")
                     v_overflow
                     (Ops_common.say model ~ko:"검증 상세" ~en:"Inspect"))
                grid ~rect:content ~y:!y ~theme;
              incr y;
              Work_verification_parts.draw_evidence_checklist ~scroll:v_scroll grid ~rect:chk_r ~theme
                ~model v;
              if not (Rect.is_empty diff_r) then
                ignore
                  (Diff.draw grid ~rect:diff_r ~theme ~scroll:v_scroll diff_rows)
          | None when !y < body_bot ->
              ignore
                (Ops_common.draw_verification_read_notices grid
                   ~rect:{ content with y = !y; h = Int.min 2 (body_bot - !y) }
                   ~theme ~lang:model.lang model.work)
          | Some _ | None -> ());
          if action_h = 1 then
            let keys =
              (if has_two_panes then
                 [
                   ("←/→/Tab", Ops_common.say model ~ko:"섹션" ~en:"Section");
                   ("↑↓/PgDn", Ops_common.say model ~ko:"스크롤" ~en:"Scroll");
                   ("Enter", Ops_common.say model ~ko:"검증 상세" ~en:"Verif");
                 ]
               else if Option.is_some v_opt then
                 [
                   ("↑↓/PgDn", Ops_common.say model ~ko:"스크롤" ~en:"Scroll");
                   ("Enter", Ops_common.say model ~ko:"검증 상세" ~en:"Verif");
                 ]
               else
                 [ ("↑↓/PgDn", Ops_common.say model ~ko:"스크롤" ~en:"Scroll") ])
              @ [
                  ("x", Ops_common.say model ~ko:"작업 취소" ~en:"Cancel");
                  ("Space", "JSON");
                  ("z/Esc", Ops_common.say model ~ko:"뒤로" ~en:"Back");
                ]
            in
            ignore
              (Ops_common.draw_keycap_bar grid
                 ~rect:(Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w ~h:1)
                 ~theme ~bg keys)
  end;
  match sel_task with
  | Some tk when not (Rect.is_empty json_card_rect) ->
      Work_json_card.render_opt_in_json_tree grid ~rect:json_card_rect ~theme ~model ~cache
        (Work_dive_content.json_of_task tk)
  | Some _ | None -> ()

let render_tasks ?(on_selected = fun _ -> ()) ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let zoomed = Model.is_zoomed_active model in
    let filtered_tasks = Work_store.filtered_tasks model.work in
    let tasks_arr = Array.of_list filtered_tasks in
    let n_tasks = Array.length tasks_arr in
    let task_sel_opt =
      if n_tasks > 0 then
        Some (Int.max 0 (Int.min (n_tasks - 1) model.work.selected_index))
      else None
    in
    let sel_task = Option.map (Array.unsafe_get tasks_arr) task_sel_opt in
    let report_selection () =
      Option.iter (fun (task : Wire_tasks.task) -> on_selected task.id) sel_task
    in
    if zoomed then begin
      render_task_zoomed ~sel_task ~model ~cache ~rect ~theme grid;
      report_selection ()
    end
    else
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
    let pill_rect, body_rect = Rect.split_v rect ~top_h:1 in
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
    if Rect.is_empty body_rect then ()
    else
      let tasks_rect, detail_rect =
        if body_rect.w >= 96 then
          let ratio =
            Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w
              ~base:0.54 model
          in
          match
            Layout.split_h_bp bp body_rect [ Layout.Ratio ratio; Layout.Flex 1 ]
          with
          | [ tl; tr ] -> (tl, tr)
          | _ -> (body_rect, Rect.empty)
        else
          match
            Layout.split_v_bp bp body_rect [ Layout.Ratio 0.52; Layout.Flex 1 ]
          with
          | [ t; b ] -> (t, b)
          | _ -> (body_rect, Rect.empty)
      in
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
              match Ops_common.task_assignee_opt tk.status with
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
          if table.selected_visible then report_selection ()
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
          report_selection ();
          let card_bg = Color.of_rgb theme.surface_1 in
          match sel_task with
          | None ->
              Ops_common.draw_observed_empty grid ~rect:d_inner ~theme
                ~lang:model.lang model.work.planning
                ~empty_msg:(Say.make ~ko:"작업을 선택하세요" ~en:"Select a task")
          | Some tk when model.infra.show_raw_json ->
              let scrubbed = Ops_common.scrub_json_secrets (Work_dive_content.json_of_task tk) in
              let lines =
                Json_tree.flatten ~max_depth:4 ~redact_secrets:true scrubbed
              in
              ignore
                (Json_tree.draw grid ~rect:content ~theme
                   ~scroll:model.nav.json_scroll_offset lines)
          | Some tk ->
              let y = ref d_inner.y in
              let bot = Rect.bottom d_inner in
              if d_inner.h >= 7 then begin
                let who_sub =
                  match Ops_common.task_assignee_opt tk.status with
                  | Some a -> Printf.sprintf "%s · @%s" tk.id a
                  | None -> tk.id
                in
                Card.draw_section_band ~pad_x grid
                  ~rect:(Rect.make ~x:d_inner.x ~y:!y ~w:d_inner.w ~h:2)
                  ~theme ~left_title:tk.title
                  ~right_meta:(Printf.sprintf "P%d" tk.priority)
                  ~subtitle:who_sub ();
                y := !y + 2 + (if d_inner.h >= 12 then 1 else 0)
              end;
              let started_str =
                match Ops_common.task_started_at_opt tk.status with
                | Some s -> s
                | None -> Glyph.to_utf8 Glyph.Missing_absent
              in
              if !y < bot then begin
                Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                  ~bg:card_bg ~label_w:12
                  ~key:(Ops_common.say model ~ko:"시작 시각" ~en:"Started")
                  ~value:started_str
                  ~val_fg:theme.text_muted ~val_attrs:Attr.italic ();
                incr y
              end;
              if !y < bot then begin
                let gl_str, gl_fg =
                  match tk.goal_link with
                  | Wire_tasks.Linked gid ->
                      (Glyph.to_utf8 Glyph.Check_mark ^ " " ^ gid, theme.status_ok)
                  | Wire_tasks.Unlinked ->
                      ( Glyph.to_utf8 Glyph.Warning_triangle ^ " "
                        ^ Ops_common.say model ~ko:"미연결 (1회 연결 가능)"
                            ~en:"Unlinked (assignable once)"
                      , theme.status_attention )
                in
                Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                  ~bg:card_bg ~label_w:12
                  ~key:(Ops_common.say model ~ko:"목표 연결" ~en:"Goal Link")
                  ~value:gl_str ~val_fg:gl_fg ();
                incr y
              end;
              (match tk.status with
              | Wire_tasks.AwaitingVerification
                  { verification_id; submitted_at; _ }
                when !y < bot ->
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"검증 ID" ~en:"Verify ID")
                    ~value:(Printf.sprintf "%s · %s" verification_id submitted_at)
                    ~val_fg:theme.status_attention ();
                  incr y
              | Wire_tasks.Done { completed_at; notes; _ } when !y < bot ->
                  let note_s =
                    match notes with Some n -> " · " ^ n | None -> ""
                  in
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"완료 시각" ~en:"Completed")
                    ~value:(completed_at ^ note_s) ~val_fg:theme.text_muted
                    ~val_attrs:Attr.italic ();
                  incr y
              | Wire_tasks.Todo
              | Wire_tasks.Claimed _
              | Wire_tasks.InProgress _
              | Wire_tasks.AwaitingVerification _
              | Wire_tasks.Done _
              | Wire_tasks.Cancelled _ ->
                  ());
              let matching_v = Work_store.verification_for_task ~task:tk model.work in
              let missing_notice =
                match Work_verification_parts.verification_notice model, matching_v with
                | None, None ->
                    (match tk.status with
                    | Wire_tasks.AwaitingVerification { verification_id; _ } ->
                        Some (Say.make ~ko:("검증 요청 미보고 · " ^ verification_id)
                                ~en:("Verification request not reported · " ^ verification_id))
                    | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
                    | Wire_tasks.Done _ | Wire_tasks.Cancelled _ -> None)
                | notice, _ -> notice
              in
              (match (matching_v, missing_notice) with
              | Some v, notice_opt when !y < bot ->
                  let ev_str, ev_color =
                    match v.submitted_evidence with
                    | Wire_verification.Submitted [] ->
                        (Ops_common.say model ~ko:"제출된 증거 없음" ~en:"No evidence submitted",
                         theme.status_active)
                    | Submitted lines -> (String.concat ", " lines, theme.status_active)
                    | Submission_gap gap ->
                        (Work_store.submission_gap_text ~lang:model.lang gap,
                         theme.status_attention)
                  in
                  let value, color =
                    match notice_opt with
                    | None -> (ev_str, ev_color)
                    | Some notice ->
                        ( Say.resolve model.lang notice ^ Typography.sep_dot ^ ev_str
                        , theme.status_attention )
                  in
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"검증 증거" ~en:"Evidence")
                    ~value ~val_fg:color ();
                  incr y
              | None, Some notice when !y < bot ->
                  Ops_common.draw_kv_row grid ~rect:content ~y:!y ~theme
                    ~bg:card_bg ~label_w:12
                    ~key:(Ops_common.say model ~ko:"검증 증거" ~en:"Evidence")
                    ~value:(Say.resolve model.lang notice)
                    ~val_fg:theme.status_attention ();
                  incr y
              | Some _, _ | None, Some _ | None, None -> ());
              (match tk.description with
              | Some desc when !y < bot ->
                  if bot - !y >= 3 then begin
                    Card.draw_hairline ~pad_x:0 ~bg:card_bg
                      ~label:(Ops_common.say model ~ko:"설명" ~en:"Description")
                      grid ~rect:content ~y:!y ~theme;
                    incr y
                  end;
                  let md_avail = Int.max 0 (bot - !y) in
                  let md_text = Ops_common.rewrite_masc_links_for_markdown desc in
                  let md_rect =
                    Rect.make ~x:content.x ~y:!y ~w:content.w ~h:md_avail
                  in
                  let total_md =
                    Markdown.draw grid ~rect:md_rect ~theme ~osc8:true
                      ~scroll:model.work.detail_scroll_offset md_text
                  in
                  let scroll = Int.max 0 model.work.detail_scroll_offset in
                  let remaining_below = total_md - (scroll + md_avail) in
                  if remaining_below > 0 && md_avail >= 2 then begin
                    let more_n = remaining_below + 1 in
                    let more_s =
                      Ops_common.say model
                        ~ko:
                          (Printf.sprintf "▼ %d줄 더 · [Enter] 전체 보기" more_n)
                        ~en:
                          (Printf.sprintf "▼ %d more lines · [Enter] Full view"
                             more_n)
                    in
                    let footer_row =
                      Rect.make ~x:content.x ~y:(bot - 1) ~w:content.w ~h:1
                    in
                    Cell_grid.fill_rect ~clip:content grid ~rect:footer_row
                      ~style:(Typography.whisper ~bg:card_bg theme) ();
                    ignore
                      (Ops_common.put_line ~clip:footer_row grid ~x:content.x
                         ~y:(bot - 1) ~max_w:content.w
                         ~style:(Typography.whisper ~bg:card_bg theme)
                         more_s);
                    y := bot
                  end
                  else y := !y + Int.min md_avail total_md
              | Some _ | None -> ());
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
                (match matching_v with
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
