open Masc_tui_core
open Masc_tui_protocol

type t = Selected of string | No_match | Choose_submission | Refresh

type subject =
  | Request of { task_id : string; request_id : string }
  | Task of string

let of_request (v : Wire_verification.verification_request) =
  Request { task_id = v.task_id; request_id = v.request_id }

let of_task (task : Wire_tasks.task) =
  match task.status with
  | AwaitingVerification { verification_id; _ } ->
      Request { task_id = task.id; request_id = verification_id }
  | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> Task task.id

let matches (row : Wire_verification.harness_verdict_row) = function
  | Request { task_id; request_id } ->
      String.equal row.task_id task_id
      && Option.equal String.equal row.review_request_id (Some request_id)
  | Task id -> String.equal row.task_id id

let selected hash =
  if Wire_verification.is_valid_notes_hash hash then Selected hash else No_match

let indirect (health : Wire_verification.harness_health) subjects =
  (* A task can have an older submission outside the recent rows. Only a
     known request identifies the submission independently of the sample. *)
  let incomplete =
    health.unreadable_verdicts_count > 0
    || health.calibration.unreadable_record_count > 0
    || health.calibration.total_verdicts > List.length health.recent_verdicts
  in
  let hashes =
    List.filter_map
      (fun row ->
        if List.exists (matches row) subjects then Some row.notes_hash else None)
      health.recent_verdicts
    |> List.sort_uniq String.compare
  in
  match hashes with
  | [] -> No_match
  | [ hash ] ->
      (match subjects with
       | [ Request _ ] -> selected hash
       | [] -> No_match
       | [ Task _ ] | _ :: _ :: _ ->
           if incomplete then Choose_submission else selected hash)
  | _ :: _ :: _ -> Choose_submission

let resolve_loaded (model : Model.t) health =
  let work = model.work in
  let request selected =
    indirect health (Option.to_list (Option.map of_request selected))
  in
  let task selected =
    indirect health (Option.to_list (Option.map of_task selected))
  in
  let pipeline () =
    if Pane_layout.is_work_goal_zoomed model then
      match Work_store.selected_goal work with
      | None -> No_match
      | Some goal ->
          let goal_id = goal.id in
          if model.nav.pane_index = 1 then
            request (Work_store.selected_goal_dive_verification ~goal_id work)
          else task (Work_store.selected_goal_dive_task ~goal_id work)
    else if model.nav.pane_index = 1 && Pane_layout.work_pipeline_verifs_visible model then
      request (Work_store.selected_verification work)
    else
      match Work_store.selected_goal work with
      | None -> No_match
      | Some goal ->
          Work_store.goal_linked_tasks ~goal_id:goal.id work
          |> List.map of_task
          |> indirect health
  in
  match Model.active_inspector model with
  | Some (Nav.Verification_inspector id) ->
      Work_store.verifications_list work
      |> List.find_opt (fun (v : Wire_verification.verification_request) ->
             String.equal id v.request_id)
      |> request
  | Some (Nav.Tool_inspector _ | Nav.Skill_inspector _ | Nav.Exact_run_inspector _ | Nav.File_inspector _) ->
      No_match
  | None ->
      match model.nav.workspace, work.active_tab with
      | Nav.Work, Nav.Work_harness ->
          (match Work_store.selected_harness_verdict work with
           | None -> No_match
           | Some row -> selected row.notes_hash)
      | Nav.Work, Nav.Work_pipeline -> pipeline ()
      | Nav.Work, Nav.Work_tasks -> task (Work_store.selected_task work)
      | Nav.Work, (Nav.Work_schedules | Nav.Work_inbox | Nav.Work_candle_scorecard)
      | (Nav.Pulse | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra), _ -> No_match

let resolve (model : Model.t) =
  let snapshot = model.work.harness_health in
  match Observed.to_option snapshot with
  | Some health when not (Observed.is_stale snapshot) -> resolve_loaded model health
  | Some _ | None -> Refresh
