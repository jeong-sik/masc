(* See candle_payout.mli. *)

type waiting =
  { goal_id : string
  ; request_id : string
  ; verification_run_id : string
  ; passed_at : Candle_time.t
  ; confirmed_at : Candle_time.t
  }

type state =
  | No_obligation
  | Waiting of waiting
  | Failed of waiting
  | Settled

type pass =
  { goal_created_at : Candle_time.t
  ; goal : Candle_appraisal.goal
  ; due_date : string option
  ; linked_task_ids : string list
  }

type candidates =
  { candidate_task_ids : string list
  ; candidate_keepers : string list
  ; candidate_task_keepers : (string * string option) list
  }

type boundary = Goal_created | Human_confirmed

type window_issue =
  | Same_second of { task_id : string; boundary : boundary; completed_at : Candle_time.t }
  | Task_missing of { task_id : string }
  | Task_unobserved of { task_id : string }
  | Unfenced_nonterminal of { task_id : string }
  | Reversed_window of { goal_created_at : Candle_time.t; confirmed_at : Candle_time.t }

type held_window =
  { passed_at : Candle_time.t
  ; confirmed_at : Candle_time.t
  ; tasks : (string * Candle_event.task_lookup) list
  ; task_keepers : (string * Candle_event.keeper_observation) list
  }

let is_settled ~goal_id events =
  List.exists
    (fun (event : Candle_event.t) ->
       match event.body with
       | Candle_event.Unattributed unattributed -> String.equal unattributed.goal_id goal_id
       | Candle_event.Paid p -> String.equal p.identity.goal_id goal_id
       | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> false
       | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
       | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _ ->
         false)
    events
;;

let last_owed ~goal_id events =
  List.fold_left
    (fun last (event : Candle_event.t) ->
       match event.body with
       | Candle_event.Payout_owed owed when String.equal owed.goal_id goal_id ->
         Some
           { goal_id
           ; request_id = owed.request_id
           ; verification_run_id = owed.verification_run_id
           ; passed_at = owed.passed_at
           ; confirmed_at = owed.confirmed_at
           }
       | Candle_event.Payout_owed _
       | Candle_event.Snapshot _
       | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
       | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
       | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> last)
    None
    events
;;

let failed_run ~goal_id ~request_id ~verification_run_id events =
  List.exists (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Payout_failed f -> f.goal_id = goal_id && f.request_id = request_id
        && f.verification_run_id = verification_run_id
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
    | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> false) events

let state ~goal_id events =
  if is_settled ~goal_id events
  then Settled
  else (
    match last_owed ~goal_id events with
    | Some owed when failed_run ~goal_id ~request_id:owed.request_id ~verification_run_id:owed.verification_run_id events -> Failed owed
    | Some owed -> Waiting owed
    | None -> No_obligation)
;;

(* The pass a Snapshot fixed for this Goal, request and verifier run. A time
   is evidence about a run, not its identity: distinct runs can share a second. *)
let find_pass ~goal_id ~request_id ~verification_run_id ~passed_at events =
  List.find_map
    (fun (event : Candle_event.t) ->
       match event.body with
       | Candle_event.Snapshot snapshot
         when String.equal snapshot.goal_id goal_id
              && String.equal snapshot.request_id request_id
              && String.equal snapshot.verification_run_id verification_run_id
              && String.equal (Candle_time.to_rfc3339 snapshot.passed_at) passed_at ->
         Some
           ( snapshot.passed_at
           , { goal_created_at = snapshot.goal_created_at
             ; goal = {Candle_appraisal.title = snapshot.title; measure = snapshot.measure; procedure = snapshot.procedure}
             ; due_date = snapshot.due_date
             ; linked_task_ids = snapshot.linked_task_ids
             } )
       | Candle_event.Snapshot _
       | Candle_event.Payout_owed _
       | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
       | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
       | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None)
    events
;;

let owed_pass ~goal_id ~request_id ~verification_run_id ~passed_at events =
  match state ~goal_id events with
  | Waiting _ | Settled -> None
  | (No_obligation | Failed _) when failed_run ~goal_id ~request_id ~verification_run_id events -> None
  | No_obligation | Failed _ ->
    Option.map fst (find_pass ~goal_id ~request_id ~verification_run_id ~passed_at events)
