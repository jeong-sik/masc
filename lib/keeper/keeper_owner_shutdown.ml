module Shutdown_id = Keeper_shutdown_types.Operation_id
module Actor = Keeper_owner_actor
module Handle = Keeper_owner_handle
module Slot = Keeper_owner_slot

(* Publishes the reservation, answers, then starts a turn: a parked autonomous
   turn hears a new reservation, and one that ended lets the next turn start. *)
let change (a : Actor.t) reservation ~answer response =
  Handle.publish_shutdown_operation_id a.owner reservation;
  answer (Ok response);
  Slot.start_next_turn a
;;

let reservation a operation_id =
  { Keeper_turn_slot.operation_id; in_flight = Actor.turn_in_flight a }
;;

let begin_ a operation_id ~answer =
  match Actor.shutdown_operation_id a with
  | None ->
    change a (Some operation_id) ~answer
      (Keeper_turn_slot.Shutdown_reserved (reservation a operation_id))
  | Some existing ->
    answer (Ok (Keeper_turn_slot.Shutdown_already_reserved (reservation a existing)))
;;

let rollback a operation_id ~answer =
  match Actor.shutdown_operation_id a with
  | None -> answer (Ok Keeper_turn_slot.Shutdown_not_reserved)
  | Some existing when Shutdown_id.equal existing operation_id ->
    change a None ~answer Keeper_turn_slot.Shutdown_rolled_back
  | Some existing -> answer (Ok (Keeper_turn_slot.Shutdown_reserved_by_other existing))
;;

let restore a operation_id ~answer =
  match Actor.shutdown_operation_id a with
  | None -> change a (Some operation_id) ~answer Keeper_turn_slot.Shutdown_restored
  | Some existing when Shutdown_id.equal existing operation_id ->
    answer (Ok Keeper_turn_slot.Shutdown_already_restored)
  | Some existing -> answer (Ok (Keeper_turn_slot.Shutdown_restore_conflict existing))
;;

let transition a ~from_operation_id ~to_operation_id ~answer =
  let current = Actor.shutdown_operation_id a in
  let response, next =
    match current, to_operation_id with
    | Some existing, _ when Shutdown_id.equal existing from_operation_id ->
      Keeper_turn_slot.Shutdown_transition_applied, to_operation_id
    | None, None -> Keeper_turn_slot.Shutdown_transition_already_applied, None
    | Some existing, Some successor when Shutdown_id.equal existing successor ->
      Keeper_turn_slot.Shutdown_transition_already_applied, current
    | None, Some successor -> Keeper_turn_slot.Shutdown_transition_applied, Some successor
    | Some existing, _ ->
      Keeper_turn_slot.Shutdown_transition_reserved_by_other existing, current
  in
  change a next ~answer response
;;

let await_idle (a : Actor.t) ~resolve =
  if Option.is_some (Actor.turn_in_flight a)
  then a.shutdown_idle_waiters <- resolve :: a.shutdown_idle_waiters
  else Eio.Promise.resolve resolve (Ok ())
;;

let begin_stopping (a : Actor.t) ~resolve =
  match Keeper_owner_store.commit_metadata a (Keeper_owner_reducer.begin_stopping a.state) with
  | Error error -> Eio.Promise.resolve resolve (Error error)
  | Ok () ->
    (* A parked autonomous turn hears that the Owner is stopping. *)
    Slot.start_next_turn a;
    if Option.is_some (Actor.turn_in_flight a)
    then (
      a.stopping_waiters <- resolve :: a.stopping_waiters;
      Option.iter
        (fun (cancel : Actor.child_cancel) ->
           try cancel.stop () with
           | Invalid_argument _ -> ())
        (Atomic.get a.child_cancel))
    else Eio.Promise.resolve resolve (Ok ())
;;
