open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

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

let fact_label_width = 14

let draw_facts pen (layout : Task_dive_layout.t) (task : Wire_tasks.task) =
  let { Work_dive_card.grid; theme; _ } = pen in
  let say = Work_dive_card.say pen in
  let absent = Glyph.to_utf8 Glyph.Missing_absent in
  let fact (row : Rect.t) =
    Ops_common.draw_kv_row grid ~rect:row ~y:row.y ~theme
      ~bg:(Work_dive_card.background pen) ~label_w:fact_label_width
  in
  fact layout.assignee
    ~key:(say ~ko:"담당자" ~en:"Assignee")
    ~value:
      (Option.fold (Wire_tasks.assignee task.status) ~none:absent ~some:(fun name ->
           "@" ^ name))
    ();
  fact layout.started
    ~key:(say ~ko:"시작 시각" ~en:"Started")
    ~value:(Option.value (Wire_tasks.started_at task.status) ~default:absent)
    ~val_fg:theme.text_muted ~val_attrs:Attr.italic ();
  let value, val_fg =
    match task.goal_link with
    | Linked goal_id -> (Glyph.to_utf8 Glyph.Check_mark ^ " " ^ goal_id, theme.status_ok)
    | Unlinked ->
        ( Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ say ~ko:"미연결" ~en:"Unlinked"
        , theme.status_attention )
  in
  fact layout.goal ~key:(say ~ko:"목표 연결" ~en:"Goal Link") ~value ~val_fg ()

let draw_description pen ~focused (task : Wire_tasks.task)
    (description : Task_detail_layout.description) =
  let { Work_dive_card.grid; theme; model } = pen in
  let { Task_detail_layout.heading; body; _ } = description in
  let say = Work_dive_card.say pen in
  let scroll = model.work.task_dive_desc_scroll in
  let total =
    Task_detail_layout.description_lines ~theme description
    |> Markdown.draw_lines grid ~rect:body ~theme ~scroll
  in
  let title =
    match Task_detail_layout.criteria task with
    | None -> say ~ko:"작업 설명" ~en:"Description"
    | Some _ -> say ~ko:"작업 내용" ~en:"Task details"
  in
  Work_dive_card.draw_heading pen heading ~focused
    (title
    ^ Work_dive_card.position ~shown:body ~total ~scroll ~unit:(say ~ko:"줄" ~en:"L") ())

let draw_verification pen ~focused
    ({ request; area = _; notices; heading; checklist; diff } :
      Task_dive_layout.verification) =
  let { Work_dive_card.grid; theme; model } = pen in
  let say = Work_dive_card.say pen in
  let scroll = Int.max 0 model.work.task_dive_verif_scroll in
  let total = Work_dive_content.rejection_diff_row_count ~lang:model.lang request in
  Work_dive_card.draw_notices pen notices;
  Work_dive_card.draw_heading pen heading ~focused
    (Printf.sprintf "%s%s · [Enter] %s"
       (say ~ko:"검증 증거 · 반려 Diff" ~en:"Verification Evidence & Rejection Diff")
       (Work_dive_card.position ~shown:diff ~total ~scroll ())
       (say ~ko:"검증 상세" ~en:"Inspect"));
  Work_verification_parts.draw_evidence_checklist ~scroll grid ~rect:checklist ~theme
    ~model request;
  Work_dive_card.draw_rejection pen diff ~scroll request

let back pen = ("z/Esc", Work_dive_card.say pen ~ko:"뒤로" ~en:"Back")

let header_keys pen (task : Wire_tasks.task) =
  let say = Work_dive_card.say pen in
  let link =
    match task.status, task.goal_link with
    | (Todo | Claimed _ | InProgress _ | AwaitingVerification _), Unlinked ->
        [ ("g", say ~ko:"목표 연결" ~en:"Link Goal") ]
    | (Todo | Claimed _ | InProgress _ | AwaitingVerification _), Linked _
    | (Done _ | Cancelled _), (Unlinked | Linked _) ->
        []
  in
  (("x", say ~ko:"취소" ~en:"Cancel") :: link) @ [ ("Space", "JSON"); back pen ]

let pane_keys pen =
  let say = Work_dive_card.say pen in
  let scroll = ("↑↓/PgDn", say ~ko:"스크롤" ~en:"Scroll") in
  let inspect = ("Enter", say ~ko:"검증 상세" ~en:"Verif") in
  function
  | Some _, Some _ -> [ ("←/→/Tab", say ~ko:"섹션" ~en:"Section"); scroll; inspect ]
  | None, Some _ -> [ scroll; inspect ]
  | (Some _ | None), None -> [ scroll ]

let draw_task pen inner (task : Wire_tasks.task) =
  let { Work_dive_card.grid; theme; model } = pen in
  let layout =
    Task_dive_layout.of_task ~lang:model.lang ~bp:(Ops_common.layout_bp model) inner model.work task
  in
  let on_description, on_verification =
    match Work_dive_card.focused_pane pen with
    | Some (Task_description _) -> (true, false)
    | Some (Task_verification _) -> (false, true)
    | Some
        ( Goal_tasks _ | Goal_verifications _ | Verification_card _ | Raw_json _ )
    | None ->
        (false, false)
  in
  Work_dive_card.draw_title pen layout.title ~title:task.title
    ~right_meta:
      (Printf.sprintf "P%d%s" task.priority
         (Option.fold task.updated_at ~none:"" ~some:(fun at -> " · " ^ at)))
    ?subtitle:(Option.map (fun name -> "@" ^ name) (Wire_tasks.assignee task.status))
    ();
  draw_task_stepper grid ~rect:layout.stepper ~theme ~model task.status;
  draw_facts pen layout task;
  Option.iter (draw_description pen ~focused:on_description task) layout.description;
  Option.iter (draw_verification pen ~focused:on_verification) layout.verification;
  Work_dive_card.draw_notices pen layout.notices;
  Work_dive_card.draw_keys pen layout.keys
    (pane_keys pen (layout.description, layout.verification)
    @ [
        ("x", Work_dive_card.say pen ~ko:"작업 취소" ~en:"Cancel");
        ("Space", "JSON");
        back pen;
      ])

let render ~(model : Model.t) ~cache ~rect ~theme grid =
  let pen : Work_dive_card.pen = { grid; theme; model } in
  match Work_dive_panes.subject model with
  | None | Some (Goal _ | Verification _) ->
      let inner =
        Work_dive_card.draw_card pen ~cache ~rect
          ~title:(Work_dive_card.say pen ~ko:"작업 상세" ~en:"Task Detail")
          ~hotkey:(Work_dive_card.key_hints [ back pen ])
          ()
      in
      Ops_common.draw_observed_empty grid ~rect:inner ~theme ~lang:model.lang
        model.work.planning
        ~empty_msg:(Say.make ~ko:"작업을 선택하세요" ~en:"Select a task")
  | Some (Task task) ->
      let card, json =
        Work_dive_panes.cards ~bp:(Ops_common.layout_bp model) rect model
      in
      if not (Rect.is_empty card) then
        draw_task pen
          (Work_dive_card.draw_card pen ~cache ~rect:card
             ~title:(Work_dive_card.title_of pen ~ko:"작업" ~en:"Task" task.id)
             ~subtitle:task.title
             ~badge:(Work_dive_card.badge pen (Ops_common.task_badge task))
             ~hotkey:(Work_dive_card.key_hints (header_keys pen task))
             ())
          task;
      if not (Rect.is_empty json) then
        Work_json_card.draw grid ~rect:json ~theme ~model ~cache (Task task)