;;

let pass_of (waiting : waiting) events =
  Option.map
    snd
    (find_pass
       ~goal_id:waiting.goal_id
       ~request_id:waiting.request_id
       ~verification_run_id:waiting.verification_run_id
       ~passed_at:(Candle_time.to_rfc3339 waiting.passed_at)
       events)
;;

(* A verifier can write a Snapshot before its proof is durably saved and retry
   within the same second. The same identity can then have different linked
   Tasks or Goal facts. Older settled history still replays against its recorded
   first Snapshot, but a new decision must not choose between conflicting facts. *)
type pass_observation = Missing_snapshot | Conflicting_snapshots | Matching_snapshot of pass

let observe_current_pass (waiting : waiting) events =
  let passes = List.filter_map (fun (event : Candle_event.t) ->
    match event.body with
    | Candle_event.Snapshot snapshot
      when snapshot.goal_id = waiting.goal_id
           && snapshot.request_id = waiting.request_id
           && snapshot.verification_run_id = waiting.verification_run_id
           && Candle_time.equal snapshot.passed_at waiting.passed_at ->
      Some {goal_created_at = snapshot.goal_created_at;
            goal = {Candle_appraisal.title = snapshot.title; measure = snapshot.measure;
                    procedure = snapshot.procedure};
            due_date = snapshot.due_date; linked_task_ids = snapshot.linked_task_ids}
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _
    | Candle_event.Candidates_fenced _ | Candle_event.Candidate_window_held _
    | Candle_event.Candidate_window_released _
    | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _
    | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _
    | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None) events in
  match passes with
  | [] -> Missing_snapshot
  | pass :: rest when List.for_all ((=) pass) rest -> Matching_snapshot pass
  | _ :: _ -> Conflicting_snapshots
;;

let current_pass_of waiting events =
  match observe_current_pass waiting events with
  | Missing_snapshot -> Error "no Snapshot names the confirmed verifier run and pass time"
  | Conflicting_snapshots -> Error "conflicting Snapshots name the same confirmed verifier run and pass time"
  | Matching_snapshot pass -> Ok pass
;;

let candidates_of (waiting : waiting) events =
  List.find_map
    (fun (event : Candle_event.t) ->
       match event.body with
       | (Candle_event.Candidates c | Candle_event.Candidates_fenced c)
         when String.equal c.goal_id waiting.goal_id
              && String.equal c.request_id waiting.request_id
              && String.equal c.verification_run_id waiting.verification_run_id ->
         Some
           { candidate_task_ids = c.candidate_task_ids; candidate_keepers = c.candidate_keepers;
             candidate_task_keepers = c.candidate_task_keepers }
       | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
       | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
       | Candle_event.Snapshot _
       | Candle_event.Payout_owed _
       | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None)
    events
;;

type observation_provenance = Unfenced | Backlog_fenced

let candidate_observations_of (waiting : waiting) events =
  List.find_map (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Candidates c
      when String.equal c.goal_id waiting.goal_id
           && String.equal c.request_id waiting.request_id
           && String.equal c.verification_run_id waiting.verification_run_id -> Some (c.tasks, Unfenced)
    | Candle_event.Candidates_fenced c
      when String.equal c.goal_id waiting.goal_id
           && String.equal c.request_id waiting.request_id
           && String.equal c.verification_run_id waiting.verification_run_id -> Some (c.tasks, Backlog_fenced)
    | Candle_event.Candidates _ | Candle_event.Candidates_fenced _ | Candle_event.Candidate_window_held _
    | Candle_event.Candidate_window_released _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Unattributed _
    | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _
    | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _
    | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None) events
;;

(* A release row closes this payout's held window. The hold row
   itself stays in the ledger; only the blocking fact is closed. *)
let released_of (waiting : waiting) events =
  List.exists (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Candidate_window_released released ->
      String.equal released.goal_id waiting.goal_id
      && String.equal released.request_id waiting.request_id
      && String.equal released.verification_run_id waiting.verification_run_id
    | Candle_event.Candidate_window_held _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Unattributed _
    | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _
    | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _
    | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> false) events

