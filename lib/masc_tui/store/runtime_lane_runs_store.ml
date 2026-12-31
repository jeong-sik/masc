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

type patchbay_group_entry =
  | Patchbay_group_full of Wire_patchbay_runs.group_runs
  | Patchbay_group_truncated of {
      group : Wire_patchbay_runs.group_runs;
      shown_runs : Wire_patchbay_runs.check_run list;
      omitted_runs : int;
    }

type patchbay_overflow = {
  hidden_groups : int;
  hidden_runs : int;
  hidden_failed : int;
  hidden_warnings : int;
  hidden_running : int;
}

type patchbay_window = {
  visible : patchbay_group_entry list;
  overflow : patchbay_overflow option;
}

let run_is_failed (run : Wire_patchbay_runs.check_run) =
  match run.status with
  | Wire_patchbay_runs.Ended { ending = Wire_patchbay_runs.Failed _; _ } -> true
  | Wire_patchbay_runs.Running _
  | Wire_patchbay_runs.Ended
      {
        ending =
          ( Wire_patchbay_runs.Passed
          | Wire_patchbay_runs.Stopped _
          | Wire_patchbay_runs.No_verdict _ );
        _;
      } ->
      false

let run_is_warning (run : Wire_patchbay_runs.check_run) =
  match run.status with
  | Wire_patchbay_runs.Ended { ending = Wire_patchbay_runs.No_verdict _; _ } ->
      true
  | Wire_patchbay_runs.Running _
  | Wire_patchbay_runs.Ended
      {
        ending =
          ( Wire_patchbay_runs.Passed
          | Wire_patchbay_runs.Failed _
          | Wire_patchbay_runs.Stopped _ );
        _;
      } ->
      false

let run_is_running (run : Wire_patchbay_runs.check_run) =
  match run.status with
  | Wire_patchbay_runs.Running _ -> true
  | Wire_patchbay_runs.Ended _ -> false

(* Lower rank sorts earlier: failures/unavailable -> warnings/unreadable ->
   running -> settled -> clean idle. *)
let group_priority (g : Wire_patchbay_runs.group_runs) =
  match g.check_runs with
  | Wire_patchbay_runs.Check_runs_unavailable _ -> 0
  | Wire_patchbay_runs.Check_runs_listing { runs; unreadable_rows; end_verified }
    ->
      if List.exists run_is_failed runs then 0
      else if
        unreadable_rows > 0 || (not end_verified)
        || List.exists run_is_warning runs
      then 1
      else if List.exists run_is_running runs then 2
      else if runs <> [] then 3
      else 4

let group_line_count (g : Wire_patchbay_runs.group_runs) =
  match g.check_runs with
  | Wire_patchbay_runs.Check_runs_unavailable _ -> 2
  | Wire_patchbay_runs.Check_runs_listing { runs; unreadable_rows; end_verified }
    -> (
      let has_warning = unreadable_rows > 0 || not end_verified in
      match runs with
      | [] -> if has_warning then 2 else 1
      | _ :: _ -> 1 + (if has_warning then 1 else 0) + List.length runs)

let run_counts runs =
  List.fold_left
    (fun (failed, warnings, running) run ->
      ( failed + (if run_is_failed run then 1 else 0)
      , warnings + (if run_is_warning run then 1 else 0)
      , running + (if run_is_running run then 1 else 0) ))
    (0, 0, 0) runs

let summarize_hidden ~omitted_runs hidden_groups =
  let f0, w0, r0 = run_counts omitted_runs in
  let hidden_failed, hidden_warnings, hidden_running =
    List.fold_left
      (fun (failed, warnings, running) (g : Wire_patchbay_runs.group_runs) ->
        match g.check_runs with
        | Wire_patchbay_runs.Check_runs_unavailable _ ->
            (failed + 1, warnings, running)
        | Wire_patchbay_runs.Check_runs_listing
            { runs; unreadable_rows; end_verified } ->
            let rf, rw, rr = run_counts runs in
            let extra_w =
              if unreadable_rows > 0 || not end_verified then 1 else 0
            in
            (failed + rf, warnings + rw + extra_w, running + rr))
      (f0, w0, r0) hidden_groups
  in
  {
    hidden_groups = List.length hidden_groups;
    hidden_runs = List.length omitted_runs;
    hidden_failed;
    hidden_warnings;
    hidden_running;
  }

let patchbay_window ~max_lines (groups : Wire_patchbay_runs.group_runs list) =
  match groups with
  | [] -> { visible = []; overflow = None }
  | _ :: _ ->
      if max_lines <= 0 then
        {
          visible = [];
          overflow = Some (summarize_hidden ~omitted_runs:[] groups);
        }
      else
        let total_lines =
          List.fold_left (fun acc g -> acc + group_line_count g) 0 groups
        in
        if total_lines <= max_lines then
          {
            visible = List.map (fun g -> Patchbay_group_full g) groups;
            overflow = None;
          }
        else if max_lines = 1 then
          {
            visible = [];
            overflow = Some (summarize_hidden ~omitted_runs:[] groups);
          }
        else
          let budget = max_lines - 1 in
          let rec take acc remaining = function
            | [] -> (List.rev acc, [], [])
            | (g :: tail) as rest ->
                let need = group_line_count g in
                if need <= remaining then
                  take (Patchbay_group_full g :: acc) (remaining - need) tail
                else if acc = [] then (
                  match g.check_runs with
                  | Wire_patchbay_runs.Check_runs_listing
                      { runs = _ :: _ as runs; unreadable_rows; end_verified } ->
                      let overhead =
                        1
                        + if unreadable_rows > 0 || not end_verified then 1 else 0
                      in
                      let can_show = remaining - overhead in
                      if can_show > 0 then
                        let shown_runs = List.take can_show runs in
                        let omitted = List.drop can_show runs in
                        ( [
                            Patchbay_group_truncated
                              {
                                group = g;
                                shown_runs;
                                omitted_runs = List.length omitted;
                              };
                          ]
                        , omitted
                        , tail )
                      else ([], [], rest)
                  | Wire_patchbay_runs.Check_runs_listing { runs = []; _ }
                  | Wire_patchbay_runs.Check_runs_unavailable _ ->
                      ([], [], rest))
                else (List.rev acc, [], rest)
          in
          let visible, omitted_runs, hidden_groups = take [] budget groups in
          {
            visible;
            overflow = Some (summarize_hidden ~omitted_runs hidden_groups);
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
      let matched =
        if String.equal query "" then groups
        else
          List.filter_map
            (fun (g : Wire_patchbay_runs.group_runs) ->
              let group_hit =
                Models_words.matches ~query [ g.group_id; g.group_name ]
              in
              match g.check_runs with
              | Wire_patchbay_runs.Check_runs_unavailable { reason } ->
                  if group_hit || Models_words.matches ~query [ reason ] then
                    Some g
                  else None
              | Wire_patchbay_runs.Check_runs_listing
                  { runs; unreadable_rows; end_verified } ->
                  if group_hit then Some g
                  else
                    let filtered =
                      List.filter
                        (run_matches ~query ~group_name:g.group_name)
                        runs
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
      in
      List.stable_sort
        (fun a b -> Int.compare (group_priority a) (group_priority b))
        matched
