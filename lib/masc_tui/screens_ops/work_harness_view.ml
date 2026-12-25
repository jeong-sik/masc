open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let render_harness ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Ops_common.theme_of_model model in
    let bp = Ops_common.layout_bp model in
    let left_rect, right_rect =
      if Model.is_zoomed_active model then
        (Rect.empty, rect)
      else
        let left_ratio =
          Sidebar_layout.effective_split_ratio_for_width ~total_w:rect.w ~base:0.48 model
        in
        Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
          ~top_ratio:0.48 bp rect
    in
    let hh_opt = Observed.to_option model.work.harness_health in
    let status_badge =
      let badge glyph tone text : Card.badge option =
        Some { glyph = Some glyph; text; tone = Some tone }
      in
      match model.work.harness_read, hh_opt with
      | Observed.Loading { since_ns; _ }, _ ->
          let elapsed =
            Clock.Mono.seconds_since model.freshness.last_mono ~since:since_ns
            |> Float.max 0. |> Format_val.format_duration_s
          in
          badge (Chat_live_phase.progress_glyph model) Theme.Status_active
            (Ops_common.say model ~ko:("조회 중 · " ^ elapsed)
               ~en:("Reading · " ^ elapsed))
      | Observed.Failed failure, previous ->
          (match Observed.refusal_notice failure, previous with
           | Some notice, Some _ ->
               let label = Say.concat ~sep:" · "
                   [ notice; Say.make ~ko:"이전 표본" ~en:"Last sample" ] in
               badge Glyph.Warning_triangle Theme.Status_attention (Say.resolve model.lang label)
           | Some notice, None ->
               if Rect.is_empty left_rect then
                 badge Glyph.Warning_triangle Theme.Status_attention (Say.resolve model.lang notice)
               else None
           | None, _ ->
               badge Glyph.Live_failing Theme.Status_critical
                 (Ops_common.say model ~ko:"조회 실패" ~en:"Read failed"))
      | (Observed.Value _ | Observed.Absent | Observed.Unreported), Some hh ->
          let stale = Observed.is_stale model.work.harness_health in
          if stale then
            badge Glyph.Transport_stale Theme.Status_historical
              (Ops_common.say model ~ko:"이전 표본" ~en:"Last sample")
          else if hh.unreadable_verdicts_count > 0 then
            let count = string_of_int hh.unreadable_verdicts_count in
            badge Glyph.Warning_triangle Theme.Status_attention
              (Ops_common.say model ~ko:("표본 누락 " ^ count ^ "건")
                 ~en:(count ^ " unreadable in sample"))
          else
            let age =
              Ops_common.format_age ~now_unix:model.freshness.last_wall_unix
                hh.generated_at ~lang:model.lang
            in
            badge Glyph.Live_idle Theme.Status_historical
              (Ops_common.say model ~ko:("표본 · " ^ age) ~en:("Sample · " ^ age))
      | (Observed.Value _ | Observed.Absent | Observed.Unreported), None -> None
    in
    let left_spec : Card.spec =
      {
        (Card.default_spec
           ~title:
             (Ops_common.say model ~ko:"하네스 판정 이력"
                ~en:"Harness Health & Verdicts"))
        with
        badge = status_badge;
        hotkey =
          (if Pane_focus.pane_focused model 0 then
             Some
               (Ops_common.say model ~ko:"[y] 승인 · [n] 반려"
                  ~en:"[y] Approve · [n] Reject")
           else None);
        focused = Pane_focus.pane_focused model 0;
      }
    in
    let l_inner = Card.draw ~cache grid ~rect:left_rect ~theme left_spec in
    if not (Rect.is_empty l_inner) then begin
      let verdicts = Work_store.filtered_harness_verdicts model.work in
      match hh_opt, verdicts with
      | Some _, _ :: _ ->
          let columns : Table.column list =
            [
              {
                id = "verdict";
                header = Say.make ~ko:"판정" ~en:"Verdict";
                priority = 0;
                min_width = 7;
                max_width = Some 10;
                weight = 1;
                align = Table.Left;
              };
              {
                id = "task";
                header = Say.make ~ko:"작업" ~en:"Task";
                priority = 0;
                min_width = 14;
                max_width = None;
                weight = 3;
                align = Table.Left;
              };
              {
                id = "agent";
                header = Say.make ~ko:"키퍼" ~en:"Keeper";
                priority = 1;
                min_width = 10;
                max_width = Some 16;
                weight = 2;
                align = Table.Left;
              };
              {
                id = "eval";
                header = Say.make ~ko:"평가기" ~en:"Eval";
                priority = 2;
                min_width = 8;
                max_width = Some 14;
                weight = 1;
                align = Table.Left;
              };
            ]
          in
          let rows =
            List.mapi
              (fun i (v : Wire_verification.harness_verdict_row) ->
                let tone =
                  match v.decision with
                  | Wire_verification.Harness_approve -> Theme.Status_ok
                  | Wire_verification.Harness_reject -> Theme.Status_critical
                in
                {
                  Table.id =
                    Printf.sprintf "%d:%s:%s" i v.task_id
                      (Agent_core_sha256.to_hex v.notes_hash);
                  cells =
                    [
                      ( "verdict"
                      , Table.Badge
                          {
                            glyph = None;
                            text = Wire_verification.harness_verdict_label v;
                            tone;
                          } );
                      ("task", Table.text_cell v.task_title);
                      ("agent", Table.text_cell ("@" ^ v.agent_name));
                      ( "eval"
                      , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                          v.evaluator_runtime );
                    ];
                })
              verdicts
          in
          ignore
            (Table.draw grid ~rect:l_inner ~theme ~caps:Ops_common.default_caps
               ~lang:model.lang ~col_gap:(Layout.table_col_gap bp)
               ~scroll:model.work.harness_scroll_offset
               ?selected:model.work.harness_selected_index
               ~focused:(Pane_focus.pane_focused model 0) ~columns rows)
      | Some hh, [] ->
          let empty_msg =
            match hh.recent_verdicts, hh.unreadable_verdicts_count with
            | _ :: _, _ ->
                Say.make ~ko:"표본에 필터와 일치하는 판정이 없습니다"
                  ~en:"No sample verdicts match the filter"
            | [], count when count > 0 ->
                Say.make
                  ~ko:(Printf.sprintf "읽을 수 있는 판정 없음 · 누락 %d건" count)
                  ~en:(Printf.sprintf "No readable verdicts · %d unreadable" count)
            | [], _ when Observed.is_stale model.work.harness_health ->
                Say.make ~ko:"이전 표본에 판정이 없습니다"
                  ~en:"No verdicts in the last sample"
            | [], _ ->
                Say.make ~ko:"최근 표본에 판정이 없습니다"
                  ~en:"No verdicts in the recent sample"
          in
          Ops_common.draw_observed_empty grid ~rect:l_inner ~theme
            ~lang:model.lang model.work.harness_health ~empty_msg
      | None, _ ->
          Ops_common.draw_observed_empty grid ~rect:l_inner ~theme
            ~lang:model.lang model.work.harness_read
            ~empty_msg:
              (Say.make ~ko:"아직 하네스 표본을 받지 못했습니다"
                 ~en:"No harness sample received yet")
    end;
    let right_spec : Card.spec =
      {
        (Card.default_spec
           ~title:
             (Ops_common.say model ~ko:"판정 상세 · 교정 지표"
                ~en:"Verdict Detail & Calibration"))
        with
        badge = (if Rect.is_empty left_rect then status_badge else None);
        hotkey =
          (if Model.is_zoomed_active model then
             Some
               (Ops_common.say model ~ko:"[y] 승인 · [n] 반려 · [z/Esc]"
                  ~en:"[y] Approve · [n] Reject · [z/Esc]")
           else if Pane_focus.detail_pane_focused ~detail_index:1 model then
             Some (Ops_common.say model ~ko:"[z] 확대" ~en:"[z] Zoom")
           else None);
        focused = Pane_focus.detail_pane_focused ~detail_index:1 model;
      }
    in
    let r_inner = Card.draw ~cache grid ~rect:right_rect ~theme right_spec in
    if not (Rect.is_empty r_inner) then begin
      let pad_x = Ops_common.pad_x_for ~model r_inner in
      let content = Card.pad_inner ~pad_x r_inner in
      if not (Rect.is_empty content) then begin
        let bg = Color.of_rgb theme.surface_1 in
        let lines =
          Work_detail_lines.harness_verdict_detail_lines ~width:content.w model
        in
        let max_s = Int.max 0 (List.length lines - Int.max 1 content.h) in
        let scroll =
          Int.min max_s (Int.max 0 model.work.detail_scroll_offset)
        in
        List.iteri
          (fun i (ln : Detail_text.styled_line) ->
            let py = content.y + i in
            if py < Rect.bottom content then
              let put st =
                ignore
                  (Ops_common.put_line ~clip:content grid ~x:content.x ~y:py
                     ~max_w:content.w ~style:st ln.text)
              in
              match ln.tone with
              | Detail_text.Line_section ->
                  Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:content
                    ~y:py ~theme
              | Detail_text.Line_accent ->
                  put (Typography.accent ~bg ~bold:true theme)
              | Detail_text.Line_ok ->
                  put (Typography.status ~bg ~bold:true theme Theme.Status_ok)
              | Detail_text.Line_warn ->
                  put
                    (Typography.status ~bg ~bold:true theme
                       Theme.Status_attention)
              | Detail_text.Line_error ->
                  put
                    (Typography.status ~bg ~bold:true theme
                       Theme.Status_critical)
              | Detail_text.Line_plain | Detail_text.Line_selected ->
                  put (Typography.primary ~bg theme))
          (List.drop scroll lines |> List.take content.h)
      end
    end