let held_window_of (waiting : waiting) events =
  if released_of waiting events then None
  else List.find_map (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Candidate_window_held held
      when String.equal held.goal_id waiting.goal_id
           && String.equal held.request_id waiting.request_id
           && String.equal held.verification_run_id waiting.verification_run_id ->
      Some { passed_at=held.passed_at; confirmed_at=held.confirmed_at;
             tasks = held.tasks; task_keepers = held.task_keepers }
    | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
    | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Unattributed _
    | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _
    | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _
    | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None) events
;;

let window_issues ~goal_created_at ~confirmed_at tasks =
  let reversed =
    if tasks <> [] && Candle_time.compare goal_created_at confirmed_at > 0
    then [Reversed_window {goal_created_at; confirmed_at}] else [] in
  let completed_issues task_id completed_at =
    let creation = Candle_time.compare completed_at goal_created_at in
    let confirmation = Candle_time.compare completed_at confirmed_at in
    (if creation = 0 && confirmation <= 0
     then [Same_second {task_id; boundary=Goal_created; completed_at}] else [])
    @ (if confirmation = 0 && creation >= 0
       then [Same_second {task_id; boundary=Human_confirmed; completed_at}] else []) in
  reversed @ List.concat_map (fun (task_id, lookup) -> match lookup with
    | Candle_event.Deleted -> [Task_missing {task_id}]
    | Candle_event.Unobserved -> [Task_unobserved {task_id}]
    | Candle_event.Found {status = Candle_event.Done {completed_at}; _} ->
      completed_issues task_id completed_at
    | Candle_event.Found_uncertain observations ->
      Task_unobserved {task_id} :: List.concat_map (fun (row : Candle_event.task_fragment) ->
        match row.status with
        | Candle_event.Observed_status (Candle_event.Done {completed_at}) -> completed_issues task_id completed_at
        | Candle_event.Observed_status (Todo | Claimed | In_progress | Awaiting_verification | Cancelled)
        | Candle_event.Unreadable_status -> []) observations
    | Candle_event.Found {status = (Candle_event.Todo | Claimed | In_progress
        | Awaiting_verification | Cancelled); _} -> []) tasks
;;

let unfenced_nonterminal_issues ~provenance tasks =
  match provenance with
    | Backlog_fenced -> []
    | Unfenced -> List.filter_map (fun (task_id, lookup) -> match lookup with
        | Candle_event.Found {status=(Candle_event.Todo | Claimed | In_progress | Awaiting_verification);_} ->
          Some (Unfenced_nonterminal {task_id})
        | Candle_event.Found {status=(Candle_event.Done _ | Cancelled);_}
        | Candle_event.Found_uncertain _
        | Candle_event.Deleted | Candle_event.Unobserved -> None) tasks
;;

let snapshot_independent_issues ~provenance tasks =
  let unavailable = List.filter_map (fun (task_id, lookup) -> match lookup with
    | Candle_event.Deleted -> Some (Task_missing {task_id})
    | Candle_event.Unobserved | Candle_event.Found_uncertain _ -> Some (Task_unobserved {task_id})
    | Candle_event.Found _ -> None) tasks in
  unavailable @ unfenced_nonterminal_issues ~provenance tasks
;;

let observation_issues ~provenance ~goal_created_at ~confirmed_at tasks =
  window_issues ~goal_created_at ~confirmed_at tasks @ unfenced_nonterminal_issues ~provenance tasks
;;

let window_issue_to_string = function
  | Task_missing {task_id} ->
    Printf.sprintf "task %s original status is unavailable" task_id
  | Task_unobserved {task_id} ->
    Printf.sprintf "task %s could not be observed from its source" task_id
  | Unfenced_nonterminal {task_id} ->
    Printf.sprintf "task %s was recorded before Task completion ordering was fenced" task_id
  | Reversed_window {goal_created_at; confirmed_at} ->
    Printf.sprintf "human confirmation %s precedes Goal creation %s in the recorded clock"
      (Candle_time.to_rfc3339 confirmed_at) (Candle_time.to_rfc3339 goal_created_at)
  | Same_second {task_id; boundary; completed_at} ->
    let boundary = match boundary with Goal_created -> "Goal creation" | Human_confirmed -> "human confirmation" in
    Printf.sprintf "task %s completed in the same recorded second as %s (%s)"
      task_id boundary (Candle_time.to_rfc3339 completed_at)
