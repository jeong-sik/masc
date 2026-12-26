open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Work_dive_card

(* Its keys act on the verifications, so then the card is their list. *)
let takes_keys pen = Pane_focus.pane_takes_keys pen.model 1

(* --- The frame --- *)

let tasks_notice pen =
  Ops_common.observed_read_notice ~lang:pen.model.lang pen.model.work.planning
  |> Option.map (fun notice -> say pen ~ko:"작업" ~en:"Tasks" ^ " " ^ notice)

let links_badge pen ({ tasks; verifications; _ } : Goal_links_layout.links) :
    Card.badge option =
  let work = pen.model.work in
  let read_is_whole = Option.is_none (Work_verification_parts.verification_notice pen.model) in
  let { Work_store.passed; rejected; pending = _; without_verdict = _; superseded = _ } =
    Work_store.count_verification_outcomes verifications
  in
  let toned glyph tone text = Some { Card.glyph = Some glyph; text; tone = Some tone } in
  if Option.is_some (tasks_notice pen) then None
  else if rejected > 0 && read_is_whole then
    toned Glyph.Live_failing Theme.Status_critical
      (Printf.sprintf "%d/%d" rejected (List.length verifications))
  else if passed > 0 && read_is_whole then
    toned Glyph.Check_mark Theme.Status_ok
      (Printf.sprintf "%d %s" passed (say pen ~ko:"통과" ~en:"pass"))
  else
    match tasks, Work_store.unlinked_task_count work with
    | [], unlinked when unlinked > 0 ->
        toned Glyph.Warning_triangle Theme.Status_attention
          (Printf.sprintf "%d/%d" unlinked (List.length (Work_store.tasks work)))
    | tasks, _ ->
        Some { Card.glyph = None; text = Int.to_string (List.length tasks); tone = None }

let requests_badge pen : Card.badge option =
  match Work_verification_parts.verification_notice pen.model with
  | Some _ -> None
  | None ->
      Some
        {
          Card.glyph = Some Glyph.Action_required;
          text =
            Int.to_string
              (List.length (Work_store.filtered_verifications pen.model.work));
          tone = Some Theme.Status_active;
        }

let frame pen (links : Goal_links_layout.links) : Card.spec =
  if takes_keys pen then
    let work = pen.model.work in
    let title, other_view =
      match work.verification_view with
      | `Pending ->
          ( say pen ~ko:"검증 대기열" ~en:"Awaiting Verifications"
          , say pen ~ko:"[v] 이력 · [Enter] 상세" ~en:"[v] History · [Enter] Dive" )
      | `All ->
          ( say pen ~ko:"검증 이력" ~en:"Verification History"
          , say pen ~ko:"[v] 대기열 · [Enter] 상세" ~en:"[v] Awaiting · [Enter] Dive" )
    in
    let hotkey =
      match Work_store.verification_read_allows_verdict work with
      | Error _ -> other_view
      | Ok () ->
          say pen ~ko:"[a] 승인 · [x] 반려 · [v] 전체/대기 · [Enter] 상세"
            ~en:"[a] Approve · [x] Reject · [v] All/Pending · [Enter] Dive"
    in
    {
      (Card.default_spec ~title) with
      badge = requests_badge pen;
      hotkey = Some hotkey;
      focused = Pane_focus.pane_focused pen.model 1;
    }
  else
    {
      (Card.default_spec
         ~title:(say pen ~ko:"연결 작업 · 검증" ~en:"Tasks & Verification"))
      with
      subtitle =
        (match tasks_notice pen with
        | Some _ as notice -> notice
        | None -> Option.map (fun (goal : Wire_goals.goal) -> goal.id) links.goal);
      badge = links_badge pen links;
      hotkey =
        Some
          (say pen ~ko:"[Tab] 검증 선택 · [v] 전체/대기"
             ~en:"[Tab] Select · [v] All/Pending");
      focused = false;
    }

(* --- The rows --- *)

let put pen (row : Rect.t) ~x ~max_w ~style text =
  Ops_common.put_line ~clip:row pen.grid ~x ~y:row.y ~max_w ~style text

(* One item to a row, as many as fit. *)
let each_row (rect : Rect.t) items draw =
  List.iteri
    (fun i item -> draw { rect with y = rect.y + i; h = 1 } item)
    (List.take rect.h items)

let assignee (task : Wire_tasks.task) =
  Option.map (fun name -> "@" ^ name) (Wire_tasks.assignee task.status)

let task_id_max_width = 12
let task_text_min_width = 8

(* A title that keeps fewer cells than this gives its place to the state. *)
let title_min_width = 6

