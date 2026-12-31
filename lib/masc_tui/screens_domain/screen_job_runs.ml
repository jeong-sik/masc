open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
open Wire_lane_runs
module Paint = Screen_models_paint
module T = Screen_models_text

(* A verdict, or a run another one replaced, is the job working. Only a run
   that broke needs a person. *)
let mark : lane_run_status -> T.ink * Glyph.t = function
  | Exact_output Exact_succeeded
  | Task_verification Task_review_approved
  | Goal_verification (Goal_review_reviewed | Goal_review_committed) ->
      (Good, Live_healthy)
  | Exact_output Exact_running
  | Task_verification (Task_review_running | Task_review_execution_pending)
  | Goal_verification Goal_review_running ->
      (Accent, Live_working)
  | Exact_output Exact_cancelled
  | Task_verification
      (Task_review_cancelled | Task_review_not_reviewed | Task_review_superseded)
  | Goal_verification
      (Goal_review_cancelled | Goal_review_superseded | Goal_review_deferred) ->
      (Faint, Live_paused)
  | Exact_output Exact_completion_durability_unknown
  | Task_verification
      ( Task_review_rejected | Task_review_infrastructure_unavailable
      | Task_review_execution_repair_required ) ->
      (Resting, Warning_triangle)
  | Exact_output (Exact_failed _ | Exact_completion_persistence_failed)
  | Task_verification (Task_review_commit_failed | Task_review_raised)
  | Goal_verification Goal_review_raised ->
      (Bad, Live_failing)

(* Only what needs a person is coloured in words too. *)
let words : T.ink -> T.ink = function
  | (Bad | Resting) as ink -> ink
  | Title | Bright | Plain | Soft | Faint | Accent | Good -> Plain

let margin = 1
let column_gap = 2
let widest_name = 24
let widest_status = 24

let column ~most texts =
  List.fold_left (fun w text -> Int.max w (Grapheme.display_width text)) 0 texts
  |> Int.min most

let lines ~lang ~now_unix runs =
  let say = Say.resolve lang in
  let names = List.map (fun run -> say (Job_runs.name run)) runs in
  let states = List.map (fun (run : exact_lane_run) -> say (Job_runs.status run.status)) runs in
  let name_width = column ~most:widest_name names in
  let state_width = column ~most:widest_status states in
  let line (run : exact_lane_run) name state =
    let ink, glyph = mark run.status in
    T.line
      ~right:[ T.text Faint (Domain_helpers.format_age ~now_unix run.started_at_unix) ]
      [
        T.gap margin;
        T.text ink (Glyph.to_utf8 glyph);
        T.gap 1;
        T.cell Bright name_width name;
        T.gap column_gap;
        T.cell (words ink) state_width state;
        T.gap column_gap;
        T.text Soft (Option.value ~default:"" (Job_runs.note run));
      ]
  in
  List.map2 (fun run (name, state) -> line run name state) runs (List.combine names states)

let patchbay_mark : Wire_patchbay_runs.run_status -> T.ink * Glyph.t = function
  | Running { stop_requested_by = None } -> (Accent, Live_working)
  | Running
      {
        stop_requested_by =
          Some
            ( Wire_patchbay_runs.Canceller_keeper
            | Wire_patchbay_runs.Canceller_operator );
      } ->
      (Resting, Live_working)
  | Ended { ending = Passed; _ } -> (Good, Live_healthy)
  | Ended { ending = Failed _; _ } -> (Bad, Live_failing)
  | Ended { ending = Stopped _; _ } -> (Faint, Live_paused)
  | Ended { ending = No_verdict _; _ } -> (Resting, Warning_triangle)