;;

let classify_keepers ~is_keeper tasks =
  List.map (fun (task_id, lookup) ->
    let observation = match lookup with
      | Candle_event.Deleted | Candle_event.Unobserved | Candle_event.Found_uncertain _ -> Candle_event.Keeper_unknown
      | Candle_event.Found {assignee=None; _} -> Candle_event.No_assignee
      | Candle_event.Found {assignee=Some name; _} ->
        (match is_keeper with
         | None -> Candle_event.Keeper_unknown
         | Some is_keeper ->
           if is_keeper name then Candle_event.Keeper_name name else Candle_event.Not_keeper name) in
    task_id, observation) tasks
;;

let classify_fragments ~is_keeper tasks =
  List.map (fun (task_id, lookup) -> task_id,
    match lookup with
    | Candle_event.Found_uncertain rows ->
      Candle_event.Found_uncertain (List.map (fun (row : Candle_event.task_fragment) ->
        let keeper = match row.assignee, is_keeper with
          | Candle_event.Assigned name, Some is_keeper ->
            if is_keeper name then Candle_event.Keeper_name name else Candle_event.Not_keeper name
          | Candle_event.Assigned _, None | Candle_event.Unreadable_assignee, _ -> Candle_event.Keeper_unknown
          | Candle_event.Unassigned, _ -> Candle_event.No_assignee in
        {row with keeper}) rows)
    | (Candle_event.Found _ | Candle_event.Deleted | Candle_event.Unobserved) as lookup -> lookup) tasks
;;

let is_candidate ~goal_created_at ~confirmed_at = function
  | Candle_event.Found { status = Candle_event.Done { completed_at }; _ } ->
    Candle_time.compare completed_at goal_created_at > 0
    && Candle_time.compare completed_at confirmed_at <= 0
  | Candle_event.Found
      { status =
          ( Candle_event.Todo
          | Candle_event.Claimed
          | Candle_event.In_progress
          | Candle_event.Awaiting_verification
          | Candle_event.Cancelled )
      ; _
      }
  | Candle_event.Found_uncertain _ | Candle_event.Deleted | Candle_event.Unobserved -> false
;;

(* Which eligibility rule judges the candidate list of a stored [Candidates]
   row. A new settlement is held to today's window ([Current_rules]). A
   settlement read back from the ledger is judged against the list recorded
   when it was written ([Recorded_rules]): that list was decided under the rules
   of its time, and re-deciding it under a later rule would make one old row
   unreadable for every Goal. *)
type rules =
  | Current_rules
  | Recorded_rules

