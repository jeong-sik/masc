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
  | Running _ -> (Accent, Live_working)
  | Ended { ending = Passed; _ } -> (Good, Live_healthy)
  | Ended { ending = Failed _; _ } -> (Bad, Live_failing)
  | Ended { ending = Stopped _; _ } -> (Faint, Live_paused)
  | Ended { ending = No_verdict; _ } -> (Resting, Warning_triangle)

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
  | Ended { ending = Failed Ending_timed_out; _ } ->
      Say.make ~ko:"시간 초과" ~en:"Timed out"
  | Ended { ending = Failed Ending_box_failed; _ } ->
      Say.make ~ko:"샌드박스 실패" ~en:"Box failed"
  | Ended { ending = Failed Ending_command_unreached; _ } ->
      Say.make ~ko:"명령 미도달" ~en:"Command unreached"
  | Ended { ending = Failed Ending_run_raised; _ } ->
      Say.make ~ko:"실행 오류" ~en:"Run raised"
  | Ended { ending = Stopped Ending_stopped; _ } ->
      Say.make ~ko:"중단됨" ~en:"Stopped"
  | Ended { ending = Stopped Ending_cancelled_by_keeper; _ } ->
      Say.make ~ko:"Keeper 취소" ~en:"Cancelled (keeper)"
  | Ended { ending = Stopped Ending_cancelled_by_operator; _ } ->
      Say.make ~ko:"운영자 취소" ~en:"Cancelled (operator)"
  | Ended { ending = Stopped Ending_interrupted; _ } ->
      Say.make ~ko:"중단됨 (인터럽트)" ~en:"Interrupted"
  | Ended { ending = No_verdict; _ } ->
      Say.make ~ko:"판정 없음" ~en:"No verdict"

let patchbay_note (run : Wire_patchbay_runs.check_run) =
  let base =
    if String.equal run.task "" then run.keeper
    else run.keeper ^ " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ run.task
  in
  match run.status with
  | Running _ -> base
  | Ended { failed_steps; sentence; _ } -> (
      match sentence with
      | Some s -> base ^ " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ s
      | None -> (
          match failed_steps with
          | [] -> base
          | steps ->
              base ^ " " ^ Glyph.to_utf8 Glyph.Separator_dot ^ " "
              ^ String.concat ", " steps))

let patchbay_lines ~lang ~now_unix (groups : Wire_patchbay_runs.group_runs list) =
  let say = Say.resolve lang in
  let all_runs =
    List.concat_map
      (fun (g : Wire_patchbay_runs.group_runs) ->
        match g.check_runs with
        | Check_runs_listing { runs; _ } -> runs
        | Check_runs_unavailable _ -> [])
      groups
  in
  let check_width =
    column ~most:18
      (List.map (fun (r : Wire_patchbay_runs.check_run) -> r.check) all_runs)
  in
  let state_width =
    column ~most:18
      (List.map
         (fun (r : Wire_patchbay_runs.check_run) ->
           say (patchbay_status_say r.status))
         all_runs)
  in
  List.concat_map
    (fun (g : Wire_patchbay_runs.group_runs) ->
      match g.check_runs with
      | Check_runs_unavailable { reason } ->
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
      | Check_runs_listing { runs; unreadable_rows; end_verified } ->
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
                            ^ say
                                (Say.make ~ko:"끝 미검증" ~en:"tail unverified")));
                  ];
              ]
            else []
          in
          let run_lines =
            if runs = [] then
              [
                T.line
                  [
                    T.gap (margin + 1);
                    T.text Faint
                      (say (Say.make ~ko:"체크 실행 없음" ~en:"No check runs"));
                  ];
              ]
            else
              List.map
                (fun (run : Wire_patchbay_runs.check_run) ->
                  let ink, glyph = patchbay_mark run.status in
                  let state = say (patchbay_status_say run.status) in
                  T.line
                    ~right:
                      [
                        T.text Faint
                          (Domain_helpers.format_age ~now_unix run.started_at_unix);
                      ]
                    [
                      T.gap (margin + 1);
                      T.text ink (Glyph.to_utf8 glyph);
                      T.gap 1;
                      T.cell Bright (Int.max 6 check_width) run.check;
                      T.gap column_gap;
                      T.cell (words ink) (Int.max 6 state_width) state;
                      T.gap column_gap;
                      T.text Soft (patchbay_note run);
                    ])
                runs
          in
          (hdr :: integrity) @ run_lines)
    groups

let draw_patchbay_pane grid ~(rect : Rect.t) ~theme ~bg ~lang ~now_unix
    (rt : Runtime_state.t) =
  if not (Rect.is_empty rect) then begin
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
            (patchbay_lines ~lang ~now_unix groups)
      | (Value _ | Loading _ | Absent | Unreported | Failed _) as slot ->
          Domain_helpers.draw_observed_placeholder ~grid ~rect:list_rect ~theme
            ~lang ~filter_query:rt.filter_query
            ~empty_msg:
              (Say.make ~ko:"Patchbay 체크 실행이 없습니다"
                 ~en:"No Patchbay check runs")
            slot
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
      else if body.h >= 10 then
        match Layout.split_v ~gap:1 body [ Layout.Ratio 0.55; Layout.Flex 1 ] with
        | [ t; b ] -> (t, b)
        | _ -> (body, Rect.empty)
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