let patchbay_status_say : Wire_patchbay_runs.run_status -> Say.t = function
  | Running { stop_requested_by = None } ->
      Say.make ~ko:"실행 중" ~en:"Running"
  | Running { stop_requested_by = Some Canceller_keeper } ->
      Say.make ~ko:"중단 요청 (Keeper)" ~en:"Stopping (keeper)"
  | Running { stop_requested_by = Some Canceller_operator } ->
      Say.make ~ko:"중단 요청 (운영자)" ~en:"Stopping (operator)"
  | Ended { ending = Passed; _ } -> Say.make ~ko:"통과" ~en:"Passed"
  | Ended { ending = Failed Ending_failed; _ } ->
      Say.make ~ko:"실패" ~en:"Failed"
  | Ended { ending = Failed Ending_stopped; _ } ->
      Say.make ~ko:"멈춤" ~en:"Stopped"
  | Ended { ending = Failed Ending_timed_out; _ } ->
      Say.make ~ko:"시간 초과" ~en:"Timed out"
  | Ended { ending = Failed Ending_box_failed; _ } ->
      Say.make ~ko:"검사 상자 실패" ~en:"Box failed"
  | Ended { ending = Failed Ending_command_unreached; _ } ->
      Say.make ~ko:"명령 미도달" ~en:"Command unreached"
  | Ended { ending = Failed Ending_run_raised; _ } ->
      Say.make ~ko:"실행 오류" ~en:"Run raised"
  | Ended { ending = Stopped Ending_cancelled_by_keeper; _ } ->
      Say.make ~ko:"Keeper 취소" ~en:"Cancelled (keeper)"
  | Ended { ending = Stopped Ending_cancelled_by_operator; _ } ->
      Say.make ~ko:"운영자 취소" ~en:"Cancelled (operator)"
  | Ended { ending = No_verdict Ending_no_verdict; _ } ->
      Say.make ~ko:"판정 없음" ~en:"No verdict"
  | Ended { ending = No_verdict Ending_interrupted; _ } ->
      Say.make ~ko:"끝 미기록" ~en:"Interrupted"

let patchbay_note ~lang (run : Wire_patchbay_runs.check_run) =
  let say = Say.resolve lang in
  let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
  let who =
    if String.equal run.task "" then [ run.keeper ]
    else [ run.keeper; run.task ]
  in
  let parts =
    match run.status with
    | Running _ -> who
    | Ended { failed_steps; progress; sentence; _ } ->
        let steps_part =
          match failed_steps with
          | [] -> []
          | steps -> [ String.concat ", " steps ]
        in
        let progress_part =
          match progress with
          | None | Some Progress_first -> []
          | Some Progress_shrunk ->
              [ say (Say.make ~ko:"실패 줄어듦" ~en:"fewer failures") ]
          | Some Progress_not_shrinking ->
              [ say (Say.make ~ko:"실패 줄지 않음" ~en:"not shrinking") ]
          | Some Progress_unread ->
              [ say (Say.make ~ko:"진척 모름" ~en:"progress unread") ]
        in
        let sentence_part = Option.to_list sentence in
        steps_part @ progress_part @ sentence_part @ who
  in
  String.concat sep parts

let overflow_ink_glyph
    (ov : Runtime_lane_runs_store.patchbay_overflow) : T.ink * Glyph.t =
  if ov.hidden_failed > 0 then (Bad, Warning_triangle)
  else if ov.hidden_warnings > 0 then (Resting, Warning_triangle)
  else if ov.hidden_running > 0 then (Accent, Live_working)
  else (Faint, Ellipsis)

let overflow_detail_parts ~lang
    (ov : Runtime_lane_runs_store.patchbay_overflow) =
  let say = Say.resolve lang in
  let add_if cond text acc = if cond then text :: acc else acc in
  []
  |> add_if (ov.hidden_running > 0)
       (Printf.sprintf "%s %d"
          (say (Say.make ~ko:"실행 중" ~en:"running"))
          ov.hidden_running)
  |> add_if (ov.hidden_warnings > 0)
       (Printf.sprintf "%s %d"
          (say (Say.make ~ko:"경고" ~en:"warning"))
          ov.hidden_warnings)
  |> add_if (ov.hidden_failed > 0)
       (Printf.sprintf "%s %d"
          (say (Say.make ~ko:"실패/오류" ~en:"failed"))
          ov.hidden_failed)