let draw_linked_task pen ~verifications (row : Rect.t) (task : Wire_tasks.task) =
  let theme = pen.theme and bg = background pen in
  let glyph, tone, state = Ops_common.task_badge task in
  let review =
    List.find_opt
      (fun (v : Wire_verification.verification_request) ->
        String.equal v.task_id task.id)
      verifications
    |> Option.map (fun (v : Wire_verification.verification_request) ->
           let glyph, tone, label =
             match v.review_observation with
             | Some { state; _ } -> Ops_common.review_state_badge state
             | None ->
                 ( Glyph.Action_required
                 , Theme.Status_attention
                 , Say.make ~ko:"검증" ~en:"verify" )
           in
           (Glyph.to_utf8 glyph ^ " " ^ Say.resolve pen.model.lang label, tone))
  in
  let who = assignee task in
  let after_text =
    let width text = Grapheme.display_width text + 2 in
    Option.fold review ~none:0 ~some:(fun (text, _) -> width text)
    + Option.fold who ~none:0 ~some:width
  in
  let glyph_w =
    put pen row ~x:row.x ~max_w:row.w
      ~style:(Typography.status ~bg ~bold:true theme tone)
      (Glyph.to_utf8 glyph ^ " ")
  in
  let text_w = Int.max task_text_min_width (row.w - glyph_w - after_text) in
  let id_w =
    put pen row ~x:(row.x + glyph_w)
      ~max_w:(Int.min task_id_max_width text_w)
      ~style:(Typography.structure ~bg theme)
      (task.id ^ " ")
  in
  let title_x = row.x + glyph_w + id_w in
  let title_w = Int.max 0 (text_w - id_w) in
  ignore
    (put pen row ~x:title_x ~max_w:title_w
       ~style:(Typography.primary ~bg theme)
       (if title_w >= title_min_width then task.title
        else Say.resolve pen.model.lang state));
  (* From the right end, each only where it leaves the title some cells. *)
  let from_right ~right ~gap ~style text =
    let width = Grapheme.display_width text in
    let x = right - width in
    if x > title_x + gap then begin
      ignore (put pen row ~x ~max_w:width ~style text);
      x - 2
    end
    else right
  in
  let right =
    match review with
    | None -> Rect.right row
    | Some (text, tone) ->
        from_right ~right:(Rect.right row) ~gap:4
          ~style:(Typography.status ~bg ~bold:true theme tone)
          text
  in
  Option.iter
    (fun who ->
      ignore (from_right ~right ~gap:6 ~style:(Typography.whisper ~bg theme) who))
    who

let draw_candidate pen (row : Rect.t) (task : Wire_tasks.task) =
  let theme = pen.theme and bg = background pen in
  let glyph, tone, _ = Ops_common.task_badge task in
  let who = Option.value (assignee task) ~default:"" in
  let who_w = Grapheme.display_width who in
  let glyph_w =
    put pen row ~x:row.x ~max_w:row.w
      ~style:(Typography.status ~bg theme tone)
      (Glyph.to_utf8 glyph ^ " ")
  in
  ignore
    (put pen row ~x:(row.x + glyph_w)
       ~max_w:(Int.max 0 (row.w - glyph_w - if who_w > 0 then who_w + 2 else 0))
       ~style:(Typography.primary ~bg theme)
       (task.id ^ "  " ^ task.title));
  if who_w > 0 && row.w > glyph_w + who_w + 4 then
    ignore
      (put pen row ~x:(Rect.right row - who_w) ~max_w:who_w
         ~style:(Typography.whisper ~bg theme) who)

(* A selected row is lit over the whole width of the card. *)
let draw_request pen ~(card : Rect.t) ~selected (row : Rect.t)
    (request : Wire_verification.verification_request) =
  let theme = pen.theme in
  let bg = if selected then Color.of_rgb theme.selection_bg else background pen in
  if selected then begin
    let whole = { card with y = row.y; h = 1 } in
    Cell_grid.fill_rect ~clip:card pen.grid ~rect:whole
      ~style:(Typography.primary ~bg theme) ();
    Cell_grid.put_glyph ~clip:whole pen.grid ~x:card.x ~y:row.y
      ~style:(Typography.accent ~bg ~bold:true theme)
      Glyph.Left_rail
  end;
  let glyph, tone, label, detail =
    match request.review_observation with
    | Some { state; detail; _ } ->
        let glyph, tone, label = Ops_common.review_state_badge state in
        (glyph, tone, label, detail)
    | None ->
        ( Glyph.Action_required
        , Theme.Status_attention
        , Say.make ~ko:"대기" ~en:"Pending"
        , Option.value request.evidence_projection_error ~default:request.task_title )
  in
  let head_w =
    put pen row ~x:row.x ~max_w:row.w
      ~style:(Typography.status ~bg ~bold:true theme tone)
      (Printf.sprintf "%s %s  %s  " (Glyph.to_utf8 glyph)
         (Say.resolve pen.model.lang label)
         request.task_id)
  in
  let detail_style =
    match tone with
    | _ when selected -> Typography.anchor ~bg theme
    | Theme.Status_critical -> Typography.status ~bg theme Theme.Status_critical
    | Theme.Status_ok | Theme.Status_active | Theme.Status_attention
    | Theme.Status_ai | Theme.Status_historical ->
        Typography.whisper ~bg theme
  in
  ignore
    (put pen row ~x:(row.x + head_w)
       ~max_w:(Int.max 0 (row.w - head_w))
       ~style:detail_style detail)

