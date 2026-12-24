module A = Candle_appraisal
module E = Candle_event
open Result.Syntax
type outcome = Settled of string | Failed of { goal_id : string; detail : string } | Superseded of string
  | Retry_later of { goal_id : string; detail : string }
  | Asked_again of { goal_id : string; detail : string } | Rejected of { goal_id : string; detail : string }
let identity (w : Candle_payout.waiting) : A.identity =
  {goal_id=w.goal_id;request_id=w.request_id;verification_run_id=w.verification_run_id}
let call ~(appraise : A.runner) ~identity request =
  let* answer = appraise ~identity request in
  let* decision = A.decode request (A.decision_json answer.decision) |> Result.map_error (fun detail -> A.Invalid_response detail) in
  let* trace = A.trace_of_json (A.trace_json answer.trace) |> Result.map_error (fun detail -> A.Invalid_response detail) in
  Ok {A.decision;trace}
let grade ~appraise ~identity ~(policy : Candle_config.payout_policy) goal =
  let* answer = call ~appraise ~identity (A.Grade {goal; grades=List.map (fun (grade, _, criterion) -> grade, criterion) policy.grades}) in
  match answer.decision with
  | A.Grade_decided grade -> Ok (grade, answer.trace)
  | A.Relation_decided _ | A.Weights_decided _ -> Error (A.Invalid_response "appraiser returned the wrong stage")
let relations ~appraise ~identity goal tasks ids =
  let rec loop accumulated = function
    | [] -> Ok (List.rev accumulated)
    | task_id :: rest ->
      (match List.assoc_opt task_id tasks with
       | Some (E.Found task) ->
         let* answer = call ~appraise ~identity (A.Relation {goal;task_id;task_title=task.title}) in
         (match answer.decision with
          | A.Relation_decided relation -> loop ({A.task_id;relation;trace=answer.trace} :: accumulated) rest
          | A.Grade_decided _ | A.Weights_decided _ -> Error (A.Invalid_response "appraiser returned the wrong stage"))
       | Some (E.Deleted | E.Unobserved | E.Found_uncertain _) | None -> Error (A.Transport_unavailable ("candidate task is absent: " ^ task_id))) in
  loop [] ids
let related_tasks tasks task_keepers relations =
  List.filter_map (fun (r : A.task_relation) ->
    match r.relation, List.assoc_opt r.task_id tasks, List.assoc_opt r.task_id task_keepers with
    | A.Related, Some (E.Found {title;_}), Some (Some keeper) ->
      Some {A.task_id=r.task_id;title;keeper}
    | A.Unrelated, _, _
    | A.Related, (Some (E.Deleted | E.Unobserved | E.Found_uncertain _) | None), _
    | A.Related, Some (E.Found _), (Some None | None) -> None) relations
let overdue_hours_of (pass : Candle_payout.pass) (waiting : Candle_payout.waiting) =
  match Goal_due.read pass.due_date with
  | Goal_due.Unreadable_due_date raw -> Error raw
  | Goal_due.No_due_date -> Ok 0
  | Goal_due.Due_date d ->
    Ok (Candle_math.overdue_hours ~due:d.instant ~passed_at:(Candle_time.to_ptime waiting.passed_at))
