module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Handle = Keeper_owner_handle
module Queue = Keeper_chat_operation_queue
module Slot = Keeper_owner_slot
module Store = Keeper_owner_store

let queued_count a = (Actor.inventory a).Keeper_operation_inventory.queued_count

let persist_turn (a : Actor.t) ~operation_id ~source ~input =
  let open Result.Syntax in
  let+ admission = Store.write a ~label:"submit Keeper chat operation" (fun store ->
    Queue.submit store ~now:(a.now ()) ~operation_id ~source ~input) in
  let operation, existing = match admission with
    | Queue.Accepted operation -> operation, false
    | Queue.Existing operation -> operation, true in
  { Keeper_operation_inventory.operation; existing; queued_count = queued_count a }
;;

module Admission = Keeper_fork_admission
module Inventory = Keeper_operation_inventory

type _ producer =
  | Ordinary : Inventory.operation_acceptance producer
  | Connector : Admission.offer option -> Inventory.connector_acceptance producer

(* An operation id identifies one occurrence across both stores. It says
   nothing about who can claim it. This mailbox is the single intake
   writer from the observation through the commit. *)
let admit (type response) (producer : response producer) (a : Actor.t)
    ~operation_id ~source ~input : (response, Keeper_owner_error.error) result =
  let open Result.Syntax in
  let request = match producer with
    | Ordinary -> Admission.Turn_only
    | Connector offer -> Admission.Native offer in
  let turn (acceptance : Inventory.operation_acceptance) : response =
    match producer with
    | Ordinary -> acceptance
    | Connector _ -> Inventory.Ordinary_turn acceptance in
  let* () = Store.recover a in
  let base_path = a.owner.base_path in
  let fork (receive : unit -> (Admission.receipt, Keeper_owner_error.error) result)
      : (response, Keeper_owner_error.error) result =
    match producer with
    | Ordinary ->
      Error (Keeper_owner_error.Operation_rejected
               (Keeper_chat_operation_store.Idempotency_conflict operation_id))
    | Connector _ ->
      let+ receipt = receive () in
      Inventory.Channel_fork receipt in
  let busy = Handle.busy a.owner in
  let* observed = Store.read a ~label:"locate original Keeper operation" (fun store ->
    Admission.observe ~base_path ~keeper:(Actor.keeper_name a)
      ~busy ~request ~operation_id ~source ~input store) in
  let* route = Admission.decide observed
    |> Result.map_error Keeper_owner_error.owner_error_of_operation_error in
  match route with
  | Admission.Journal_fault detail ->
    Log.Keeper.warn ~keeper_name:(Actor.keeper_name a) "Could not verify a request in %s (%s)"
      Keeper_fork_store.database_filename detail;
    Error (Keeper_owner_error.Store_fenced detail)
  | Queue -> Result.map turn (persist_turn a ~operation_id ~source ~input)
  | Existing operation ->
    Ok (turn { operation; existing = true; queued_count = queued_count a })
  | Reuse receipt -> fork (fun () -> Ok receipt)
  | Start candidate ->
    fork (fun () -> Admission.submit ~base_path ~meta:(Actor.meta a) candidate
      |> Result.map_error Keeper_owner_error.owner_error_of_operation_error)
;;

let submit a ~operation_id ~source ~input =
  Actor.unless_leaving a (fun () -> admit Ordinary a ~operation_id ~source ~input)
;;

let submit_connector a ~operation_id ~source ~input ~offer ~answer =
  let response = Actor.unless_leaving a (fun () ->
    admit (Connector offer) a ~operation_id ~source ~input) in
  answer response;
  match response with
  | Ok (Keeper_operation_inventory.Ordinary_turn _) -> Slot.start_next_turn a
  | Ok (Keeper_operation_inventory.Channel_fork _) | Error _ -> ()
;;

