open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
let caps = Presenter.default_capabilities

(* ---------- What the card says ---------- *)

let reading_notice (model : Model.t) =
  let text ~ko ~en = Some (Say.resolve model.lang (Say.make ~ko ~en)) in
  match Work_store.goals_read model.work with
  | Observed.Loading _ -> text ~ko:"목표 불러오는 중" ~en:"Loading goals"
  | Observed.Failed _ -> text ~ko:"목표 조회 실패" ~en:"Goals unavailable"
  | Observed.Value { freshness = Observed.Stale; _ } ->
      text ~ko:"목표 마지막 조회" ~en:"Last goal read"
  | Observed.Unreported | Observed.Absent -> text ~ko:"목표 미관측" ~en:"Goals not observed"
  | Observed.Value { freshness = Observed.Fresh; _ } -> None

let card_spec (model : Model.t) ~goals ~notice ~has_keys : Card.spec =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  let title = say ~ko:"진행 중인 목표" ~en:"Active Goals" in
  let count = Render_util.int_s (List.length goals) in
  let badge =
    if List.is_empty goals || Option.is_some notice then None
    else
      Some
        {
          Card.glyph = None;
          text = say ~ko:(count ^ " 진행") ~en:(count ^ " active");
          tone = Some Theme.Status_active;
        }
  in
  {
    (Card.default_spec ~title) with
    badge;
    subtitle = (if List.is_empty goals then None else notice);
    hotkey = (if has_keys then Some (say ~ko:"[2] 목표" ~en:"[2] Goals") else None);
    focused = has_keys;
  }

let top_keepers (model : Model.t) =
  let turns (k : Wire_keepers_roster.keeper_summary) =
    Option.value ~default:0 (Observed.to_option k.total_turns)
  in
  let name (k : Wire_keepers_roster.keeper_summary) =
    match turns k with
    | 0 -> k.name
    | n -> k.name ^ "(" ^ Render_util.int_s n ^ ")"
  in
  Option.value ~default:[] (Observed.to_option model.fleet.keepers)
  |> List.stable_sort (fun a b -> Int.compare (turns b) (turns a))
  |> List.take 3 |> List.map name

type footer_line =
  | Standing of { top : string; velocity : string }
      (** The Keepers with the most turns, and the tokens a minute. *)
  | Unlinked_tasks of int

(* The figures of the day are in the band at the top of the screen, so only
   what it leaves out stands here. The Tasks without a Goal come first when
   there is no room for both. *)
let footer (model : Model.t) ~rows =
  let top =
    match top_keepers model with
    | [] -> ""
    | names ->
        let names = String.concat ", " names in
        Say.resolve model.lang (Say.make ~ko:("상위: " ^ names) ~en:("Top: " ^ names))
  in
  let velocity =
    match Pulse_hero_cells.latest_velocity model with
    | None -> ""
    | Some (up, down) ->
        let rate glyph tokens =
          Glyph.to_utf8 glyph ^ " " ^ Format_val.format_value Format_val.Count tokens
        in
        rate Glyph.Delta_up up ^ " " ^ rate Glyph.Delta_down down
  in
  let standing =
    match (top, velocity) with "", "" -> [] | top, velocity -> [ Standing { top; velocity } ]
  in
  let is_unlinked (task : Wire_tasks.task) =
    match task.goal_link with Wire_tasks.Unlinked -> true | Wire_tasks.Linked _ -> false
  in
  let unlinked =
    match List.length (List.filter is_unlinked (Work_store.tasks model.work)) with
    | 0 -> []
    | count -> [ Unlinked_tasks count ]
  in
  let all = standing @ unlinked in
  if rows >= List.length all + 2 then all else if rows >= 3 then unlinked else []

(* ---------- What a goal says ---------- *)

let phase_mark (goal : Wire_goals.goal) =
  match goal.phase with
  | Wire_goals.Awaiting_confirmation -> (Glyph.Action_required, Theme.Status_attention)
  | Wire_goals.Verifying -> (Glyph.Live_working, Theme.Status_active)
  | Wire_goals.Executing | Wire_goals.Completed | Wire_goals.Dropped | Wire_goals.Paused _
  | Wire_goals.Blocked _ ->
      (Glyph.Live_healthy, Theme.Status_ok)

let awaits_confirmation (goal : Wire_goals.goal) =
  match goal.phase with
  | Wire_goals.Awaiting_confirmation -> true
  | Wire_goals.Executing | Wire_goals.Verifying | Wire_goals.Completed | Wire_goals.Dropped
  | Wire_goals.Paused _ | Wire_goals.Blocked _ ->
      false

let progress_text (model : Model.t) (goal : Wire_goals.goal) completion =
  let say ~ko ~en = Say.resolve model.lang (Say.make ~ko ~en) in
  match (completion, goal.phase) with
  | Some (done_count, total), _ ->
      let count = Render_util.int_s done_count ^ "/" ^ Render_util.int_s total in
      say ~ko:("표시 " ^ count) ~en:(count ^ " shown")
  | None, Wire_goals.Awaiting_confirmation -> say ~ko:"확정 대기" ~en:"confirm"
  | None, Wire_goals.Verifying -> say ~ko:"검증 단계" ~en:"verification"
  | ( None,
      ( Wire_goals.Executing | Wire_goals.Completed | Wire_goals.Dropped
      | Wire_goals.Paused _ | Wire_goals.Blocked _ ) ) ->
      Glyph.to_utf8 Glyph.Missing_absent

(* ---------- Drawing ---------- *)

let progress_bar_w = 8

(* The phase and the title from the left; from the right the count of Tasks
   and, on a wide card, its bar. *)
