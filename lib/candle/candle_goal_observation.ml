type configuration = Enabled | Off | Disabled
type unavailable = Locked | Unreadable | Invalid_row
type snapshot = Snapshot_matching | Snapshot_missing | Snapshot_conflicting
type stage = Candidates_unrecorded | Candidates_consistent | Candidates_inconsistent | Candidates_unchecked
type hold_origin = Stored | Derived_candidates
type issue_observation = Complete_issues of Candle_payout.window_issue list
  | Snapshot_independent_issues of Candle_payout.window_issue list | Issues_unavailable
type unattributed_reason = No_candidates | All_unrelated | No_related_keepers | Window_released
type failure_reason = Unreadable_due_date | Judgment_refused
type identity = { request_id : string; verification_run_id : string }
type allocation = { keeper : string; weight : int; amount_milli : int }

type payout =
  | No_recorded_obligation
  | Owed of { identity : identity; snapshot : snapshot; stage : stage }
  | Held of
      { identity : identity
      ; snapshot : snapshot
      ; origin : hold_origin
      ; issues : issue_observation
      }
  | Paid of { identity : identity; recorded_at : Candle_time.t; allocations : allocation list }
  | Unattributed of { identity : identity; recorded_at : Candle_time.t; reason : unattributed_reason }
  | Payout_failed of { identity : identity; reason : failure_reason }
  | Inconsistent

type ledger = Missing | Unavailable of unavailable | Observed of payout
type t = { configuration : configuration; ledger : ledger }

let identity (waiting : Candle_payout.waiting) =
  { request_id = waiting.request_id; verification_run_id = waiting.verification_run_id }
;;

let payout_waiting events (waiting : Candle_payout.waiting) =
  let observation = Candle_payout.observe_current_pass waiting events in
  let snapshot, pass = match observation with
    | Candle_payout.Missing_snapshot -> Snapshot_missing, None
    | Conflicting_snapshots -> Snapshot_conflicting, None
    | Matching_snapshot pass -> Snapshot_matching, Some pass in
  (* A later conflicting Snapshot must not erase the evidence that admitted an
     already recorded hold. Reconstruct its issues from the exact prefix the
     ledger validated when that hold was appended; report today's Snapshot
     conflict independently. *)
  let rec stored_issues preceding = function
    | [] -> None
    | (event : Candle_event.t) :: rest ->
      (match event.body with
       | Candle_event.Candidate_window_held held
         when String.equal held.goal_id waiting.goal_id
              && String.equal held.request_id waiting.request_id
              && String.equal held.verification_run_id waiting.verification_run_id ->
         (match Candle_payout.observe_current_pass waiting (List.rev preceding) with
          | Matching_snapshot (pass : Candle_payout.pass) ->
            Some (Candle_payout.window_issues ~goal_created_at:pass.goal_created_at
              ~confirmed_at:waiting.confirmed_at held.tasks)
          | Missing_snapshot | Conflicting_snapshots -> None)
       | Candle_event.Candidate_window_held _ | Candle_event.Snapshot _ | Candle_event.Payout_owed _
       | Candle_event.Candidates _ | Candle_event.Candidates_fenced _ | Candle_event.Unattributed _
       | Candle_event.Paid _ | Candle_event.Half_life_set _ | Candle_event.Equipped _
       | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _
       | Candle_event.Gifted_item _ | Candle_event.Candidate_window_released _
       | Candle_event.Payout_failed _ -> stored_issues (event :: preceding) rest) in
  let identity = identity waiting in
  match Candle_payout.held_window_of waiting events with
  | Some _ -> Held { identity; snapshot; origin = Stored;
      issues = (match stored_issues [] events with Some issues -> Complete_issues issues | None -> Issues_unavailable) }
  | None ->
    (match Candle_payout.candidate_row waiting events with
     | None -> Owed { identity; snapshot; stage = Candidates_unrecorded }
     | Some (row, provenance) ->
       let tasks = row.tasks in
       let issues = match pass with
         | Some (pass : Candle_payout.pass) -> Complete_issues
             (Candle_payout.observation_issues ~provenance ~goal_created_at:pass.goal_created_at
                ~confirmed_at:waiting.confirmed_at tasks)
         | None -> Snapshot_independent_issues (Candle_payout.snapshot_independent_issues ~provenance tasks) in
       match issues with
       | Complete_issues (_ :: _) | Snapshot_independent_issues (_ :: _) ->
         Held { identity; snapshot; origin = Derived_candidates; issues }
       | Complete_issues [] ->
         let stage = match Candle_payout.validate_durable_candidates waiting events with
           | Ok () -> Candidates_consistent | Error _ -> Candidates_inconsistent in
         Owed { identity; snapshot; stage }
       | Snapshot_independent_issues [] | Issues_unavailable ->
         Owed { identity; snapshot; stage = Candidates_unchecked })
;;

let settlement ~goal_id events =
  List.find_map (fun (event : Candle_event.t) -> match event.body with
    | Candle_event.Paid paid when String.equal paid.identity.goal_id goal_id ->
      Some (Paid { identity = { request_id = paid.identity.request_id;
                               verification_run_id = paid.identity.verification_run_id };
                   recorded_at = event.at;
                   allocations = List.map (fun (a : Candle_payment.allocation) ->
                     {keeper=a.keeper; weight=a.weight; amount_milli=a.amount_milli}) paid.allocations })
    | Candle_event.Unattributed u when String.equal u.goal_id goal_id ->
      let reason = match u.reason with
        | Candle_event.No_candidates -> No_candidates
        | All_unrelated _ -> All_unrelated
        | No_related_keepers _ -> No_related_keepers
        | Window_released -> Window_released in
      Some (Unattributed {identity = {request_id = u.request_id;
                                      verification_run_id = u.verification_run_id};
                          recorded_at = event.at; reason})
    | Candle_event.Paid _ | Candle_event.Unattributed _ | Candle_event.Snapshot _
    | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
    | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
    | Candle_event.Half_life_set _ | Candle_event.Equipped _
    | Candle_event.Purchased _ | Candle_event.Granted _ | Candle_event.Gifted _
    | Candle_event.Gifted_item _ | Candle_event.Payout_failed _ -> None) events