let submit_interactive (a : Actor.t) ~operation_id ~source ~input ~intent ~answer =
  let current =
    String.equal intent.Keeper_turn_slot.control_token (Handle.chat_control_token a.owner) in
  let permitted = current && Actor.turn_admission_open a in
  match submit a ~operation_id ~source ~input with
  | Error error -> answer (Error error)
  | Ok acceptance ->
    let outcome =
      if acceptance.Keeper_operation_inventory.existing then Keeper_turn_slot.Replayed
      else if not current then Keeper_turn_slot.Stale_control
      else if not permitted then Keeper_turn_slot.Paused
      else Keeper_turn_slot.Applied in
    let interrupt = match outcome with
      | Keeper_turn_slot.Applied ->
        Option.map (Keeper_owner_stops.signal_exact a) intent.Keeper_turn_slot.target
      | Keeper_turn_slot.Stale_control | Keeper_turn_slot.Paused | Keeper_turn_slot.Replayed -> None in
    (* A message that interrupted the running turn is the operator
       ending that turn for chat. One that interrupted nothing -- no
       target, or a target that is not the running turn, as the
       dashboard's Steer names its own queued message -- only joins
       the queue, which keeps its order. *)
    (match interrupt with
     | Some Keeper_turn_slot.Operation_interrupt_signalled ->
       a.contended_slot <- Keeper_scheduling_laws.Cs_operator_chose_chat
     | Some ( Keeper_turn_slot.Operation_not_current _ | Keeper_turn_slot.Operation_settling | Keeper_turn_slot.Operation_maintenance_running
            | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn | Keeper_turn_slot.Operation_interrupt_failed _ )
     | None -> ());
    let receipt =
      { Keeper_turn_slot.outcome
      ; chat_control_token = Handle.chat_control_token a.owner
      ; interrupt
      ; resumed = false
      } in
    answer (Ok (acceptance, receipt));
    Slot.start_next_turn a
;;

let run_next (a : Actor.t) ~operation_id ~observed ~priority_predecessors ~answer =
  if not (Actor.turn_admission_open a)
  then answer (Ok Keeper_turn_slot.Run_next_paused)
  else
    let prioritized = Actor.unless_leaving a (fun () ->
      let open Result.Syntax in
      let* now = Keeper_owner_retry_waits.queue_cutoff a in
      Store.write a ~label:"prioritize next Keeper operation" (fun store ->
        match priority_predecessors with
        | None -> Queue.move_queued_to_front store ~now ~operation_id
        | Some predecessors ->
          Queue.move_queued_priority_cohort_to_front store ~now ~operation_id ~predecessors)) in
    match prioritized with
    | Error error -> answer (Error error)
    | Ok (_ : Chat_operation.t) ->
      let signalled, interrupt_error =
        match Option.map (Keeper_owner_stops.signal_exact a) observed with
        | Some Keeper_turn_slot.Operation_interrupt_signalled -> true, None
        | Some (Keeper_turn_slot.Operation_interrupt_failed detail) -> false, Some detail
        | Some ( Keeper_turn_slot.Operation_not_current _ | Keeper_turn_slot.Operation_settling
               | Keeper_turn_slot.Operation_maintenance_running | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn )
        | None -> false, None in
      a.contended_slot <- Keeper_scheduling_laws.Cs_operator_chose_chat;
      answer (Ok (Keeper_turn_slot.Run_next_applied { signalled; interrupt_error }));
      Slot.start_next_turn a
;;

let edit a ~operation_id ~input =
  Actor.unless_stopping a (fun () ->
    Store.write a ~label:"edit queued Keeper chat operation" (fun store ->
      Queue.edit_queued store ~operation_id ~input))
;;

let move_to_end a operation_id =
  Actor.unless_stopping a (fun () ->
    let open Result.Syntax in
    let* now = Keeper_owner_retry_waits.queue_cutoff a in
    Store.write a ~label:"move queued Keeper chat operation to end" (fun store ->
      Queue.move_queued_to_end store ~now ~operation_id))
;;

let claim_next (a : Actor.t) caller =
  let response =
    Actor.unless_leaving a (fun () ->
      if not (Actor.turn_admission_open a && Slot.may_claim a caller)
      then Ok None
      else
        (* Another submission can reach the queue before the timer.
           Use one cutoff so a retry cannot become due between
           checking its live wait and selecting the next operation. *)
        let open Result.Syntax in
        let* now = Keeper_owner_retry_waits.queue_cutoff a in
        Store.write a ~label:"claim next Keeper chat operation" (fun store ->
          Queue.claim_next
            ~may_start:(Keeper_fork_order.may_start ~base_path:a.owner.base_path
              ~keeper:(Actor.keeper_name a) ~meta:(Actor.meta a) ~unavailable:ignore)
            ~batch:Keeper_chat_operation_batch.select
            store
            ~now))
  in
  (match caller, response with
   | Some _, Ok (Some operation) ->
     a.publishing_chat_operation <- Some operation.Chat_operation.operation_id
   | None, (Ok _ | Error _) | Some _, (Ok None | Error _) -> ());
  response
;;
