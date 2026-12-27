open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let draw_goal_pipeline_stepper grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) (phase : Wire_goals.goal_phase) =
  if Rect.is_empty rect then 0
  else
    let bg = Color.of_rgb theme.surface_1 in
    let active_idx, hold = Goal_detail_layout.stage_of_phase phase in
    let stages =
      [
        (0, Ops_common.say model ~ko:"진행" ~en:"Executing");
        (1, Ops_common.say model ~ko:"검증" ~en:"Verifying");
        (2, Ops_common.say model ~ko:"확정" ~en:"Confirm");
        (3, Ops_common.say model ~ko:"완료" ~en:"Completed");
        (4, Ops_common.say model ~ko:"Candle" ~en:"Candle");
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
              match hold with
              | Some { glyph; tone; label = _ } -> (glyph, tone)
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
    match hold with
    | Some { glyph; tone; label } when rect.h >= 2 ->
        Card.draw_left_rail ~bg ~tone grid ~x:rect.x ~y:(rect.y + 1) ~h:1
          ~theme;
        let note =
          Printf.sprintf "%s %s" (Glyph.to_utf8 glyph)
            (Say.resolve model.lang label)
        in
        let st =
          match tone with
          | Theme.Status_critical ->
              Typography.status ~bg ~bold:true theme tone
          | Theme.Status_ok
          | Theme.Status_active
          | Theme.Status_attention
          | Theme.Status_ai
          | Theme.Status_historical ->
              Typography.status ~bg ~italic:true theme tone
        in
        ignore
          (Ops_common.put_line ~clip:rect grid ~x:(rect.x + 2) ~y:(rect.y + 1)
             ~max_w:(Int.max 0 (rect.w - 2))
             ~style:st note);
        2
    | Some _ | None -> 1

let phase_keys model (phase : Wire_goals.goal_phase) =
  let say = Ops_common.say model in
  let zoomed = Model.is_zoomed_active model in
  let zoom = if zoomed then [] else [ ("Enter/z", say ~ko:"확대" ~en:"Zoom") ] in
  let pause = ("x", say ~ko:"일시정지" ~en:"Pause") in
  let block =
    if Pane_focus.can_block_goal model phase then [ ("B", say ~ko:"차단" ~en:"Block") ]
    else []
  in
  let actions =
    match phase with
    | Awaiting_confirmation -> [ ("a", say ~ko:"완료 확정" ~en:"Confirm"); pause ]
    | Paused _ ->
        [ ("a", say ~ko:"재개" ~en:"Resume"); ("x", say ~ko:"중단" ~en:"Drop") ]
    | Blocked _ -> [ ("a", say ~ko:"차단 해제" ~en:"Unblock"); pause ]
    | Executing -> [ ((if zoomed then "a" else "c"), say ~ko:"검증 요청" ~en:"Verify"); pause ]
    | Verifying -> [ pause ]
    | Completed | Dropped -> [ ("a", say ~ko:"다시 열기" ~en:"Reopen") ]
  in
  let record =
    if Pane_focus.goal_action_focused model
       && Result.is_ok (Work_decisions.goal_measure_target model)
    then [ (Masc_tui_keymap.Keymap.goal_measurement_key, say ~ko:"측정 기록" ~en:"Record value") ]
    else []
  in
  actions @ record @ block @ zoom

let back pen = ("z/Esc", Work_dive_card.say pen ~ko:"뒤로" ~en:"Back")

let draw_title pen rect (g : Wire_goals.goal) ~subtitle =
  Work_dive_card.draw_title pen rect
    ~title:(Printf.sprintf "P%d  %s" g.priority g.title)
    ~right_meta:
      (match g.due_date, g.updated_at with
      | Some due, _ -> Work_dive_card.say pen ~ko:("마감 " ^ due) ~en:("due " ^ due)
      | None, Some updated -> updated
      | None, None -> g.id)
    ?subtitle ()

let task_row (task : Wire_tasks.task) : Work_dive_card.row =
  {
    status = Ops_common.task_badge task;
    text = Printf.sprintf "%s  %s" task.id task.title;
    who = Wire_tasks.assignee task.status;
  }

let verification_row (request : Wire_verification.verification_request) :
    Work_dive_card.row =
  {
    status =
      (match request.review_observation with
      | Some { state; _ } -> Ops_common.review_state_badge state
      | None ->
          ( Glyph.Action_required
          , Theme.Status_attention
          , Say.make ~ko:"검증 대기" ~en:"Pending" ));
    text = Printf.sprintf "%s  %s" request.request_id request.task_title;
    who = Some request.submitted_by;
  }

(* "Linked Tasks Shown · 3 · [Enter] Open Task" *)
let list_label ~name ~notice ~count ~at ~enter =
  let shown =
    match notice with
    | Some notice -> notice
    | None -> Int.to_string count ^ Option.fold at ~none:"" ~some:(fun i ->
          Printf.sprintf " · %d/%d" (i + 1) count)
  in
  String.concat " · " (name :: shown :: (if count = 0 then [] else [ "[Enter] " ^ enter ]))

let draw_tasks pen ({ tasks_heading; task_rows } : Goal_dive_layout.tasks) ~focused
    ~notice (g : Wire_goals.goal) =
  let work = pen.Work_dive_card.model.work in
  let say = Work_dive_card.say pen in
  let tasks = Work_store.goal_linked_tasks ~goal_id:g.id work in
  let count = List.length tasks in
  let selected = Text_util.clamp_index count work.goal_dive_task_index in
  Work_dive_card.draw_heading pen tasks_heading ~focused
    (list_label ~notice ~count
       ~name:(say ~ko:"표시된 연결 작업" ~en:"Linked Tasks Shown")
       ~at:(if task_rows.h > 0 && count > task_rows.h then Some selected else None)
       ~enter:(say ~ko:"작업 열기" ~en:"Open Task"));
  match tasks with
  | [] ->
      Ops_common.draw_observed_empty pen.grid ~rect:task_rows ~theme:pen.theme
        ~lang:pen.model.lang work.planning
        ~empty_msg:
          (Say.make ~ko:"표시할 연결 작업이 없습니다" ~en:"No linked tasks in this read")
  | _ :: _ ->
      Work_dive_card.draw_rows pen task_rows ~focused ~selected
        ~scroll:work.goal_dive_task_scroll (List.map task_row tasks)

let draw_verifications pen
    ({ verifications_heading; notices; verification_rows; checklist; diff } :
      Goal_dive_layout.verifications) ~focused ~task_notice (g : Wire_goals.goal) =
  let work = pen.Work_dive_card.model.work in
  let say = Work_dive_card.say pen in
  let requests = Work_store.goal_linked_verifications ~goal_id:g.id work in
  let count = List.length requests in
  let selected = Text_util.clamp_index count work.goal_dive_verif_index in
  let read_notice =
    match Work_store.verification_read_notices work with
    | notice :: _ -> Some (Say.resolve pen.model.lang notice)
    | [] -> task_notice
  in
  Work_dive_card.draw_heading pen verifications_heading ~focused
    (list_label ~notice:read_notice ~count
       ~name:(say ~ko:"검증 실행 · 증거" ~en:"Verifier Runs & Evidence")
       ~at:(if count > 1 then Some selected else None)
       ~enter:(say ~ko:"검증 상세" ~en:"Inspect"));
  Work_dive_card.draw_notices pen notices;
  match List.nth_opt requests selected with
  | None ->
      Ops_common.draw_observed_empty pen.grid ~rect:verification_rows
        ~theme:pen.theme ~lang:pen.model.lang work.verifications
        ~empty_msg:
          (if Option.is_some task_notice then
             Say.make ~ko:"연결 작업을 읽은 뒤 검증을 대조할 수 있습니다"
               ~en:"Linked tasks needed to match verification rows"
           else
             Say.make ~ko:"조회된 연결 작업의 검증 항목이 없습니다"
               ~en:"No verification rows for the linked tasks shown")
  | Some request ->
      Work_dive_card.draw_rows pen verification_rows ~focused ~selected
        ~scroll:work.goal_dive_verif_scroll (List.map verification_row requests);
      Work_verification_parts.draw_evidence_checklist ~scroll:0 pen.grid
        ~rect:checklist ~theme:pen.theme ~model:pen.model request;
      Work_dive_card.draw_rejection pen diff ~scroll:0 request

let draw_goal pen ~phase_hints inner (g : Wire_goals.goal) =
  let model = pen.Work_dive_card.model in
  let say = Work_dive_card.say pen in
  let layout =
    Goal_dive_layout.of_goal ~bp:(Ops_common.layout_bp model) ~lang:model.lang inner
      model.work g
  in
  let on_tasks, on_verifications =
    match Work_dive_card.focused_pane pen with
    | Some (Goal_tasks _) -> (true, false)
    | Some (Goal_verifications _) -> (false, true)
    | Some
        ( Task_description _ | Task_verification _ | Verification_card _
        | Raw_json _ )
    | None ->
        (false, false)
  in
  let task_notice =
    Ops_common.observed_read_notice ~lang:model.lang model.work.planning
  in
  draw_title pen layout.title g ~subtitle:layout.subtitle;
  ignore
    (draw_goal_pipeline_stepper pen.grid ~rect:layout.stepper ~theme:pen.theme ~model
       g.phase);
  if not (Rect.is_empty layout.criteria) then
    ignore
      (Goal_detail_layout.criteria_lines ~theme:pen.theme ~area:layout.criteria layout.criteria_content
       |> Markdown.draw_lines pen.grid ~rect:layout.criteria ~theme:pen.theme ~osc8:true
            ~scroll:model.work.detail_scroll_offset);
  draw_tasks pen layout.tasks ~focused:on_tasks ~notice:task_notice g;
  draw_verifications pen layout.verifications ~focused:on_verifications ~task_notice g;
  Work_dive_card.draw_keys pen layout.keys
    ([
       ("←/→/Tab", say ~ko:"섹션" ~en:"Section");
       ("↑↓", say ~ko:"선택" ~en:"Select");
       ("Enter", say ~ko:"열기" ~en:"Open");
     ]
    @ phase_hints
    @ [ ("Space", "JSON"); back pen ])

let render_goal_zoomed ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) grid =
  let pen : Work_dive_card.pen = { grid; theme; model } in
  let say = Work_dive_card.say pen in
  let card, json = Work_dive_panes.cards ~bp:(Ops_common.layout_bp model) rect model in
  match Work_dive_panes.subject model with
  | None | Some (Task _ | Verification _) ->
      let inner =
        Work_dive_card.draw_card pen ~cache ~rect
          ~title:(say ~ko:"선택된 목표 상세" ~en:"Selected Goal Detail")
          ~hotkey:(say ~ko:"[z/Esc] 목록으로" ~en:"[z/Esc] Back")
          ()
      in
      Ops_common.draw_observed_empty grid ~rect:inner ~theme ~lang:model.lang
        (Work_store.goals_read model.work)
        ~empty_msg:(Say.make ~ko:"목표를 선택하세요" ~en:"Select a goal to inspect")
  | Some (Goal g) ->
      if not (Rect.is_empty card) then begin
        let phase_hints = phase_keys model g.phase in
        draw_goal pen ~phase_hints
          (Work_dive_card.draw_card pen ~cache ~rect:card
             ~title:(Work_dive_card.title_of pen ~ko:"목표" ~en:"Goal" g.id)
             ~subtitle:g.title
             ~badge:(Work_dive_card.badge pen (Ops_common.goal_phase_badge g.phase))
             ~hotkey:
               (Work_dive_card.key_hints
                  (phase_hints
                  @ [
                      ("J/K", say ~ko:"본문" ~en:"Measure"); ("Space", "JSON"); back pen;
                    ]))
             ())
          g
      end;
      if not (Rect.is_empty json) then
        Work_json_card.draw grid ~rect:json ~theme ~model ~cache (Goal g)