let patchbay_overflow_line ~lang
    (ov : Runtime_lane_runs_store.patchbay_overflow) =
  let say = Say.resolve lang in
  let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
  let ink, glyph = overflow_ink_glyph ov in
  let head_parts =
    (if ov.hidden_runs > 0 then
       [
         Printf.sprintf "+%d%s" ov.hidden_runs
           (say (Say.make ~ko:"개 실행" ~en:" runs"));
       ]
     else [])
    @
    if ov.hidden_groups > 0 then
      [
        Printf.sprintf "+%d%s" ov.hidden_groups
          (say (Say.make ~ko:"개 그룹" ~en:" groups"));
      ]
    else []
  in
  let more_label =
    String.concat sep head_parts ^ " "
    ^ say (Say.make ~ko:"더 있음" ~en:"more")
  in
  let detail_parts = overflow_detail_parts ~lang ov in
  let text =
    match detail_parts with
    | [] -> more_label
    | parts -> more_label ^ sep ^ String.concat sep parts
  in
  T.line
    [
      T.gap margin;
      T.text ink (Glyph.to_utf8 glyph);
      T.gap 1;
      T.text ink text;
    ]

let patchbay_lines ~lang ~now_unix ~max_lines
    (groups : Wire_patchbay_runs.group_runs list) =
  let say = Say.resolve lang in
  let win = Runtime_lane_runs_store.patchbay_window ~max_lines groups in
  let visible_runs =
    List.concat_map
      (function
        | Runtime_lane_runs_store.Patchbay_group_full g -> (
            match g.check_runs with
            | Check_runs_listing { runs; _ } -> runs
            | Check_runs_unavailable _ -> [])
        | Runtime_lane_runs_store.Patchbay_group_truncated { shown_runs; _ } ->
            shown_runs)
      win.visible
  in
  let check_width =
    column ~most:18
      (List.map (fun (r : Wire_patchbay_runs.check_run) -> r.check) visible_runs)
  in
  let state_width =
    column ~most:18
      (List.map
         (fun (r : Wire_patchbay_runs.check_run) ->
           say (patchbay_status_say r.status))
         visible_runs)
  in
  let render_run (run : Wire_patchbay_runs.check_run) =
    let ink, glyph = patchbay_mark run.status in
    let state = say (patchbay_status_say run.status) in
    T.line
      ~right:
        [
          T.text Faint (Domain_helpers.format_age ~now_unix run.started_at_unix);
        ]
      [
        T.gap (margin + 1);
        T.text ink (Glyph.to_utf8 glyph);
        T.gap 1;
        T.cell Bright (Int.max 6 check_width) run.check;
        T.gap column_gap;
        T.cell (words ink) (Int.max 6 state_width) state;
        T.gap column_gap;
        T.text Soft (patchbay_note ~lang run);
      ]
  in
  let render_integrity ~unreadable_rows ~end_verified =
    if unreadable_rows > 0 || not end_verified then
      [
        T.line
          [
            T.gap (margin + 1);
            T.text Resting (Glyph.to_utf8 Glyph.Warning_triangle);
            T.gap 1;
            T.text Resting
              (Printf.sprintf "%s %d%s"
                 (say (Say.make ~ko:"읽지 못한 줄" ~en:"Unreadable rows"))
                 unreadable_rows
                 (if end_verified then ""
                  else
                    " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
                    ^ say (Say.make ~ko:"끝 미검증" ~en:"tail unverified")));
          ];
      ]
    else []
  in
  let render_unavailable (g : Wire_patchbay_runs.group_runs) reason =
    [
      T.line [ T.gap margin; T.text Title g.group_name ];
      T.line
        [
          T.gap (margin + 1);
          T.text Resting (Glyph.to_utf8 Glyph.Warning_triangle);
          T.gap 1;
          T.text Resting reason;
        ];
    ]
  in
  let body_lines =
    List.concat_map
      (function
        | Runtime_lane_runs_store.Patchbay_group_full g -> (
            match g.check_runs with
            | Check_runs_unavailable { reason } -> render_unavailable g reason
            | Check_runs_listing { runs; unreadable_rows; end_verified } ->
                let has_integrity = unreadable_rows > 0 || not end_verified in
                if runs = [] && not has_integrity then
                  [
                    T.line
                      [
                        T.gap margin;
                        T.text Title g.group_name;
                        T.gap 1;
                        T.text Faint "(0)";
                        T.gap 1;
                        T.text Faint (Glyph.to_utf8 Glyph.Separator_dot);
                        T.gap 1;
                        T.text Faint
                          (say (Say.make ~ko:"체크 실행 없음" ~en:"No check runs"));
                      ];
                  ]
                else
                  let count_str = Printf.sprintf "(%d)" (List.length runs) in
                  let hdr =
                    T.line
                      [
                        T.gap margin;
                        T.text Title g.group_name;
                        T.gap 1;
                        T.text Faint count_str;
                      ]
                  in
                  let integrity =
                    render_integrity ~unreadable_rows ~end_verified
                  in
                  let run_lines = List.map render_run runs in
                  (hdr :: integrity) @ run_lines)
        | Runtime_lane_runs_store.Patchbay_group_truncated
            { group = g; shown_runs; omitted_runs } -> (
            match g.check_runs with
            | Check_runs_unavailable { reason } -> render_unavailable g reason
            | Check_runs_listing { unreadable_rows; end_verified; _ } ->
                let total = List.length shown_runs + omitted_runs in
                let count_str =
                  Printf.sprintf "(%d/%d)" (List.length shown_runs) total
                in
                let hdr =
                  T.line
                    [
                      T.gap margin;
                      T.text Title g.group_name;
                      T.gap 1;
                      T.text Faint count_str;
                    ]
                in
                let integrity =
                  render_integrity ~unreadable_rows ~end_verified
                in
                let run_lines = List.map render_run shown_runs in
                (hdr :: integrity) @ run_lines))
      win.visible
  in
  match win.overflow with
  | None -> body_lines
  | Some ov -> body_lines @ [ patchbay_overflow_line ~lang ov ]