let validate_due_date (waiting : Candle_payout.waiting) events body =
  match Candle_payout.pass_of waiting events with
  | None -> Error "settlement requires the confirmed Snapshot"
  | Some pass ->
    match body, overdue_hours_of pass waiting with
    | E.Paid p, Ok expected_hours ->
      if p.overdue_hours = expected_hours then Ok ()
      else Error "Paid overdue_hours differs from the confirmed Snapshot due_date"
    | E.Paid _, Error _ ->
      Error "Paid cannot settle a Snapshot with an unreadable due_date"
    | E.Unattributed {reason = E.No_candidates; _}, (Ok _ | Error _) ->
      Ok ()
    | E.Unattributed {reason = E.Window_released; _}, (Ok _ | Error _) ->
      Ok ()
    | E.Unattributed {reason = (E.All_unrelated _ | E.No_related_keepers _); _}, Ok _ ->
      Ok ()
    | E.Unattributed {reason = (E.All_unrelated _ | E.No_related_keepers _); _}, Error _ ->
      Error "Unattributed appraisal cannot settle a Snapshot with an unreadable due_date"
    | E.Payout_failed {reason = E.Unreadable_due_date due_date; _}, Error raw ->
      if String.equal due_date raw then Ok ()
      else Error "failed due date differs from the confirmed Snapshot"
    | E.Payout_failed {reason = E.Unreadable_due_date _; _}, Ok _ ->
      Error "an unreadable due_date cannot fail a Snapshot with a readable due_date"
    | E.Payout_failed {reason = E.Judgment_refused _; _}, Ok _ -> Ok ()
    | E.Payout_failed {reason = E.Judgment_refused _; _}, Error _ ->
      Error "a refused judgment cannot fail a Snapshot with an unreadable due_date"
    | (E.Half_life_set _ | E.Equipped _ | E.Purchased _ | E.Granted _
      | E.Gifted _ | E.Gifted_item _ | E.Snapshot _ | E.Payout_owed _ | E.Candidates _ | E.Candidates_fenced _
      | E.Candidate_window_held _ | E.Candidate_window_released _), _ ->
      Error "settlement does not name the confirmed verifier run"
(* The row that ends a payout, and what its writer reports once it is written. *)
let settled (waiting : Candle_payout.waiting) body = body, Settled waiting.goal_id
let failed (waiting : Candle_payout.waiting) ~detail reason =
  E.Payout_failed {goal_id=waiting.goal_id;request_id=waiting.request_id;
                   verification_run_id=waiting.verification_run_id;reason},
  Failed {goal_id=waiting.goal_id;detail}
let decide ~appraise ~(policy : Candle_config.payout_policy) events (waiting : Candle_payout.waiting) =
  let identity = identity waiting in
  match Candle_payout.pass_of waiting events, Candle_payout.candidate_row waiting events with
  | None, _ -> Error (A.Transport_unavailable "no Snapshot names the confirmed verifier run")
  | Some _, None -> Error (A.Transport_unavailable "Candidates are not durable yet")
  | Some pass, Some (candidates, _) ->
    let* () =
      Candle_payout.validate_durable_candidates waiting events
      |> Result.map_error (fun detail -> A.Invalid_response detail)
    in
    if candidates.candidate_keepers = [] then
      Ok (settled waiting (E.Unattributed {goal_id=waiting.goal_id;request_id=waiting.request_id;
        verification_run_id=waiting.verification_run_id;reason=E.No_candidates}))
    else
      let tasks = candidates.tasks in
      let hours = overdue_hours_of pass waiting in
      (match hours with
       | Error due_date ->
         Ok (failed waiting ~detail:("the due date cannot be read: " ^ due_date) (E.Unreadable_due_date due_date))
       | Ok overdue_hours ->
         let* grade, grade_trace = grade ~appraise ~identity ~policy pass.goal in
         let* relations = relations ~appraise ~identity pass.goal tasks candidates.candidate_task_ids in
         let related = related_tasks tasks candidates.candidate_task_keepers relations in
         let attribution = {E.grade;grade_trace;relations} in
         match related with
         | [] ->
           let reason = if List.for_all (fun (r : A.task_relation) -> r.relation = A.Unrelated) relations
             then E.All_unrelated attribution else E.No_related_keepers attribution in
           Ok (settled waiting (E.Unattributed {goal_id=waiting.goal_id;request_id=waiting.request_id;
                              verification_run_id=waiting.verification_run_id;reason}))
         | _ :: _ ->
           let keepers = List.sort_uniq String.compare (List.map (fun (t : A.task) -> t.keeper) related) in
           let request = A.Weights {goal=pass.goal;tasks=related;keepers;weight_max=policy.weight_max} in
           let* answer = call ~appraise ~identity request in
           let* weights = match answer.decision with A.Weights_decided weights -> Ok weights
             | A.Grade_decided _ | A.Relation_decided _ -> Error (A.Invalid_response "appraiser returned the wrong stage") in
           let* total_milli = match Candle_config.grade_amount_milli policy grade with
             | Some amount -> Ok amount
             | None -> Error (A.Invalid_response "grade is not in the captured policy") in
           let* payment = Candle_payment.make ~distribution:policy.distribution ~identity ~grade
             ~total_milli ~grade_trace ~relations
             ~weights_trace:answer.trace ~weight_max:policy.weight_max ~deduction_rate:policy.deduction_rate
             ~deduction_floor:policy.deduction_floor ~overdue_hours ~weights |> Result.map_error (fun detail -> A.Invalid_response detail) in
           Ok (settled waiting (E.Paid payment)))

