open Masc_tui_core
open Masc_tui_protocol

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

let apply_patchbay_runs ~observed_at snapshot t =
  {
    t with
    Runtime_state.patchbay_runs =
      Observed.settle (Observed.answer ~observed_at snapshot)
        t.Runtime_state.patchbay_runs;
  }

let run_matches ~query ~group_name (run : Wire_patchbay_runs.check_run) =
  let sentence =
    match run.status with
    | Wire_patchbay_runs.Running _ -> []
    | Wire_patchbay_runs.Ended { sentence; failed_steps; _ } ->
        Option.to_list sentence @ failed_steps
  in
  Models_words.matches ~query
    ([ group_name; run.check; run.keeper; run.task; run.runner ] @ sentence)

let patchbay_groups t =
  let query = String.trim t.Runtime_state.filter_query in
  match Observed.to_option t.Runtime_state.patchbay_runs with
  | None -> []
  | Some { Wire_patchbay_runs.groups } ->
      if String.equal query "" then groups
      else
        List.filter_map
          (fun (g : Wire_patchbay_runs.group_runs) ->
            let group_hit = Models_words.matches ~query [ g.group_id; g.group_name ] in
            match g.check_runs with
            | Wire_patchbay_runs.Check_runs_unavailable { reason } ->
                if group_hit || Models_words.matches ~query [ reason ] then Some g
                else None
            | Wire_patchbay_runs.Check_runs_listing
                { runs; unreadable_rows; end_verified } ->
                if group_hit then Some g
                else
                  let filtered =
                    List.filter (run_matches ~query ~group_name:g.group_name) runs
                  in
                  if filtered = [] then None
                  else
                    Some
                      {
                        g with
                        check_runs =
                          Wire_patchbay_runs.Check_runs_listing
                            { runs = filtered; unreadable_rows; end_verified };
                      })
          groups