let draw_patchbay_compact_bar grid ~(rect : Rect.t) ~theme ~bg ~lang
    (rt : Runtime_state.t) =
  let say = Say.resolve lang in
  let sep = " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " in
  let title =
    say (Say.make ~ko:"Patchbay 체크" ~en:"Patchbay checks")
  in
  let groups = Runtime_lane_runs_store.patchbay_groups rt in
  let line =
    match rt.patchbay_runs with
    | Value _ when groups <> [] -> (
        match
          (Runtime_lane_runs_store.patchbay_window ~max_lines:0 groups).overflow
        with
        | Some ov ->
            let ink, glyph = overflow_ink_glyph ov in
            let details = overflow_detail_parts ~lang ov in
            let summary =
              Printf.sprintf "%s (%d)%s" title (List.length groups)
                (match details with
                | [] -> ""
                | parts -> sep ^ String.concat sep parts)
            in
            T.line
              [
                T.gap margin;
                T.text ink (Glyph.to_utf8 glyph);
                T.gap 1;
                T.text ink summary;
              ]
        | None ->
            T.line [ T.gap margin; T.text Faint title ])
    | Value _ ->
        T.line
          [
            T.gap margin;
            T.text Faint
              (title ^ sep ^ say (Say.make ~ko:"체크 없음" ~en:"none"));
          ]
    | Loading _ ->
        T.line
          [
            T.gap margin;
            T.text Faint
              (title ^ sep ^ say (Say.make ~ko:"불러오는 중…" ~en:"loading…"));
          ]
    | Failed _ ->
        T.line
          [
            T.gap margin;
            T.text Bad (Glyph.to_utf8 Glyph.Warning_triangle);
            T.gap 1;
            T.text Bad
              (title ^ sep ^ say (Say.make ~ko:"조회 실패" ~en:"fetch failed"));
          ]
    | Absent | Unreported ->
        T.line
          [
            T.gap margin;
            T.text Faint
              (title ^ sep ^ Glyph.to_utf8 Glyph.Missing_absent);
          ]
  in
  Paint.lines grid ~rect ~theme ~bg [ line ]