let preparation_error ~at ~events error =
  let invalid error = A.Invalid_response (Candle_balance.error_to_string error) in
  match error with
  | Candle_balance.Clock_reversed _
  | Candle_balance.Decay_failed {error=Candle_decay.Reversed_interval;_} ->
      (* Distinguish a temporarily early wall clock from reversed historical
         ledger facts. Replaying through the latest recorded instant still
         rejects malformed historical order and monetary facts. *)
      let through = List.fold_left (fun latest (event : E.t) ->
        if Candle_time.compare event.at latest > 0 then event.at else latest) at events in
      (match Candle_balance.of_events ~at:through events with
       | Ok _ -> A.Transport_unavailable (Candle_balance.error_to_string error)
       | Error historical -> invalid historical)
  | (Candle_balance.Missing_half_life
    | Candle_balance.Invalid_half_life _
    | Candle_balance.Decay_failed {error=(Candle_decay.Negative_amount _ | Candle_decay.Non_positive_hours _);_}
    | Candle_balance.Duplicate_payment _
    | Candle_balance.Balance_overflow _
    | Candle_balance.Negative_purchase _
    | Candle_balance.Unowned_equipment _
    | Candle_balance.Wrong_equipment_slot _
    | Candle_balance.Already_owned _
    | Candle_balance.Insufficient_balance _
    | Candle_balance.Invalid_grant _
    | Candle_balance.Duplicate_grant _
    | Candle_balance.Invalid_gift _
    | Candle_balance.Duplicate_gift _
    | Candle_balance.Unowned_gift _) as error -> invalid error

(* A payout stays owed while Candle is off. So this is no ending of the payout,
   and what this call was made for still waits for the next one. *)
let policy_in_force = function
  | Candle_config.Enabled policy -> Ok policy
  | Candle_config.Off -> Error (A.Transport_unavailable "Candle is off")
  | Candle_config.Disabled {reason} -> Error (A.Transport_unavailable ("Candle is disabled: " ^ reason))

