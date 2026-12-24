module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Command = Keeper_owner_command
module Handle = Keeper_owner_handle
module Store = Keeper_owner_store

(* What a stop finds when it names the slot's occupant. *)
type interrupt_resolution =
  | Interrupt_now of (unit -> unit)
  | Interrupt_settling
  | Interrupt_maintenance_running
  | Interrupt_held_by_autonomous_turn
  | Interrupt_not_current

(* Both names are compared against Owner state only. The token is the
   one minted with the slot, so it lives exactly as long as the child
   does; the inner agent switch a turn registers in [Keeper_registry]
   ends earlier and cannot serve as a stop handle. The cancel
   capability is the child's own switch: failing it reaches every
   request and delivery fiber the child forked, and the child's real
   teardown releases the slot.

   [Fiber.fork] runs the child body before the loop resumes (Eio 1.3:
   "fn runs immediately, without switching to any other fiber first")
   and that body publishes [child_cancel] first. So a held slot with
   an empty [child_cancel] means the execution has already returned
   and only its durable settle is pending. Both names are checked
   against the slot itself, so a durable projection that outlives a
   released slot (a failed settle) cannot keep answering "settling".

   A maintenance run holds the slot for an internal transaction
   whose caller expects a value or a typed error, not an operator
   cancellation; a chat stop names it and cancels nothing.

   A chat operation id names the child of the [Chat_operation] lane
   that claimed it. The durable running id can outlive that child (a
   refused settle leaves the row Running after the slot is released),
   and an autonomous cycle may then hold the slot. [~autonomous_ok]
   is false for an operation id, so that cycle is reported as
   [Interrupt_held_by_autonomous_turn] and is not cancelled. An
   observed-turn token names the slot's own occupant, so any
   non-maintenance lane may be its target. *)
let resolve_held (a : Actor.t) ~autonomous_ok holds =
  match Actor.turn_in_flight a with
  | None -> Interrupt_not_current
  | Some _ when not holds -> Interrupt_not_current
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Maintenance; _ } -> Interrupt_maintenance_running
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Autonomous; _ } when not autonomous_ok ->
    Interrupt_held_by_autonomous_turn
  | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Autonomous | Keeper_turn_slot.Chat_operation; _ } ->
    (match Atomic.get a.child_cancel with
     | Some cancel -> Interrupt_now cancel.interrupt
     | None -> Interrupt_settling)
;;

let execution_id (operation : Chat_operation.t) =
  match operation.batch_membership with
  | Some membership -> membership.execution_id
  | None -> operation.operation_id
;;

let exact_interrupt (a : Actor.t) = function
  | Keeper_turn_slot.Observed_turn { interrupt_token } ->
    Ok (resolve_held a ~autonomous_ok:true
      (match Actor.turn_in_flight a with
       | Some turn -> Keeper_interrupt_token.equal turn.Keeper_turn_slot.interrupt_token interrupt_token
       | None -> false))
  | Keeper_turn_slot.Direct_operation expected ->
    (* A member can observe Run_started before Batch_bound reaches its
       socket. Resolve only its immutable durable membership, never
       substitute whichever operation happens to be running. *)
    Store.read a ~label:"resolve exact interrupt execution" (fun store ->
      Keeper_chat_operation_store.get store expected)
    |> Result.map (function
      | None -> Interrupt_not_current
      | Some operation ->
        resolve_held a ~autonomous_ok:false
          (match Actor.running_operation_id a with
           | Some running -> Operation_id.equal running (execution_id operation)
           | None -> false))
;;

let not_current a =
  Keeper_turn_slot.Operation_not_current { running_operation_id = Actor.running_operation_id a }
;;

(* Signals an interrupt that can be delivered now, and names what stands in the
   way of any other. *)
let deliver a = function
  | Interrupt_not_current -> not_current a
  | Interrupt_settling -> Keeper_turn_slot.Operation_settling
  | Interrupt_maintenance_running -> Keeper_turn_slot.Operation_maintenance_running
  | Interrupt_held_by_autonomous_turn -> Keeper_turn_slot.Operation_slot_held_by_autonomous_turn
  | Interrupt_now interrupt -> Keeper_turn_slot.signal_interrupt interrupt
;;

let signal_exact a target =
  match exact_interrupt a target with
  | Error error -> Keeper_turn_slot.Operation_interrupt_failed (Keeper_owner_error.error_to_string error)
  | Ok resolution -> deliver a resolution
;;

(* A named operation that has not started can still be stopped before it does,
   by whoever holds the current control token while nothing runs. *)
let stops_pending_admission (a : Actor.t) target ~expected_control_token =
  match target, expected_control_token with
  | Keeper_turn_slot.Direct_operation operation_id, Some token
    when String.equal token (Handle.chat_control_token a.owner)
      && Option.is_none (Actor.turn_in_flight a)
      && Option.is_none (Actor.running_operation_id a) ->
    Store.read a ~label:"authorize exact pending admission stop" (fun store ->
      Keeper_chat_operation_store.get store operation_id)
    |> Result.map (function
      | None | Some {Chat_operation.state = Queued; _} -> true
      | Some {Chat_operation.state = (Running _ | Succeeded _ | Failed _ | Cancelled _); _} -> false)
  | (Keeper_turn_slot.Observed_turn _ | Keeper_turn_slot.Direct_operation _), (Some _ | None) -> Ok false
