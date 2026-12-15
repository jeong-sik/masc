module State = Keeper_event_queue_state
module Id = Keeper_event_queue_operation_id
module Law = Keeper_queue_operation_laws

let outgoing keeper_name from_keeper to_keeper =
  Keeper_event_queue_transition_laws.TransferOwner.accepts String.equal
    Outgoing keeper_name from_keeper to_keeper

let cancellation ~keeper_name id exact =
  let who = Id.issuer ~keeper_name id in
  Law.accepts who Cancel (who = Scheduled && exact ())

let completion ~keeper_name id admitted_revision source_ref =
  let who = Id.issuer ~keeper_name id in
  Law.accepts who Complete
    (who = Turn && String.equal id (Id.turn ~admitted_revision ~source_ref:(source_ref ())))

let transfer ~keeper_name id from_keeper to_keeper =
  outgoing keeper_name from_keeper to_keeper
  && Law.accepts (Id.issuer ~keeper_name id) Transfer false

let intrinsic ~keeper_name id =
  Law.accepts (Id.issuer ~keeper_name id) Acknowledge false

let receipt ~keeper_name (row : State.transition_receipt) =
  match row.transition with
  | Cancel_accepted c ->
    cancellation ~keeper_name c.operator_operation_id (fun () ->
      State.is_schedule_cancel_cancellation ~keeper_name c)
  | Transfer_accepted t ->
    transfer ~keeper_name t.operator_operation_id t.from_keeper t.to_keeper
  | Ack_source_terminal a ->
    match a.source_receipt with
    | Turn_completed ->
      completion ~keeper_name a.operator_operation_id a.source_incarnation
        (fun () -> State.source_snapshot_ref a.source)
    | Fusion_terminal _ | Hitl_terminal _ -> intrinsic ~keeper_name a.operator_operation_id

let witness ~keeper_name (w : State.projected_disposition_witness) =
  let id = w.operator_operation_id in
  match w.kind with
  | Projected_cancel _ ->
    cancellation ~keeper_name id (fun () ->
      w.source_kind = Source_schedule_due
      && String.equal id (Id.schedule ~keeper_name ~admitted_revision:w.source_incarnation
                            ~source_ref:w.source_ref))
  | Projected_transfer {from_keeper; to_keeper; _} ->
    transfer ~keeper_name id from_keeper to_keeper
  | Projected_turn_completed ->
    completion ~keeper_name id w.source_incarnation (fun () -> w.source_ref)
  | Projected_fusion_terminal | Projected_hitl_terminal -> intrinsic ~keeper_name id

(* The queue checks authority before accepting or restoring a receipt.
   Only an external operation has a caller that can retry it by id. *)
let keep ~keeper_name (row : State.transition_receipt) =
  let id = match row.transition with
    | Cancel_accepted c -> c.operator_operation_id
    | Transfer_accepted t -> t.operator_operation_id
    | Ack_source_terminal a -> a.operator_operation_id
  in
  Law.keep (Id.issuer ~keeper_name id)

let same_witness (left : State.projected_disposition_witness) right =
  left = right
  && Keeper_event_queue_time.same_clock left.source_arrived_at right.source_arrived_at
  && Keeper_event_queue_time.same_clock left.applied_at right.applied_at

let matches_witness witness receipt =
  match State.durable_of_projected_receipt receipt with
  | Projected_witness derived ->
    Keeper_event_queue_time.finite (State.transition_source receipt.transition)
    && same_witness witness derived
  | Current_receipt _ -> false