let settle ~now ~appraise ~policy ~base_path events (waiting : Candle_payout.waiting) =
  let* body, outcome = match decide ~appraise ~policy events waiting with
    | Error (A.Judgment_refused {appraisal_id;detail}) ->
      Ok (failed waiting ~detail (E.Judgment_refused {appraisal_id}))
    | (Ok _ | Error (A.Transport_unavailable _ | A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _))
      as decided -> decided in
  Candle_ledger.update ~base_path (fun view ->
    let goal_rows = Candle_ledger.goal_events view ~goal_id:waiting.goal_id in
    match Candle_payout.state ~goal_id:waiting.goal_id goal_rows with
    | Candle_payout.Waiting current when current = waiting ->
      (* Preserve the payout arithmetic accepted before the model wait, but
         re-read availability and half-life at publication under this CAS. *)
      (* Read the clock on every CAS attempt, then check availability so a
         yielding or injected clock cannot leave a pre-clock policy authoritative. *)
      let* at = Candle_stamp.at ~now |> Result.map_error (fun detail -> A.Transport_unavailable detail) in
      let* current_policy = policy_in_force (Candle_status.for_appraisal ~base_path) in
      (* Balance and policy include all Goals. Revalidate the actual proposal
         against this CAS attempt's Goal rows, never the pre-model read. *)
      let events = Candle_ledger.events view in
      let* prepared = Candle_status.prepare ~at ~half_life:current_policy.half_life events
        |> Result.map_error (preparation_error ~at ~events) in
      let* () = Candle_payout.validate_settlement waiting goal_rows body
        |> Result.map_error (fun detail -> A.Invalid_response detail) in
      let* () = validate_due_date waiting goal_rows body
        |> Result.map_error (fun detail -> A.Invalid_response detail) in
      let credit = match body with
        | E.Paid payment -> Candle_balance.credit prepared.balance ~at payment |> Result.map (fun _ -> ())
        | E.Half_life_set _ | E.Unattributed _ | E.Equipped _ | E.Purchased _ | E.Granted _ | E.Gifted _ | E.Gifted_item _ | E.Payout_failed _ | E.Snapshot _ | E.Payout_owed _ | E.Candidates _ | E.Candidates_fenced _ | E.Candidate_window_held _ | E.Candidate_window_released _ -> Ok () in
      (match credit, current_policy.half_life with
       | Ok (), (Candle_decay.Off | Candle_decay.Hours _) ->
         Ok (prepared.policy_events @ [{E.at;body}], outcome)
       | Error (Candle_balance.Balance_overflow _ as error), Candle_decay.Hours _ ->
         (* Commit the authorized policy boundary even when credit must wait:
            switching from Off must actually start decay before the next pulse. *)
         Ok (prepared.policy_events, Retry_later {goal_id=waiting.goal_id;
           detail=Candle_balance.error_to_string error})
       | Error (Candle_balance.Balance_overflow _ as error), Candle_decay.Off ->
         Error (A.Invalid_response (Candle_balance.error_to_string error))
       | Error ((Candle_balance.Missing_half_life
           | Candle_balance.Clock_reversed _
           | Candle_balance.Invalid_half_life _
           | Candle_balance.Decay_failed _
           | Candle_balance.Duplicate_payment _
           | Candle_balance.Negative_purchase _
           | Candle_balance.Unowned_equipment _
           | Candle_balance.Wrong_equipment_slot _
           | Candle_balance.Already_owned _
           | Candle_balance.Insufficient_balance _
           | Candle_balance.Invalid_grant _
           | Candle_balance.Duplicate_grant _
           | Candle_balance.Invalid_gift _
           | Candle_balance.Duplicate_gift _
           | Candle_balance.Unowned_gift _) as error),
         (Candle_decay.Off | Candle_decay.Hours _) ->
         Error (A.Invalid_response (Candle_balance.error_to_string error)))
    | Candle_payout.Waiting _ | Candle_payout.No_obligation | Candle_payout.Failed _ | Candle_payout.Settled -> Ok ([], Superseded waiting.goal_id))
  |> Result.map_error (function
    | Candle_ledger.Refused error -> error
    | Candle_ledger.Event_unwritable detail -> A.Invalid_response detail
    | (Candle_ledger.Read_failed _ | Candle_ledger.Write_failed _ | Candle_ledger.Write_locked _) as error ->
      A.Transport_unavailable (Candle_ledger.update_error_to_string A.error_to_string error))
let pending ~base_path =
  Candle_ledger.read ~base_path |> Result.map (fun view -> List.map fst (Candle_ledger.pending view))
  |> Result.map_error Candle_ledger.read_error_to_string
let settle_one ~now ~appraise ~base_path (waiting : Candle_payout.waiting) =
  let result () =
    let* policy = policy_in_force (Candle_status.current ~base_path) in
    let* view = Candle_ledger.read ~base_path
      |> Result.map_error (fun e -> A.Transport_unavailable (Candle_ledger.read_error_to_string e)) in
    let events = Candle_ledger.goal_events view ~goal_id:waiting.goal_id in
    match Candle_payout.state ~goal_id:waiting.goal_id events with
    | Candle_payout.Waiting current when current=waiting -> settle ~now ~appraise ~policy:policy.payout ~base_path events waiting
    | Candle_payout.Waiting _ | Candle_payout.Failed _ | Candle_payout.No_obligation | Candle_payout.Settled -> Ok (Superseded waiting.goal_id) in
  match result () with
  | Ok outcome -> outcome
  | Error (A.Invalid_response detail | A.Execution_rejected detail | A.Judgment_refused {detail;_}) ->
    Rejected {goal_id=waiting.goal_id;detail}
  | Error (A.Transport_unavailable detail) -> Retry_later {goal_id=waiting.goal_id;detail}
  | Error (A.Asked_again detail) -> Asked_again {goal_id=waiting.goal_id;detail}
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Retry_later {goal_id=waiting.goal_id;detail=Printexc.to_string exn}
