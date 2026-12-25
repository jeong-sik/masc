open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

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

let fact_label_width = 12

(* What the parts of the card are drawn with. *)
type pen = {
  grid : Cell_grid.t;
  theme : Theme.t;
  model : Model.t;
  content : Rect.t;
}

let background pen = Color.of_rgb pen.theme.surface_1

let draw_fact pen ~(row : Rect.t) ~key ~value ~val_fg ?val_attrs () =
  Ops_common.draw_kv_row pen.grid ~rect:pen.content ~y:row.y ~theme:pen.theme
    ~bg:(background pen) ~label_w:fact_label_width
    ~key:(Say.resolve pen.model.lang key)
    ~value ~val_fg ?val_attrs ()

let draw_heading pen (heading : Rect.t) label =
  if not (Rect.is_empty heading) then
    Card.draw_hairline ~pad_x:0 ~bg:(background pen)
      ~label:(Say.resolve pen.model.lang label)
      pen.grid ~rect:pen.content ~y:heading.y ~theme:pen.theme

let draw_title pen ~(inner : Rect.t) (title : Rect.t) (g : Wire_goals.goal) =
  let criterion, tone =
    criterion_badge_text ~lang:pen.model.lang g.criterion_verdict
  in
  if title.h >= 2 then
    let right_meta =
      match g.due_date, g.updated_at with
      | Some due, _ ->
          Ops_common.say pen.model ~ko:("마감 " ^ due) ~en:("due " ^ due)
      | None, Some updated -> updated
      | None, None -> ""
    in
    Card.draw_section_band
      ~pad_x:(Ops_common.pad_x_for ~model:pen.model inner)
      pen.grid
      ~rect:{ inner with y = title.y; h = title.h }
      ~theme:pen.theme
      ~left_title:(Printf.sprintf "P%d  %s" g.priority g.title)
      ~right_meta ~subtitle:criterion ()
  else if title.h = 1 then
    draw_fact pen ~row:title
      ~key:(Say.make ~ko:"성공조건" ~en:"Criterion")
      ~value:criterion
      ~val_fg:(Theme.status_color pen.theme tone)
      ()

let draw_gauge pen
    ({ gauge_rect; done_count; total; observed_at } : Goal_detail_layout.gauge) =
  let count n = Observed.known ~observed_at (Float.of_int n) in
  let spec : Chart.Spec.t =
    {
      title = Say.make ~ko:"표시된 연결 작업" ~en:"Linked Task Rows";
      kind =
        Chart.Spec.Ratio_gauge
          {
            used = count done_count;
            limit = count total;
            unit = Format_val.Count;
            gradient = Chart.Gradient.Efficiency;
            reset_hint = None;
          };
      hotkey_hint = None;
    }
  in
  ignore
    (Chart.draw pen.grid ~rect:gauge_rect ~theme:pen.theme
       ~caps:Ops_common.default_caps ~lang:pen.model.lang ~show_title:false spec)

let draw_note pen (row, note) (g : Wire_goals.goal) =
  let reviewed_at =
    match g.last_review_at with
    | Some at -> Typography.sep_dot ^ at
    | None -> ""
  in
  draw_fact pen ~row
    ~key:(Say.make ~ko:"심사 노트" ~en:"Review Note")
    ~value:(note ^ reviewed_at) ~val_fg:pen.theme.text_muted
    ~val_attrs:Attr.italic ()

let draw_warnings pen (row : Rect.t) warnings =
  if not (Rect.is_empty row) then begin
    let bg = background pen in
    Card.draw_left_rail ~bg ~tone:Theme.Status_attention pen.grid ~x:row.x
      ~y:row.y ~h:1 ~theme:pen.theme;
    ignore
      (Ops_common.put_line ~clip:pen.content pen.grid ~x:(row.x + 2) ~y:row.y
         ~max_w:(Int.max 0 (row.w - 2))
         ~style:(Typography.status ~bg pen.theme Theme.Status_attention)
         (String.concat Typography.sep_dot warnings))
  end

let draw_criteria pen ~scroll ({ heading; body } : Goal_detail_layout.section)
    markdown =
  draw_heading pen heading
    (Say.make ~ko:"성공 조건 · 측정 절차" ~en:"Success Criteria & Procedure");
  if not (Rect.is_empty body) then
    ignore
      (Markdown.draw pen.grid ~rect:body ~theme:pen.theme ~osc8:true ~scroll
         markdown)