let validate_durable_candidates_internal ~rules (waiting : waiting) events =
  let open Result.Syntax in
  let* pass = match rules with
    | Current_rules -> current_pass_of waiting events
    | Recorded_rules ->
      (match pass_of waiting events with
       | Some pass -> Ok pass
       | None -> Error "settlement requires the confirmed Snapshot") in
  let matches goal_id request_id verification_run_id =
    goal_id = waiting.goal_id && request_id = waiting.request_id
    && verification_run_id = waiting.verification_run_id in
  let candidates = List.find_map (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Candidates c when matches c.goal_id c.request_id c.verification_run_id ->
      Some (c.tasks, c.candidate_task_ids, c.candidate_keepers, c.candidate_task_keepers, Unfenced)
    | Candle_event.Candidates_fenced c when matches c.goal_id c.request_id c.verification_run_id ->
      Some (c.tasks, c.candidate_task_ids, c.candidate_keepers, c.candidate_task_keepers, Backlog_fenced)
    | Candle_event.Candidates _ | Candle_event.Candidates_fenced _ | Candle_event.Candidate_window_held _
    | Candle_event.Candidate_window_released _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _
    | Candle_event.Unattributed _ | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None) events in
  let* tasks, ids, keepers, task_keepers, provenance = match candidates with
    | None -> Error "settlement requires durable Candidates" | Some c -> Ok c in
  let* () =
    let observed_ids = List.map fst tasks in
    if List.length observed_ids <> List.length (List.sort_uniq String.compare observed_ids)
       || List.sort String.compare observed_ids <> List.sort String.compare pass.linked_task_ids
    then Error "durable task observations must cover every Snapshot-linked task exactly once"
    else
      match rules with
      | Current_rules ->
        (match observation_issues ~provenance ~goal_created_at:pass.goal_created_at
            ~confirmed_at:waiting.confirmed_at tasks with
         | _ :: _ as issues -> Error (String.concat "; " (List.map window_issue_to_string issues))
         | [] ->
           let eligible_ids = List.filter_map (fun (id, task) ->
             if is_candidate ~goal_created_at:pass.goal_created_at
                 ~confirmed_at:waiting.confirmed_at task then Some id else None) tasks in
           if List.sort String.compare ids <> List.sort String.compare eligible_ids
           then Error "durable candidate tasks must equal the complete eligible Snapshot subset"
           else Ok ())
      | Recorded_rules ->
        if List.for_all (fun id -> List.mem id observed_ids) ids then Ok ()
        else Error "durable candidate tasks must be observed Snapshot-linked tasks" in
  let* () =
    let observed_ids = List.map fst task_keepers in
    if List.sort String.compare observed_ids <> List.sort String.compare ids
       || List.length observed_ids <> List.length (List.sort_uniq String.compare observed_ids)
    then Error "Keeper eligibility must cover each durable candidate task exactly once"
    else if List.exists (fun (id, keeper) -> match keeper, List.assoc_opt id tasks with
        | None, Some (Candle_event.Found {assignee=Some assignee;_}) ->
          List.mem assignee keepers
          || List.exists (fun (_, classified_keeper) -> classified_keeper = Some assignee) task_keepers
        | None, Some (Candle_event.Found {assignee=None;_}) -> false
        | Some keeper, Some (Candle_event.Found {assignee=Some assignee;_}) -> not (String.equal keeper assignee)
        | Some _, Some (Candle_event.Found {assignee=None;_}) -> true
        | (None | Some _), (None | Some Candle_event.Deleted | Some Candle_event.Unobserved
          | Some (Candle_event.Found_uncertain _)) -> true) task_keepers
    then Error "candidate Keeper eligibility does not match the observed assignee"
    else
      let classified = List.filter_map snd task_keepers |> List.sort_uniq String.compare in
      if List.sort String.compare keepers = classified then Ok ()
      else Error "candidate Keeper set differs from durable per-task eligibility" in
  Ok (pass, tasks, ids, keepers, task_keepers)

let validate_durable_candidates (waiting : waiting) events =
  match held_window_of waiting events with
  | Some _ -> Error "candidate window is held"
  | None -> Result.map ignore (validate_durable_candidates_internal ~rules:Current_rules waiting events)

