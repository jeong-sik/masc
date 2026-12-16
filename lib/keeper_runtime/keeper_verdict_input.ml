module Q = Keeper_event_queue
module P = Keeper_event_queue_transition_laws.VerdictProducer

let blank value = String.equal "" (String.trim value)

let check (source : Q.stimulus) =
  let validate expected task_id verification_id authority producer =
    if not (String.equal source.post_id expected) then
      Error "verdict post does not match its payload"
    else if blank task_id || blank verification_id
         || not (Masc_domain.completion_authority_has_identity authority) then
      Error "incomplete Task verdict identity"
    else if P.admissible (Float.is_finite source.arrived_at) producer then Ok ()
    else Error "Task verdict has an invalid arrival time or an ambiguous producer"
  in
  match source.payload with
  | Q.Task_outcome row ->
    let raw = row.to_producer in
    validate (Q.task_outcome_post_id row) row.to_task_id row.to_verification_id
      row.to_authority (Some (P.classify String.equal "" raw (String.trim raw)))
  | Q.Completion_authority_rejected row ->
    if blank row.car_reason then Error "empty Task rejection reason"
    else validate (Q.completion_authority_rejection_post_id row)
        row.car_task_id row.car_verification_id row.car_authority None
  | Q.Board_signal _ | Q.Board_routing_pending _ | Q.Board_attention _ | Q.Bootstrap
  | Q.Tool_result_ready _ | Q.Fusion_completed _ | Q.Schedule_due _ | Q.Connector_attention _
  | Q.Hitl_resolved _ | Q.Ask_answered _ | Q.Task_cancelled _ | Q.Workspace_message _
  | Q.Delegate_completed _ | Q.Composition_completed _ | Q.Owned_job_completed _ | Q.Check_run_finished _ | Q.Fork_completed _
  | Q.Patchbay_event _ -> Ok ()