;;

let project ~goal_id events =
  match Candle_payout.state ~goal_id events with
  | Candle_payout.No_obligation -> No_recorded_obligation
  | Waiting waiting -> payout_waiting events waiting
  | Failed (waiting, reason) ->
    let reason = match reason with
      | Candle_event.Unreadable_due_date _ -> Unreadable_due_date
      | Candle_event.Judgment_refused _ -> Judgment_refused in
    Payout_failed { identity = identity waiting; reason }
  | Settled -> Option.value ~default:Inconsistent (settlement ~goal_id events)
;;

let identity_fields identity =
  [ "request_id", `String identity.request_id
  ; "verification_run_id", `String identity.verification_run_id ]
;;

let snapshot_text = function
  | Snapshot_matching -> "matching"
  | Snapshot_missing -> "missing"
  | Snapshot_conflicting -> "conflicting"
;;

let failure_reason_text = function
  | Unreadable_due_date -> "recorded_unreadable_due_date"
  | Judgment_refused -> "recorded_judgment_refused"
;;

let issue_json = function
  | Candle_payout.Same_second {task_id; boundary; completed_at} ->
    `Assoc ["kind", `String "same_second"; "task_id", `String task_id;
            "boundary", `String (match boundary with Goal_created -> "goal_created" | Human_confirmed -> "human_confirmed");
            "completed_at", `String (Candle_time.to_rfc3339 completed_at)]
  | Task_missing {task_id} -> `Assoc ["kind", `String "task_missing"; "task_id", `String task_id]
  | Task_unobserved {task_id} -> `Assoc ["kind", `String "task_unobserved"; "task_id", `String task_id]
  | Unfenced_nonterminal {task_id} -> `Assoc ["kind", `String "unfenced_nonterminal"; "task_id", `String task_id]
  | Reversed_window {goal_created_at; confirmed_at} ->
    `Assoc ["kind", `String "reversed_window";
            "goal_created_at", `String (Candle_time.to_rfc3339 goal_created_at);
            "confirmed_at", `String (Candle_time.to_rfc3339 confirmed_at)]
;;

let payout_json = function
  | No_recorded_obligation -> `Assoc ["state", `String "no_recorded_obligation"]
  | Owed {identity; snapshot; stage} ->
    `Assoc (["state", `String "owed"; "snapshot", `String (snapshot_text snapshot);
             "stage", `String (match stage with Candidates_unrecorded -> "candidates_unrecorded"
               | Candidates_consistent -> "candidates_consistent" | Candidates_inconsistent -> "candidates_inconsistent"
               | Candidates_unchecked -> "candidates_unchecked")]
            @ identity_fields identity)
  | Held {identity; snapshot; origin; issues} ->
    `Assoc (["state", `String "held"; "snapshot", `String (snapshot_text snapshot);
             "origin", `String (match origin with Stored -> "stored" | Derived_candidates -> "derived_candidates");
             "issues", (match issues with
               | Complete_issues entries -> `Assoc ["state", `String "complete"; "entries", `List (List.map issue_json entries)]
               | Snapshot_independent_issues entries -> `Assoc ["state", `String "snapshot_independent"; "entries", `List (List.map issue_json entries)]
               | Issues_unavailable -> `Assoc ["state", `String "unavailable"]) ]
            @ identity_fields identity)
  | Paid {identity; recorded_at; allocations} ->
    `Assoc (["state", `String "paid"; "recorded_at", `String (Candle_time.to_rfc3339 recorded_at);
             "allocations", `List (List.map (fun a -> `Assoc ["keeper", `String a.keeper;
               "weight", `String (string_of_int a.weight); "amount_milli", `String (string_of_int a.amount_milli)]) allocations)]
            @ identity_fields identity)
  | Unattributed {identity; recorded_at; reason} ->
    `Assoc (["state", `String "unattributed"; "recorded_at", `String (Candle_time.to_rfc3339 recorded_at);
             "reason", `String (match reason with No_candidates -> "no_candidates" | All_unrelated -> "all_unrelated" | No_related_keepers -> "no_related_keepers" | Window_released -> "window_released")] @ identity_fields identity)
  | Payout_failed {identity; reason} ->
    `Assoc (["state", `String "payout_failed"; "reason", `String (failure_reason_text reason)] @ identity_fields identity)
  | Inconsistent -> `Assoc ["state", `String "inconsistent"]
;;

let to_yojson ~goal_id {configuration; ledger} =
  let config = match configuration with Enabled -> "enabled" | Off -> "off" | Disabled -> "disabled" in
  let ledger = match ledger with
    | Missing -> `Assoc ["state", `String "missing"]
    | Unavailable reason ->
      `Assoc ["state", `String "unavailable"; "reason", `String (match reason with
        | Locked -> "locked" | Unreadable -> "unreadable" | Invalid_row -> "invalid_row")]
    | Observed payout -> `Assoc ["state", `String "observed"; "payout", payout_json payout] in
  `Assoc ["schema", `String "masc.goal-candle-observation.v1"; "goal_id", `String goal_id;
          "config", `Assoc ["state", `String config]; "ledger", ledger;
          "execution", `Assoc ["state", `String "not_observed";
                               "reason", `String "no_complete_goal_request_index"]]
;;