let validate_settlement_under ~rules (waiting : waiting) events body =
  let open Result.Syntax in
  let* () = match held_window_of waiting events with
    | None -> Ok ()
    | Some _ -> Error "settlement requires resolving the retained candidate window" in
  let matches goal_id request_id verification_run_id =
    goal_id = waiting.goal_id && request_id = waiting.request_id
    && verification_run_id = waiting.verification_run_id in
  (* The released-window closure settles without durable Candidates;
     its truth is the release row, not a decided candidate set. *)
  let released_closure = match body with
    | Candle_event.Unattributed ({ reason = Candle_event.Window_released;
                                   goal_id; request_id; verification_run_id }) ->
      Some (goal_id, request_id, verification_run_id)
    | Candle_event.Unattributed { reason = Candle_event.No_candidates; _ }
    | Candle_event.Unattributed { reason = Candle_event.All_unrelated _; _ }
    | Candle_event.Unattributed { reason = Candle_event.No_related_keepers _; _ }
    | Candle_event.Paid _ | Candle_event.Payout_failed _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _
    | Candle_event.Candidates_fenced _ | Candle_event.Candidate_window_held _
    | Candle_event.Candidate_window_released _ | Candle_event.Half_life_set _
    | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _
    | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> None in
  (match released_closure with
   | Some (goal_id, request_id, verification_run_id)
     when matches goal_id request_id verification_run_id ->
     if released_of waiting events then Ok ()
     else Error "window_released closure requires the released candidate window"
   | Some _ -> Error "settlement does not name the confirmed verifier run"
   | None ->
     let* pass, tasks, ids, keepers, task_keepers =
       validate_durable_candidates_internal ~rules waiting events
     in
  let recipients relations =
    let actual = List.map (fun (r : Candle_appraisal.task_relation) -> r.task_id) relations in
    if List.length actual <> List.length (List.sort_uniq String.compare actual)
       || List.sort String.compare actual <> List.sort String.compare ids then
      Error "relation decisions must cover each durable candidate task exactly once"
    else if List.exists (fun id -> match List.assoc_opt id tasks with
        | Some (Candle_event.Found _) -> false
        | Some (Candle_event.Found_uncertain _) | Some Candle_event.Deleted | Some Candle_event.Unobserved | None -> true) ids then
      Error "durable candidate task has no found row"
    else Ok (List.filter_map (fun (r : Candle_appraisal.task_relation) ->
      match r.relation, List.assoc_opt r.task_id task_keepers with
      | Candle_appraisal.Related, Some (Some keeper) -> Some keeper
      | Candle_appraisal.Related, (Some None | None)
      | Candle_appraisal.Unrelated, _ -> None) relations |> List.sort_uniq String.compare) in
  match body with
  | Candle_event.Paid p when matches p.identity.goal_id p.identity.request_id p.identity.verification_run_id ->
    let* eligible = recipients p.relations in
    if eligible = [] then Error "Paid has no related candidate keeper"
    else Candle_appraisal.validate_weights ~keepers:eligible ~weight_max:p.weight_max
      (List.map (fun (a : Candle_payment.allocation) -> a.keeper, a.weight) p.allocations)
  | Candle_event.Unattributed u when matches u.goal_id u.request_id u.verification_run_id ->
    (match u.reason with
     | Candle_event.No_candidates -> if keepers = [] then Ok () else Error "candidate keepers exist"
     | Candle_event.All_unrelated a ->
       let* eligible = recipients a.relations in
       if eligible = [] && List.for_all (fun (r : Candle_appraisal.task_relation) -> r.relation = Candle_appraisal.Unrelated) a.relations
       then Ok () else Error "related tasks cannot close as all_unrelated"
     | Candle_event.No_related_keepers a ->
       let* eligible = recipients a.relations in
       if eligible = [] && List.exists (fun (r : Candle_appraisal.task_relation) -> r.relation = Candle_appraisal.Related) a.relations
       then Ok () else Error "no_related_keepers does not match relation decisions"
     | Candle_event.Window_released ->
       (* decided above, without durable candidates *)
       Error "window_released closure is decided without durable candidates")
  | Candle_event.Payout_failed f when matches f.goal_id f.request_id f.verification_run_id ->
    if pass.due_date = Some f.due_date then Ok ()
    else Error "failed due date differs from the confirmed Snapshot"
    | Candle_event.Paid _ | Candle_event.Unattributed _ | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ | Candle_event.Payout_failed _
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _ ->
      Error "settlement does not name the confirmed verifier run")

let validate_settlement waiting events body =
  validate_settlement_under ~rules:Current_rules waiting events body