let draw_requests pen ~card (rect : Rect.t) requests =
  let total = List.length requests in
  let selected = Text_util.clamp_index total pen.model.work.verif_selected_index in
  let first, _ =
    Table.compute_viewport ~total_rows:total ~viewport_rows:rect.h
      ~scroll:pen.model.work.verif_scroll_offset ~selected:(Some selected)
  in
  let numbered = List.mapi (fun i request -> (i, request)) requests in
  each_row rect (List.drop first numbered) (fun row (i, request) ->
      draw_request pen ~card ~selected:(takes_keys pen && Int.equal i selected) row request)

let draw_tasks pen ~verifications : Goal_links_layout.tasks -> unit = function
  | Unsaid -> ()
  | Linked { rows; tasks } -> each_row rows tasks (draw_linked_task pen ~verifications)
  | None_linked { notice; heading; rows; candidates } ->
      Ops_common.draw_observed_empty pen.grid ~rect:notice ~theme:pen.theme
        ~lang:pen.model.lang pen.model.work.planning
        ~empty_msg:
          (Say.make ~ko:"표시할 연결 작업이 없습니다" ~en:"No linked tasks in this read");
      draw_heading pen heading
        (say pen ~ko:"연결 가능 활성 작업" ~en:"Active Unlinked Candidates");
      each_row rows candidates (draw_candidate pen)

let draw_body pen ~card ~verifications : Goal_links_layout.body -> unit = function
  | No_verifications rect ->
      Ops_common.draw_observed_empty pen.grid ~rect ~theme:pen.theme
        ~lang:pen.model.lang pen.model.work.verifications
        ~empty_msg:
          (match Work_verification_parts.verification_notice pen.model with
          | Some _ ->
              Say.make ~ko:"이 조회에서 표시할 수 있는 검증 항목이 없습니다"
                ~en:"This read has no displayable verification rows"
          | None ->
              Say.make ~ko:"표시할 검증 항목이 없습니다" ~en:"No verification rows")
  | No_goal rect ->
      Ops_common.draw_observed_empty pen.grid ~rect ~theme:pen.theme
        ~lang:pen.model.lang
        (Work_store.goals_read pen.model.work)
        ~empty_msg:
          (Say.make ~ko:"목표를 선택하면 연결 작업이 표시됩니다"
             ~en:"Select a goal to view linked tasks")
  | Links { tasks; heading; rows; requests } ->
      draw_tasks pen ~verifications tasks;
      draw_heading pen heading
        (Printf.sprintf "%s (%d)"
           (say pen ~ko:"검증 결과" ~en:"Verifications")
           (List.length requests));
      draw_requests pen ~card rows requests

let draw_backlog pen (rect : Rect.t) warnings =
  if not (Rect.is_empty rect) then begin
    let theme = pen.theme and bg = background pen in
    Card.draw_hairline ~pad_x:0 ~bg pen.grid ~rect ~y:rect.y ~theme;
    let _, text = Rect.split_v rect ~top_h:1 in
    Card.draw_left_rail ~bg ~tone:Theme.Status_attention pen.grid ~x:text.x ~y:text.y
      ~h:text.h ~theme;
    each_row text
      [
        ( Typography.status ~bg theme Theme.Status_attention
        , String.concat Typography.sep_dot warnings );
        ( Typography.whisper ~bg theme
        , say pen
            ~ko:"Goal 미연결 Task는 완료 시 Candle 미귀속 상태로 기록됩니다"
            ~en:"Tasks without goal_id record unattributed Candles on completion" );
      ]
      (fun row (style, line) ->
        ignore
          (put pen row ~x:(row.x + 2) ~max_w:(Int.max 0 (row.w - 2)) ~style line))
  end

let draw pen ~cache ~rect ~warnings (links : Goal_links_layout.links) =
  let card = Card.draw ~cache pen.grid ~rect ~theme:pen.theme (frame pen links) in
  if not (Rect.is_empty card) then begin
    let { Goal_links_layout.notices; body; backlog } =
      Goal_links_layout.of_links
        ~bp:(Ops_common.layout_bp pen.model)
        ~focused:(takes_keys pen) card pen.model links
    in
    draw_notices pen notices;
    draw_body pen ~card ~verifications:links.verifications body;
    draw_backlog pen backlog warnings
  end
