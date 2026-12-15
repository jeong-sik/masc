module State = Keeper_event_queue_state
module Law = Keeper_compact_cancellation_laws

type t = (string, int64) Law.request

let request ~operator_operation_id ~source_ref ~source_incarnation ~reason : t =
  { operation = operator_operation_id; source = source_ref; incarnation = source_incarnation; reason }

let current candidate (recorded : State.accepted_cancellation) =
  let original =
    request ~operator_operation_id:recorded.operator_operation_id
      ~source_ref:(State.source_snapshot_ref recorded.source)
      ~source_incarnation:recorded.source_incarnation ~reason:recorded.reason
  in
  Keeper_event_queue_time.finite recorded.source
  && Law.current String.equal Int64.equal original candidate

let transition_digest (r : t) =
  Keeper_event_queue_transition_reference.cancellation
    ~source_ref:r.source ~source_incarnation:r.incarnation
    ~operator_operation_id:r.operation ~reason:r.reason

let compact candidate (witness : State.projected_disposition_witness) =
  match witness.kind with
  | Projected_cancel { reason_ref } ->
    let evidence : (string, int64) Law.evidence =
      { operation_id = witness.operator_operation_id
      ; source_ref = witness.source_ref
      ; admitted = witness.source_incarnation
      ; reason_ref
      ; transition_ref = witness.transition_ref
      }
    in
    Law.compact String.equal Int64.equal State.disposition_reason_ref
      transition_digest evidence candidate
  | Projected_transfer _ | Projected_fusion_terminal
  | Projected_hitl_terminal | Projected_turn_completed -> false