let validate_hold (waiting : waiting) events ~passed_at ~confirmed_at tasks task_keepers =
  let open Result.Syntax in
  let* () =
    if Candle_time.equal passed_at waiting.passed_at && Candle_time.equal confirmed_at waiting.confirmed_at
    then Ok () else Error "held candidate window differs from the open payout times" in
  let* pass = current_pass_of waiting events in
  let* () =
    if released_of waiting events
    then Error "released payout window cannot be held again"
    else if Option.is_some (held_window_of waiting events) || Option.is_some (candidates_of waiting events)
    then Error "candidate observation is already durable"
    else Ok () in
  let ids = List.map fst tasks in
  let keeper_ids = List.map fst task_keepers in
  let* () =
    if List.length ids <> List.length (List.sort_uniq String.compare ids)
       || List.sort String.compare ids <> List.sort String.compare pass.linked_task_ids
    then Error "held observations must cover every Snapshot-linked task exactly once"
    else if List.length keeper_ids <> List.length (List.sort_uniq String.compare keeper_ids)
            || List.sort String.compare keeper_ids <> List.sort String.compare ids
    then Error "held Keeper observations must cover every linked task exactly once"
    else Ok () in
  let* () =
    if List.exists (fun (task_id, keeper) ->
      match List.assoc_opt task_id tasks, keeper with
      | Some (Candle_event.Found {assignee=Some name; _}),
        (Candle_event.Keeper_name actual | Candle_event.Not_keeper actual) ->
        not (String.equal name actual)
      | Some (Candle_event.Found {assignee=Some _; _}), Candle_event.Keeper_unknown -> false
      | Some (Candle_event.Found {assignee=None; _}), Candle_event.No_assignee
      | Some (Candle_event.Deleted | Candle_event.Unobserved | Candle_event.Found_uncertain _), Candle_event.Keeper_unknown -> false
      | (None | Some (Candle_event.Found _ | Found_uncertain _ | Deleted | Unobserved)),
        (Candle_event.Keeper_name _ | Not_keeper _ | No_assignee | Keeper_unknown) -> true) task_keepers
    then Error "held Keeper observation does not match its Task assignee"
    else Ok () in
  if List.exists (function Same_second _ | Reversed_window _ -> true
      | Task_missing _ | Task_unobserved _ | Unfenced_nonterminal _ -> false)
      (window_issues ~goal_created_at:pass.goal_created_at ~confirmed_at:waiting.confirmed_at tasks)
  then Ok ()
  else Error "held candidate window requires an ambiguous or reversed observation"
;;

let validate_under ~rules events body =
  let identity_matches (waiting : waiting) goal_id request_id verification_run_id =
    String.equal waiting.goal_id goal_id && String.equal waiting.request_id request_id
    && String.equal waiting.verification_run_id verification_run_id in
  match body with
  | Candle_event.Payout_owed owed ->
    (match state ~goal_id:owed.goal_id events with
     | Waiting waiting when Option.is_some (held_window_of waiting events) ->
       Error "candidate window is held; a new payout obligation cannot replace it"
     | Waiting _ | No_obligation | Failed _ | Settled -> Ok ())
  | Candle_event.Candidate_window_held held ->
    (match state ~goal_id:held.goal_id events with
     | Waiting waiting when identity_matches waiting held.goal_id held.request_id held.verification_run_id ->
       validate_hold waiting events ~passed_at:held.passed_at ~confirmed_at:held.confirmed_at
         held.tasks held.task_keepers
     | Waiting _ | No_obligation | Failed _ | Settled ->
       Error "held candidate window requires the current open payout")
  | Candle_event.Candidate_window_released released ->
    (match state ~goal_id:released.goal_id events with
     | Waiting waiting
       when identity_matches waiting released.goal_id released.request_id released.verification_run_id
            && Option.is_some (held_window_of waiting events) -> Ok ()
     | Waiting _ | No_obligation | Failed _ | Settled ->
       Error "candidate window release requires the held window of the current open payout")
  | Candle_event.Candidates c | Candle_event.Candidates_fenced c ->
    (match state ~goal_id:c.goal_id events with
     | Waiting waiting when Option.is_some (held_window_of waiting events) ->
       Error "candidate window is held"
     | Waiting _ | No_obligation | Failed _ | Settled -> Ok ())
  | (Candle_event.Paid _ | Unattributed _ | Payout_failed _ | Snapshot _
    | Half_life_set _ | Equipped _ | Purchased _ | Granted _ | Gifted _ | Gifted_item _) ->
  let goal_id = match body with
    | Candle_event.Paid p -> Some p.identity.goal_id
    | Candle_event.Unattributed u -> Some u.goal_id
    | Candle_event.Payout_failed f -> Some f.goal_id
    | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
    | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> None in
  match goal_id with
  | None -> Ok ()
  | Some goal_id ->
    match state ~goal_id events with
    | No_obligation | Failed _ | Settled -> Error "settlement requires an open payout obligation"
    | Waiting waiting -> validate_settlement_under ~rules waiting events body

