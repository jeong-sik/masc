open Masc_tui_core
open Masc_tui_term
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
    let runs = Runtime_lane_runs_store.job_runs rt in
    match rt.exact_lane_runs with
    | Value _ when runs <> [] ->
        let chosen = Int.max 0 (Int.min (List.length runs - 1) rt.selected_index) in
        Paint.list grid ~rect:body ~theme ~bg
          ~is_focused:(Pane_focus.pane_focused model 0)
          ~near:(Some chosen) ~chosen:(Some chosen)
          (lines ~lang ~now_unix:model.freshness.last_wall_unix runs)
    | (Value _ | Loading _ | Absent | Unreported | Failed _) as slot ->
        Domain_helpers.draw_observed_placeholder ~grid ~rect:body ~theme ~lang
          ~filter_query:rt.filter_query
          ~empty_msg:(Say.make ~ko:"아직 한 일이 없습니다" ~en:"Nothing has run yet")
          slot
  end
