open Masc_tui_core

let apply_exact_lane_runs ~observed_at runs t =
  {
    t with
    Runtime_state.exact_lane_runs =
      Observed.settle (Observed.answer ~observed_at runs) t.Runtime_state.exact_lane_runs;
  }

let job_runs t =
  Job_runs.matching ~query:t.Runtime_state.filter_query
    (Option.value ~default:[] (Observed.to_option t.Runtime_state.exact_lane_runs))

let selected_job_run t =
  let runs = job_runs t in
  List.nth_opt runs (Text_util.clamp_index (List.length runs) t.Runtime_state.selected_index)

let apply_exact_run_detail ~observed_at ~run_id detail t =
  {
    t with
    Runtime_state.exact_run_detail =
      Observed.settle (Observed.answer ~observed_at (run_id, detail)) t.Runtime_state.exact_run_detail;
  }

let exact_run_detail_for ~run_id t =
  match Observed.to_option t.Runtime_state.exact_run_detail with
  | Some (id, d) when String.equal id run_id -> Some d
  | Some _ | None -> None