let draw_goal grid ~(content : Rect.t) ~theme ~(model : Model.t) (row : Pulse_card.row)
    (goal : Wire_goals.goal) =
  let { Pulse_card.bg; focused; clip } = row in
  let clip = Rect.make ~x:content.x ~y:clip.y ~w:content.w ~h:1 in
  let completion =
    Work_store.linked_task_completion model.work
      (Work_store.goal_linked_tasks ~goal_id:goal.id model.work)
  in
  let progress = progress_text model goal completion in
  let progress_w = Grapheme.display_width progress in
  let progress_x = Rect.right content - progress_w in
  let bar =
    match completion with
    | Some (done_count, total) when content.w >= 42 ->
        Some (float_of_int done_count /. float_of_int total)
    | Some _ | None -> None
  in
  let right_x =
    if Option.is_some bar then progress_x - progress_bar_w - 1 else progress_x
  in
  let glyph, tone = phase_mark goal in
  let title_x =
    content.x
    + Cell_grid.put_text ~clip grid ~x:content.x ~y:clip.y
        ~style:(Typography.status ~bg ~bold:true theme tone)
        (Glyph.to_utf8 glyph ^ " P" ^ Render_util.int_s goal.priority ^ " ")
  in
  let title_w = right_x - title_x - 2 in
  if title_w > 3 then
    Pulse_card.put grid ~clip ~x:title_x ~w:title_w
      ~style:
        (if focused || awaits_confirmation goal then Typography.anchor ~bg theme
         else Typography.primary ~bg theme)
      goal.title;
  Option.iter
    (fun ratio ->
      if right_x > title_x then
        ignore
          (Chart.draw_ratio_bar_run ~clip grid ~x:right_x ~y:clip.y ~width:progress_bar_w
             ~theme ~bg ~unicode:caps.unicode_blocks ~gradient:Chart.Gradient.Efficiency
             ~ratio))
    bar;
  if progress_x > title_x then
    Pulse_card.put grid ~clip ~x:progress_x ~w:progress_w
      ~style:(Typography.structure ~bg theme) progress

let draw_goals grid ~inner ~(content : Rect.t) ~theme ~(model : Model.t) ~goals ~has_keys =
  let total = List.length goals in
  let chosen = Text_util.clamp_index total model.work.pulse_goal_index in
  let with_measures = content.h >= total * 2 in
  let room = Int.max 1 (if with_measures then content.h / 2 else content.h) in
  let first = Pulse_card.first_shown ~total ~room ~chosen in
  let draw_measure y (goal : Wire_goals.goal) =
    let clip = Rect.make ~x:(content.x + 2) ~y ~w:(content.w - 2) ~h:1 in
    Pulse_card.put grid ~clip ~x:clip.x ~w:clip.w ~style:(Typography.whisper theme)
      goal.measure
  in
  let bottom = Rect.bottom content in
  let rec draw_from y index = function
    | goal :: rest when y < bottom ->
        let row =
          Pulse_card.row grid ~inner ~theme ~y ~chosen:(Int.equal index chosen) ~has_keys
        in
        draw_goal grid ~content ~theme ~model row goal;
        let measured =
          with_measures && y + 1 < bottom && not (String.equal (String.trim goal.measure) "")
        in
        if measured then draw_measure (y + 1) goal;
        draw_from (if measured then y + 2 else y + 1) (index + 1) rest
    | _ :: _ | [] -> ()
  in
  draw_from content.y first (List.drop first goals)

let draw_footer_line grid ~(content : Rect.t) ~theme ~(model : Model.t) ~y line =
  let clip = Rect.make ~x:content.x ~y ~w:content.w ~h:1 in
  match line with
  | Standing { top; velocity } ->
      Render_util.put_left_right grid ~clip ~y ~left_text:top
        ~left_style:(Typography.structure theme) ~right_text:velocity
        ~right_style:(Typography.whisper theme)
  | Unlinked_tasks count ->
      let tone = Theme.Status_attention in
      let count = Render_util.int_s count in
      Card.draw_left_rail ~tone grid ~x:content.x ~y ~h:1 ~theme;
      Pulse_card.put grid ~clip ~x:(content.x + 2) ~w:(content.w - 2)
        ~style:(Typography.status ~bold:true theme tone)
        (Pulse_card.marked model Glyph.Warning_triangle
           ~ko:("미연결 작업 " ^ count ^ "건")
           ~en:(count ^ " unlinked tasks"))

let render_goals_and_scorecard_panel grid ~cache ~rect ~theme ~(model : Model.t) ~bp =
  if not (Rect.is_empty rect) then begin
    let has_keys = Pulse_card.has_keys model Model.Pulse_goals in
    let goals = Work_store.pulse_active_goals model.work in
    let notice = reading_notice model in
    let inner =
      Card.draw ~cache grid ~rect ~theme (card_spec model ~goals ~notice ~has_keys)
    in
    let content = Card.pad_inner ~pad_x:(Layout.card_pad_x_for_width bp inner.w) inner in
    if not (Rect.is_empty content) then begin
      let footer = footer model ~rows:content.h in
      let footer_y = Rect.bottom content - List.length footer in
      let above =
        Rect.make ~x:content.x ~y:content.y ~w:content.w ~h:(footer_y - content.y)
      in
      if List.is_empty goals then
        Pulse_card.put_notice grid ~area:above ~theme
          (Pulse_card.Quiet
             (match notice with
             | Some notice -> notice
             | None ->
                 Say.resolve model.lang
                   (Say.make ~ko:"진행 중인 목표 없음 · [2] 파이프라인에서 생성"
                      ~en:"No active goals · create in [2] Pipeline")))
      else draw_goals grid ~inner ~content:above ~theme ~model ~goals ~has_keys;
      List.iteri
        (fun i line ->
          draw_footer_line grid ~content ~theme ~model ~y:(footer_y + i) line)
        footer
    end
  end