let draw_patchbay_pane grid ~(rect : Rect.t) ~theme ~bg ~lang ~now_unix
    (rt : Runtime_state.t) =
  if not (Rect.is_empty rect) then begin
    if rect.h < 3 then
      draw_patchbay_compact_bar grid ~rect ~theme ~bg ~lang rt
    else begin
      Paint.lines grid ~rect ~theme ~bg
        [
          T.line
            [
              T.gap margin;
              T.text Title
                (Say.resolve lang
                   (Say.make ~ko:"Patchbay 그룹 체크" ~en:"Patchbay group checks"));
            ];
        ];
      let list_rect = Rect.inset ~top:2 rect in
      if not (Rect.is_empty list_rect) then
        let groups = Runtime_lane_runs_store.patchbay_groups rt in
        match rt.patchbay_runs with
        | Value _ when groups <> [] ->
            Paint.lines grid ~rect:list_rect ~theme ~bg
              (patchbay_lines ~lang ~now_unix ~max_lines:list_rect.h groups)
        | (Value _ | Loading _ | Absent | Unreported | Failed _) as slot ->
            Domain_helpers.draw_observed_placeholder ~grid ~rect:list_rect ~theme
              ~lang ~filter_query:rt.filter_query
              ~empty_msg:
                (Say.make ~ko:"Patchbay 체크 실행이 없습니다"
                   ~en:"No Patchbay check runs")
              slot
    end
  end

let draw grid ~(rect : Rect.t) (model : Model.t) =
  if not (Rect.is_empty rect) then begin
    let theme = Theme.of_preset model.theme_preset and lang = model.lang in
    let bg = theme.surface_0 in
    Paint.fill grid rect ~theme ~bg;
    Paint.lines grid ~rect ~theme ~bg
      [
        T.line
          [
            T.gap margin;
            T.text Faint
              (Say.resolve lang
                 (Say.make ~ko:"MASC가 뒤에서 한 일입니다. 최근 것이 위에 있습니다."
                    ~en:"What MASC did behind the scenes, the latest first."));
          ];
      ];
    let body = Rect.inset ~top:2 rect in
    let rt = model.runtime in
    let is_hsplit = body.w >= 96 in
    let exact_rect, patchbay_rect =
      if is_hsplit then
        match Layout.split_h ~gap:3 body [ Layout.Ratio 0.52; Layout.Flex 1 ] with
        | [ l; r ] -> (l, r)
        | _ -> (body, Rect.empty)
      else if body.h >= 8 then
        match Layout.split_v ~gap:1 body [ Layout.Ratio 0.50; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (body, Rect.empty)
      else if body.h >= 3 then
        ( { body with h = body.h - 1 }
        , Rect.make ~x:body.x ~y:(Rect.bottom body - 1) ~w:body.w ~h:1 )
      else (body, Rect.empty)
    in
    if is_hsplit && not (Rect.is_empty patchbay_rect) && patchbay_rect.x >= 2 then
      Card.draw_v_hairline ~bg:(Color.of_rgb bg) grid ~x:(patchbay_rect.x - 2)
        ~y:body.y ~h:body.h ~theme;
    let runs = Runtime_lane_runs_store.job_runs rt in
    (match rt.exact_lane_runs with
    | Value _ when runs <> [] ->
        let chosen = Int.max 0 (Int.min (List.length runs - 1) rt.selected_index) in
        Paint.list grid ~rect:exact_rect ~theme ~bg
          ~is_focused:(Pane_focus.pane_focused model 0)
          ~near:(Some chosen) ~chosen:(Some chosen)
          (lines ~lang ~now_unix:model.freshness.last_wall_unix runs)
    | (Value _ | Loading _ | Absent | Unreported | Failed _) as slot ->
        Domain_helpers.draw_observed_placeholder ~grid ~rect:exact_rect ~theme
          ~lang ~filter_query:rt.filter_query
          ~empty_msg:(Say.make ~ko:"아직 한 일이 없습니다" ~en:"Nothing has run yet")
          slot);
    draw_patchbay_pane grid ~rect:patchbay_rect ~theme ~bg ~lang
      ~now_unix:model.freshness.last_wall_unix rt
  end