let draw_submitted pen (body : Rect.t)
    (request : Wire_verification.verification_request) =
  let lines, tone, glyph =
    match request.submitted_evidence with
    | Wire_verification.Submitted [] ->
        ( [
            Ops_common.say pen.model ~ko:"제출된 증거 없음"
              ~en:"No evidence submitted";
          ]
        , Theme.Status_historical
        , Glyph.Missing_unreported )
    | Submitted lines -> (lines, Theme.Status_active, Glyph.Separator_dot)
    | Submission_gap gap ->
        ( [ Work_store.submission_gap_text ~lang:pen.model.lang gap ]
        , Theme.Status_attention
        , Glyph.Missing_unreported )
  in
  let style = Typography.status ~bg:(background pen) pen.theme tone in
  List.iteri
    (fun i line ->
      ignore
        (Ops_common.put_line ~clip:pen.content pen.grid ~x:body.x ~y:(body.y + i)
           ~max_w:body.w ~style
           (Glyph.to_utf8 glyph ^ " " ^ line)))
    (List.take body.h lines)

let draw_proof pen ~scroll
    (proof, ({ heading; body } : Goal_detail_layout.section)) =
  match (proof : Goal_detail_layout.proof) with
  | Rejected request ->
      draw_heading pen heading
        (Say.make ~ko:"검증 반려 Diff" ~en:"Rejection Diff");
      ignore
        (Diff.draw pen.grid ~rect:body ~theme:pen.theme ~scroll
           (Work_verification_parts.build_rejection_diff_rows ~model:pen.model
              request))
  | Submitted request ->
      draw_heading pen heading
        (Say.make ~ko:"제출 증거" ~en:"Submitted Evidence");
      draw_submitted pen body request

let keys_of_phase phase =
  let say ko en = Say.make ~ko ~en in
  let zoom = ("Enter/z", say "확대" "Zoom") in
  let pause = ("x", say "일시정지" "Pause") in
  match phase with
  | Wire_goals.Awaiting_confirmation ->
      [ ("a", say "완료 확정" "Confirm"); zoom; pause ]
  | Wire_goals.Paused _ ->
      [ ("a", say "재개" "Resume"); zoom; ("x", say "중단" "Drop") ]
  | Wire_goals.Blocked _ -> [ ("a", say "차단 해제" "Unblock"); zoom; pause ]
  | Wire_goals.Completed | Wire_goals.Dropped ->
      [ ("a", say "다시 열기" "Reopen"); zoom ]
  | Wire_goals.Executing | Wire_goals.Verifying ->
      [ zoom; ("c", say "검증 요청" "Verify"); pause ]

let draw_actions pen (actions : Rect.t) phase =
  if not (Rect.is_empty actions) then begin
    let bg = background pen in
    if actions.h >= 2 then
      Card.draw_hairline ~pad_x:0 ~bg pen.grid ~rect:pen.content ~y:actions.y
        ~theme:pen.theme;
    ignore
      (Ops_common.draw_keycap_bar pen.grid
         ~rect:{ actions with y = Rect.bottom actions - 1; h = 1 }
         ~theme:pen.theme ~bg
         (List.map
            (fun (key, label) -> (key, Say.resolve pen.model.lang label))
            (keys_of_phase phase)))
  end

let draw grid ~theme ~(model : Model.t) ~inner ~warnings (g : Wire_goals.goal)
    (layout : Goal_detail_layout.t) =
  let pen = { grid; theme; model; content = layout.content } in
  let scroll = model.work.detail_scroll_offset in
  draw_title pen ~inner layout.title g;
  ignore
    (Work_goal_zoomed_view.draw_goal_pipeline_stepper grid ~rect:layout.stepper
       ~theme ~model g.phase);
  Option.iter (draw_gauge pen) layout.gauge;
  Option.iter (fun note -> draw_note pen note g) layout.note;
  draw_warnings pen layout.warnings warnings;
  draw_criteria pen ~scroll layout.criteria layout.criteria_markdown;
  Option.iter (draw_proof pen ~scroll) layout.proof;
  draw_actions pen layout.actions g.phase
