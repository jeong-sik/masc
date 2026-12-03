(** On-demand operator report. Read the current contract and its confirmation
    together, then release the Goal lock before streaming any dated cost files. *)

let ( let* ) = Result.bind

type receipt = {
  goal : Goal_store.goal;
  verdict : Goal_verification.verdict;
  confirmation : Goal_verification.confirmation;
}

let confirmed_receipt config ~goal_id =
  let* goal = match Goal_store.load_source config with
    | Unavailable problem -> Error (Goal_store.unavailable_to_string problem)
    | Uninitialized -> Error ("Goal does not exist: " ^ goal_id)
    | Available state ->
      let same_key (g : Goal_store.goal) =
        String.equal (Workspace_goal_index.normalize_link_id g.id) goal_id in
      (match List.filter same_key state.goals with
       | [g] when String.equal g.id goal_id -> Ok g
       | [] -> Error ("Goal does not exist: " ^ goal_id)
       | [_] | _ :: _ :: _ -> Error ("Ambiguous Goal identity: " ^ goal_id))
  in
  if goal.phase <> Goal_phase.Completed then Error "Goal has not reached the completed phase"
  else
    let* proof = Goal_verification.get_record_authoritative config ~goal_id in
    match proof with
    | None -> Error "Completed Goal has no proof record"
    | Some record ->
      match record.completion with
      | Human_confirmed (verdict, confirmation) ->
        if verdict.outcome = Goal_verification.Proven &&
           Goal_verification.relation_for_goal ~goal record = Goal_verification.Current
        then Ok { goal; verdict; confirmation }
        else Error "Completed Goal has no current, human-confirmed proof"
      | Completion_idle | Proof_pending _ | Proof_proven _ | Proof_refuted _ ->
        Error "Completed Goal has no human confirmation"

let snapshot config ~goal_id =
  let* () = Result.map_error Goal_store.goal_id_error_to_string
      (Goal_store.validate_goal_id goal_id) in
  match Goal_store.with_existing_goals config ~goal_ids:[goal_id] (fun () ->
    let* receipt = confirmed_receipt config ~goal_id in
    Ok (receipt, Workspace_goal_index.task_membership_for_goal_r config ~goal_id))
  with
  | Ok result -> result
  | Error (Goal_missing id) -> Error ("Goal does not exist: " ^ id)
  | Error (Goal_source_unavailable problem) -> Error (Goal_store.unavailable_to_string problem)
  | Error (Goal_lock_failed error) -> Error (Masc_domain.masc_error_to_string error)

let unavailable message =
  `Assoc ["status", `String "unavailable"; "reason", `String message]

let task_usage ~base_path bounds = function
  | Error detail -> unavailable detail
  | Ok (exclusive, shared) ->
    let observation = match exclusive, bounds with
      | [], _ -> ["status", `String "no_exclusive_task_ids"]
      | _ :: _, Error detail -> ["status", `String "unavailable"; "reason", `String detail]
      | _ :: _, Ok (since, until) ->
        let task_ids = Masc_cost_goal_usage.Task_ids.of_list exclusive in
        (match Masc_cost_goal_usage.read ~base_path ~since ~until ~task_ids with
         | Error detail -> ["status", `String "unavailable"; "reason", `String detail]
         | Ok totals -> ["status", `String "read";
                         "settled_inferences", Masc_cost_goal_usage.to_json totals])
    in
    `Assoc (["scope", `String "automatic_settlements_recorded_in_retained_window";
             "exclusive_task_ids", `Int (List.length exclusive);
             "shared_task_ids_excluded", `Int (List.length shared)] @ observation)

let print ~goal_id ~json =
  let config = Workspace_utils.default_config (Config_dir_resolver.base_path_or_cwd ()) in
  let* receipt, links = snapshot config ~goal_id in
  let times = Goal_verification.confirmed_intervals ~goal:receipt.goal receipt.verdict receipt.confirmation in
  let bounds = Option.to_result
      ~none:"Missing, invalid or out-of-order Goal creation, verdict or confirmation time"
      times.confirmation_window in
  let seconds = function Some n -> `Float n | None -> `Null in
  let elapsed = match bounds with
    | Ok (since, until) -> `Float (until -. since) | Error _ -> `Null in
  let report = `Assoc [
    "goal_id", `String goal_id;
    "criterion_revision", `String receipt.goal.criterion_revision;
    "verification_request_id", `String receipt.verdict.request_id;
    "verification_run_id", `String receipt.verdict.verification_run_id;
    "created_at", `String receipt.goal.created_at;
    "proven_at", `String receipt.verdict.recorded_at;
    "confirmed_at", `String receipt.confirmation.confirmed_at;
    "creation_to_proof_seconds", seconds times.creation_to_proof_seconds;
    "proof_to_confirmation_seconds", seconds times.proof_to_confirmation_seconds;
    "creation_to_confirmation_seconds", elapsed;
    "timing_error", (match bounds with Ok _ -> `Null | Error detail -> `String detail);
    "current_linked_task_usage", task_usage ~base_path:config.base_path bounds links;
  ] in
  print_endline (if json then Yojson.Safe.to_string report else Yojson.Safe.pretty_to_string report);
  Ok ()