;;

let pause_and_interrupt (a : Actor.t) ~target ~expected_control_token =
  Actor.unless_leaving a (fun () ->
    let open Result.Syntax in
    let token () = Handle.chat_control_token a.owner in
    let* interrupt = exact_interrupt a target in
    match interrupt with
    | Interrupt_not_current ->
      let+ pending = stops_pending_admission a target ~expected_control_token in
      if pending
      then (
        Handle.invalidate_chat_control a.owner;
        Keeper_turn_slot.Pending_admission_paused, token ())
      else (Keeper_turn_slot.Interrupt_result (not_current a), token ())
    | Interrupt_now _ | Interrupt_settling | Interrupt_maintenance_running
    | Interrupt_held_by_autonomous_turn ->
      Handle.invalidate_chat_control a.owner;
      let result = Keeper_turn_slot.Interrupt_result (deliver a interrupt) in
      Ok (result, token ()))
;;

(* A queue cancel settles its batch with no child, so no execution
   settlement reaches the runner. The batch is read back as the cancel
   committed it and handed to the runner before the cancel answers. A read or
   hook that fails is logged: the Cancelled rows stand, and the response's
   heartbeat or a reattach still sends the run's end from them. *)
let project_queued_cancellation (a : Actor.t) operation_id =
  match a.operation_runner with
  | None -> ()
  | Some runner ->
    let keeper_name = Actor.keeper_name a in
    let log_pending detail =
      Log.Keeper.error ~keeper_name
        "chat operation cancellation projection pending operation=%s: %s"
        (Operation_id.to_string operation_id) detail in
    (match
       Store.run a ~label:"read cancelled queue batch" (fun store ->
         Keeper_chat_operation_store.batch_operations store ~operation_id)
       |> Result.map_error (Store.record_error a)
     with
     | Error error -> log_pending (Keeper_owner_error.error_to_string error)
     | Ok operations ->
       (try runner.Keeper_operation_runner.on_queued_operation_cancelled ~keeper_name ~operations with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> log_pending ("projection raised: " ^ Printexc.to_string exn)))
;;

let commit_cancel (a : Actor.t) operation_id store =
  Keeper_chat_operation_settlement.cancel_queued store ~now:(a.now ()) ~operation_id
;;

let cancel_now a operation_id =
  let response = Store.write a ~label:"cancel queued Keeper chat operation" (commit_cancel a operation_id) in
  if Result.is_ok response then project_queued_cancellation a operation_id;
  response
;;

let after_child (a : Actor.t) finish = a.cancels_after_child <- finish :: a.cancels_after_child

let waits_for_publishing_child (a : Actor.t) operation_id =
  match a.publishing_chat_operation with
  | None -> Ok false
  | Some child_operation_id ->
    Store.read a ~label:"read queue cancellation target" (fun store ->
      Keeper_chat_operation_store.get store operation_id)
    |> Result.map (function
      | Some ({ Chat_operation.state = Queued; _ } as operation) ->
        Operation_id.equal child_operation_id (execution_id operation)
      | Some { state = Running _ | Succeeded _ | Failed _ | Cancelled _; _ }
      | None -> false)
;;

let cancel_queued a operation_id ~answer =
  match Actor.unless_stopping a (fun () -> waits_for_publishing_child a operation_id) with
  | Ok true -> after_child a (fun () -> answer (cancel_now a operation_id))
  | Ok false -> answer (cancel_now a operation_id)
  | Error error -> answer (Error error)
;;

type 'a stop_effect =
  | Performed of 'a
  | Permission_lost
  | Permission_uncertain of string

let stop_effect authorize action =
  match authorize () with
  | Ok true -> Result.map (fun result -> Performed result) (action ())
  | Ok false -> Ok Permission_lost
  | Error detail -> Ok (Permission_uncertain detail)
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Ok (Permission_uncertain (Printexc.to_string exn))
;;

(* Check on the store worker, after recovery and worker handoff. A
   refused check commits nothing and publishes no inventory change. *)
let stop_queued a ~authorize operation_id =
  let open Result.Syntax in
  let* () = Store.recover a in
  match Store.run a ~label:"stop queued chat execution" (fun store ->
    stop_effect authorize (fun () -> commit_cancel a operation_id store)) with
  | Ok (Permission_lost | Permission_uncertain _ as refusal) -> Ok refusal
  | (Ok (Performed _) | Error _) as result ->
    let* action = Store.finish_write a result in
    project_queued_cancellation a operation_id;
    Ok action
;;

(* Only the Owner claims or defers work. Read both sides in one drain step
   so a running execution cannot slip back behind a queue cursor. A frozen
   batch shares one settlement, including after a retry. *)
let stop_targets a ~matches =
  let open Result.Syntax in
  let* () = Store.recover a in
  Store.read a ~label:"select shared chat executions to stop" (fun store ->
    let accepts (operation : Chat_operation.t) = matches operation.source in
    let shared_target operation_id =
      let* members = Keeper_chat_operation_store.batch_operations store ~operation_id in
      match members with
      | [] -> Error (Keeper_chat_operation_store.Integrity_error "empty chat execution")
      | _ :: _ -> Ok (List.for_all accepts members)
    in
    let rec collect found = function
      | [] -> Ok found
      | (operation : Chat_operation.t) :: rest ->
        let* target =
          match operation.batch_membership with
          | None -> Ok (accepts operation)
          | Some _ -> shared_target operation.operation_id
        in
        collect (if target then operation.operation_id :: found else found) rest
    in
    let rec queued after_sequence found =
      let* page = Keeper_chat_operation_queue.list_queued store ~after_sequence ~limit:100 in
      let* found = collect found page in
      match List.rev page with
      | [] -> Ok (List.rev found)
      | last :: _ -> queued (Some last.sequence) found
    in
    let* queued = queued None [] in
    let* inventory = Keeper_chat_operation_store.inventory store in
    match inventory.running_operation_id with
    | None -> Ok (queued, None)
    | Some id ->
      let* target = shared_target id in
      Ok (queued, if target then Some id else None))
;;

let finish_stop a ~authorize ~interrupted ~cancelled operation_id =
  let open Result.Syntax in
  let* operation = Store.read a ~label:"check chat execution after stop" (fun store ->
    Keeper_chat_operation_store.get store operation_id) in
  let stopped cancelled = Command.Stopped_operations { interrupted; cancelled } in
  match operation with
  | Some { Chat_operation.state = Queued; _ } ->
    let* action = stop_queued a ~authorize operation_id in
    Ok (match action with
      | Performed _ -> stopped (cancelled + 1)
      | Permission_lost -> stopped cancelled
      | Permission_uncertain detail -> Command.Stop_unconfirmed detail)
  | Some { state = Succeeded _ | Failed _ | Cancelled _; _ } -> Ok (stopped cancelled)
  | Some { state = Running _; _ } | None ->
    Ok (Command.Stop_unconfirmed "chat execution did not settle after stop")
;;

let await_publisher (a : Actor.t) ~authorize ~interrupted ~cancelled operation_id =
  let settled, resolve = Eio.Promise.create () in
  after_child a (fun () ->
    Eio.Promise.resolve resolve (finish_stop a ~authorize ~interrupted ~cancelled operation_id));
  Command.After_child { settled; owner_closed = a.owner.closed_p }
;;

let stop_matching (a : Actor.t) ~matches ~authorize =
  let open Result.Syntax in
  let* queued, running = stop_targets a ~matches in
  let stopped cancelled = Command.Decided (Command.Stopped_operations { interrupted = false; cancelled }) in
  let uncertain detail = Command.Decided (Command.Stop_unconfirmed detail) in
  let publishing id = Option.equal Operation_id.equal a.publishing_chat_operation (Some id) in
  let stop_running cancelled id =
    let* current = exact_interrupt a (Keeper_turn_slot.Direct_operation id) in
    match current with
    | Interrupt_now interrupt when publishing id ->
      (match stop_effect authorize (fun () -> Keeper_turn_slot.send_interrupt interrupt) with
       | Ok (Performed ()) ->
         Handle.invalidate_chat_control a.owner;
         Ok (await_publisher a ~authorize ~interrupted:true ~cancelled id)
       | Ok Permission_lost -> Ok (stopped cancelled)
       | Ok (Permission_uncertain detail) | Error detail -> Ok (uncertain detail))
    | Interrupt_settling when publishing id ->
      Ok (await_publisher a ~authorize ~interrupted:false ~cancelled id)
    | Interrupt_not_current | Interrupt_maintenance_running
    | Interrupt_held_by_autonomous_turn | Interrupt_now _ | Interrupt_settling ->
      Ok (uncertain "running chat execution has no matching publisher")
  in
  (* A publishing child can already have committed its deferral. It
     still owns the slot and is the only possible deferred cancel. *)
  let rec cancel cancelled deferred = function
    | [] ->
      (match running, deferred with
       | Some id, None -> stop_running cancelled id
       | None, Some id -> Ok (await_publisher a ~authorize ~interrupted:false ~cancelled id)
       | None, None -> Ok (stopped cancelled)
       | Some _, Some _ -> Ok (uncertain "conflicting chat execution owners"))
    | id :: rest when publishing id -> cancel cancelled (Some id) rest
    | id :: rest ->
      let* action = stop_queued a ~authorize id in
      match action with
      | Performed _ -> cancel (cancelled + 1) deferred rest
      | Permission_lost -> Ok (stopped cancelled)
      | Permission_uncertain detail -> Ok (uncertain detail)
  in
  cancel 0 None queued
;;