let validate_record events body = validate_under ~rules:Current_rules events body
let validate_replay events body = validate_under ~rules:Recorded_rules events body

module History = struct
  module Goals = Map.Make (String)

  type rows = { reversed : Candle_event.t list; has_owed : bool }
  type t = { by_goal : rows Goals.t; first_owed_rev : string list }
  let empty = { by_goal = Goals.empty; first_owed_rev = [] }

  let events t ~goal_id =
    match Goals.find_opt goal_id t.by_goal with
    | None -> []
    | Some rows -> List.rev rows.reversed

  type kind = Snapshot | Obligation | Decision

  let scope = function
    | Candle_event.Snapshot s -> Some (s.goal_id, Snapshot)
    | Candle_event.Payout_owed p -> Some (p.goal_id, Obligation)
    | Candle_event.Candidates c | Candle_event.Candidates_fenced c -> Some (c.goal_id, Decision)
    | Candle_event.Candidate_window_held h -> Some (h.goal_id, Decision)
    | Candle_event.Candidate_window_released r -> Some (r.goal_id, Decision)
    | Candle_event.Paid p -> Some (p.identity.goal_id, Decision)
    | Candle_event.Unattributed u -> Some (u.goal_id, Decision)
    | Candle_event.Payout_failed f -> Some (f.goal_id, Decision)
    | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _
    | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> None

  let remember t goal_id kind event =
    let rows = match Goals.find_opt goal_id t.by_goal with
      | Some rows -> rows
      | None -> { reversed = []; has_owed = false } in
    let first = kind = Obligation && not rows.has_owed in
    let rows = { reversed = event :: rows.reversed; has_owed = first || rows.has_owed } in
    { by_goal = Goals.add goal_id rows t.by_goal
    ; first_owed_rev = if first then goal_id :: t.first_owed_rev else t.first_owed_rev }

  let extend validate t (event : Candle_event.t) =
    match scope event.body with
    | None -> Ok t
    | Some (goal_id, kind) ->
      let verdict = match kind with
        | Snapshot -> Ok ()
        | Obligation | Decision -> validate (events t ~goal_id) event.body in
      Result.map (fun () -> remember t goal_id kind event) verdict

  let replay = extend validate_replay
  let append = extend validate_record

  let map_waiting t f =
    List.filter_map (fun goal_id ->
      let rows = events t ~goal_id in
      match state ~goal_id rows with
      | Waiting obligation -> Some (f obligation rows)
      | No_obligation | Failed _ | Settled -> None)
      (List.rev t.first_owed_rev)

  let of_events events =
    List.fold_left (fun t (event : Candle_event.t) ->
      match scope event.body with
      | None -> t
      | Some (goal_id, kind) -> remember t goal_id kind event) empty events
end

let waiting events =
  History.map_waiting (History.of_events events) (fun obligation _ -> obligation)
;;

let keeper_name ~is_keeper = function
  | Candle_event.Found { assignee = Some name; _ } -> if is_keeper name then Some name else None
  | Candle_event.Found { assignee = None; _ } | Candle_event.Found_uncertain _
  | Candle_event.Deleted | Candle_event.Unobserved -> None
;;

let decide_candidates ~goal_created_at ~confirmed_at ~is_keeper tasks =
  match window_issues ~goal_created_at ~confirmed_at tasks with
  | _ :: _ as issues -> Error issues
  | [] ->
    let candidates =
      List.filter (fun (_, lookup) -> is_candidate ~goal_created_at ~confirmed_at lookup) tasks
    in
    let candidate_task_keepers = List.map (fun (id, lookup) ->
      id, keeper_name ~is_keeper lookup) candidates in
    Ok { candidate_task_ids = List.map fst candidates
       ; candidate_keepers = List.filter_map snd candidate_task_keepers |> List.sort_uniq String.compare
       ; candidate_task_keepers }
;;
