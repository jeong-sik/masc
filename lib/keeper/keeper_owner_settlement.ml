module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Handle = Keeper_owner_handle
module Runner = Keeper_operation_runner
module Store = Keeper_owner_store

(* A child can end while its native call is still Active. Core reports the
   terminal disposition itself, but not when the call is cancelled out from
   under it, and an Active call refuses every settlement. Reading the
   durable state decides: no call, or a call that already has a
   disposition, settles as before (an unknown-effect receipt can fail the
   operation but never complete it). For an Active call,
   [active_native_call_policy] says whether to leave it for the next
   process to resume or to close it. Closing records the conservative
   disposition: cancelled, with an operator repair required for the
   unknown effect, because the Owner cannot prove from here that no tool
   attempt is unsettled. *)
let settle_native_call (a : Actor.t) ~operation_id ~policy =
  Store.write a ~label:"close active native call" (fun store ->
    let open Result.Syntax in
    let* native_call = Keeper_chat_native_call.direct_native_call store ~operation_id in
    match native_call with
    | Keeper_native_call.No_native_call -> Ok Runner.Native_call_settleable
    | Keeper_native_call.Terminal_unacknowledged (_, disposition) ->
      (match disposition.Agent_core.Agent.recovery with
       | Agent_core.Agent.Retire -> Ok Runner.Native_call_settleable
       | Agent_core.Agent.Operator_repair_required
           Agent_core.Agent.Effect_outcome_unknown -> Ok Runner.Native_call_effect_unknown)
    | Keeper_native_call.Goes_on _ ->
      (match policy with
       | Runner.Leave_active_call_for_restart -> Ok Runner.Native_call_left_for_restart_recovery
       | Runner.Close_active_call -> Ok Runner.Native_call_settleable)
    | Keeper_native_call.Active call ->
      (match policy with
       | Runner.Leave_active_call_for_restart -> Ok Runner.Native_call_left_for_restart_recovery
       | Runner.Close_active_call ->
         let* operation = Keeper_chat_operation_store.get store operation_id in
         let* operation =
           match operation with
           | Some operation -> Ok operation
           | None -> Error (Keeper_chat_operation_store.Unknown_operation operation_id)
         in
         let* () =
           Keeper_chat_native_call.update_direct_native_call
             store
             ~now:(a.now ())
             ~operation_id
             ~execution_digest:operation.Chat_operation.execution_digest
             (Keeper_native_call.Terminal
                { call_id = call.Keeper_native_call.call_id
                ; disposition = Keeper_native_call.unknown_effect_disposition
                })
         in
         Ok Runner.Native_call_closed_without_disposition))
;;

(* A request cut before its dispatch has no call to leave open, but its record
   still says that it was not sent. A call that ended keeps its result in its
   journal, and one that failed keeps the checkpoint the next candidate would
   have gone on from. The next process goes on from each, whatever else went
   wrong while the stop took the child down. A child that returned its failure has
   already told it, and an operator's interrupt called the request off. *)
let left_for_next_process (a : Actor.t) ~operation_id ~ended =
  match ended with
  | Runner.Child_returned | Runner.Child_interrupted_by_operator -> Ok false
  | Runner.Child_stopped_by_owner | Runner.Child_raised when not (Actor.stopping a) -> Ok false
  | Runner.Child_stopped_by_owner | Runner.Child_raised ->
    Store.read a ~label:"read what a cut Keeper chat request left" (fun store ->
      Keeper_chat_native_call.goes_on_after_restart store ~operation_id)
;;

let fail_running (a : Actor.t) ~operation_id { Chat_operation.kind; detail; outcome_ref; issue } =
  Store.write a ~label:"fail running Keeper chat operation" (fun store ->
    Keeper_chat_operation_settlement.fail_running
      ?issue store
      ~now:(a.now ())
      ~operation_id
      ~kind
      ~detail
      ~outcome_ref)
  |> Result.map (fun (_ : Chat_operation.t) -> ())
;;

(* Not an error: the runner ended with a native call open, before its
   dispatch, or before the call's result was used, so the row stays Running and holds its queue slot
   until a restart resumes it. Say so instead of stopping quietly. *)
let left_for_restart a ~operation_id ~reported =
  Log.Keeper.warn ~keeper_name:(Actor.keeper_name a)
    "keeper_owner: operation %s left Running after a reported %s; restart will resume it"
    (Operation_id.to_string operation_id) reported;
  Ok ()
;;

(* A deferred operation is back in the queue with a continuation, or was
   cancelled there. *)
let confirm_deferred a ~operation_id =
  Store.read a ~label:"confirm deferred Keeper chat operation" (fun store ->
    match Keeper_chat_operation_store.get store operation_id with
    | Error error -> Error error
    | Ok None -> Error (Keeper_chat_operation_store.Unknown_operation operation_id)
    | Ok (Some operation) ->
      (match operation.state with
       | Chat_operation.Queued ->
         (* The first continuation this deferred operation still has,
            probed in a fixed order. Each probe drops its payload — the
            arm only asks whether any continuation exists, and the
            Integrity_error names the case where none does. *)
         let has read () = Result.map Option.is_some (read store ~operation_id) in
         let rec first_present = function
           | [] ->
             Error
               (Keeper_chat_operation_store.Integrity_error
                  "deferred operation has no continuation")
           | probe :: rest ->
             (match probe () with
              | Ok true -> Ok ()
              | Ok false -> first_present rest
              | Error error -> Error error)
         in
         first_present
           [ has Keeper_chat_checkpoint_wait.direct_checkpoint
           ; has Keeper_chat_retry_wait.direct_runtime_retry
           ; has Keeper_chat_gate_wait.direct_gate_state
           ; has Keeper_chat_gate_wait.direct_gate_binding
           ; has Keeper_chat_input_wait.direct_input_wait
           ; has Keeper_chat_retry_wait.direct_input_restart
           ]
       | Chat_operation.Cancelled _ -> Ok ()
       | Chat_operation.Running _ | Chat_operation.Succeeded _ | Chat_operation.Failed _ ->
         Error (Keeper_chat_operation_store.Integrity_error "deferred operation is not queued")))
;;

let settle_unfailed (a : Actor.t) ~write ~operation_id ~policy ~outcome_ref =
  Result.bind (settle_native_call a ~operation_id ~policy) (function
    | Runner.Native_call_left_for_restart_recovery ->
      left_for_restart a ~operation_id ~reported:"success"
    | Runner.Native_call_settleable ->
      let completed_at = a.now () in
      Store.write a ~label:"succeed running Keeper chat operation" (fun store ->
        write store ~now:completed_at ~operation_id ~outcome_ref)
      |> Result.map (fun (_ : Chat_operation.t) ->
           match Actor.turn_in_flight a with
           | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation; started_at; _ } ->
             let elapsed_ms = int_of_float (Float.max 0.0 (completed_at -. started_at) *. 1000.0) in
             Keeper_turn_broadcast.succeeded ~keeper_name:(Actor.keeper_name a) ~elapsed_ms
           | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Maintenance | Keeper_turn_slot.Autonomous; _ } | None -> ())
    | Runner.Native_call_effect_unknown | Runner.Native_call_closed_without_disposition ->
      (* The turn reported success, but its native call has an unknown
         effect. That cannot complete, so the claimed success is not
         recorded. *)
      fail_running a ~operation_id
        { kind = Chat_operation.Turn_invariant
        ; detail = Runner.native_call_unknown_effect_success_detail
        ; issue = None
        ; outcome_ref = Some outcome_ref
        })
;;

(* The preparation wait this very child asked for, when the store refused to
   write it: retry the write now. [Ok false] means there is no such wait. *)
let retain_refused_preparation (a : Actor.t) ~operation_id = function
  | None -> Ok false
  | Some (intent : Actor.preparation_wait_intent) ->
    (match Actor.turn_in_flight a, Keeper_internal_error.guidance_preparation_failure intent.preparation_failure with
     | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation; interrupt_token; _ }, Some detail
         when Operation_id.equal intent.preparation_operation operation_id
           && Keeper_interrupt_token.equal intent.preparation_child interrupt_token ->
       let open Result.Syntax in
       let* (_ : Chat_operation.t) =
         Store.run a ~label:"retain failed official preparation" (fun store ->
           Keeper_chat_preparation_wait.wait_direct_preparation store ~now:(a.now ())
             ~operation_id ~execution_digest:intent.preparation_digest
             ~observed:intent.preparation_checkpoint ~detail)
         |> Result.map_error (Store.record_error a)
       in
       (match a.operation_error with
        | Some (Actor.Operation_availability_failure _) -> a.operation_error <- None
        | Some (Actor.Operation_integrity_failure _) | None -> ());
       let* projection = Store.read_projection a in
       Handle.publish_operation_projection a.owner projection;
       Ok true
     | Some { Keeper_turn_slot.lane = Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Autonomous | Keeper_turn_slot.Maintenance; _ }, (Some _ | None)
     | None, (Some _ | None) -> Ok false)
;;

let settle_failed a ~operation_id ~policy ~ended ~preparation_wait failure =
  let open Result.Syntax in
  let* retained = retain_refused_preparation a ~operation_id preparation_wait in
  if retained
  then Ok ()
  else
    let* native_call = settle_native_call a ~operation_id ~policy in
    match native_call with
    | Runner.Native_call_left_for_restart_recovery ->
      left_for_restart a ~operation_id ~reported:"failure"
    | Runner.Native_call_settleable ->
      let* goes_on = left_for_next_process a ~operation_id ~ended in
      if goes_on
      then left_for_restart a ~operation_id ~reported:"failure"
      else fail_running a ~operation_id failure
    | Runner.Native_call_effect_unknown
    | Runner.Native_call_closed_without_disposition -> fail_running a ~operation_id failure
;;

(* The people asking may have the answer already, so neither this process nor
   the next goes on from here. *)
let settle_undelivered a ~operation_id ~policy failure =
  Result.bind (settle_native_call a ~operation_id ~policy) (function
    | Runner.Native_call_left_for_restart_recovery ->
      left_for_restart a ~operation_id ~reported:"unknown delivery"
    | Runner.Native_call_settleable
    | Runner.Native_call_effect_unknown
    | Runner.Native_call_closed_without_disposition -> fail_running a ~operation_id failure)
;;

(* A stop can reach the child after its turn stored the answer, or began to
   send it, and before the runner returned. No fiber of the child is left
   here, so the transcript and the operation's record say for good how far the
   answer came. *)
let told_before_stop (a : Actor.t) = function
  | Chat_operation.Interrupted_by_restart ->
    Store.read a ~label:"read interrupted Keeper chat batch" Runner.settleable
    |> Result.map (fun found -> Option.bind found (Runner.told ~stored_answer:a.stored_answer))
  | Chat_operation.Turn_cancelled
  | Chat_operation.Turn_exception
  | Chat_operation.Store_unavailable
  | Chat_operation.No_queued_operation
  | Chat_operation.Invalid_input
  | Chat_operation.Turn_invariant
  | Chat_operation.Delivery_failed -> Ok None
;;

let settle_execution (a : Actor.t) claimed_operation_id execution ~ended =
  let preparation_wait = a.unpersisted_preparation_wait in
  a.unpersisted_preparation_wait <- None;
  let policy =
    Runner.active_native_call_policy ~owner_stopping:(Actor.stopping a) ~ended execution
  in
  match claimed_operation_id, execution with
  | None, (Runner.Operation_deferred | Runner.Operation_succeeded _ | Runner.Operation_handed_over _ | Runner.Operation_failed _) -> Ok ()
  | Some operation_id, Runner.Operation_deferred -> confirm_deferred a ~operation_id
  | Some operation_id, Runner.Operation_succeeded { outcome_ref } ->
    settle_unfailed a ~write:Keeper_chat_operation_settlement.succeed_running
      ~operation_id ~policy ~outcome_ref
  | Some operation_id, Runner.Operation_handed_over { outcome_ref } ->
    settle_unfailed a ~write:Keeper_chat_operation_settlement.hand_over_running
      ~operation_id ~policy ~outcome_ref
  | Some operation_id, Runner.Operation_failed failure ->
    Result.bind (told_before_stop a failure.Chat_operation.kind) (function
      | Some (Runner.Answered { outcome_ref }) ->
        settle_unfailed a ~write:Keeper_chat_operation_settlement.succeed_running
          ~operation_id ~policy ~outcome_ref
      | Some (Runner.Delivery_unknown failure) -> settle_undelivered a ~operation_id ~policy failure
      | None -> settle_failed a ~operation_id ~policy ~ended ~preparation_wait failure)
;;

(* Hands the batch, as its settlement committed it, to the runner. *)
let project_settlement a ~claimed_operation_id execution =
  let operations = match claimed_operation_id with
    | None -> Ok []
    | Some operation_id ->
      Store.read a ~label:"read accepted batch settlement" (fun store ->
        Keeper_chat_operation_store.batch_operations store ~operation_id) in
  match operations with
  | Error error ->
    Store.remember_if_fenced a claimed_operation_id;
    Log.Keeper.error ~keeper_name:(Actor.keeper_name a)
      "chat operation projection pending: %s" (Keeper_owner_error.error_to_string error)
  | Ok operations ->
    let accepted = match operations with
      | [] -> Some execution
      | first :: _ -> Runner.settled_execution ~reported:execution first
    in
    Option.iter (Store.project_execution a ~claimed_operation_id ~operations) accepted
;;

let finish_chat_child (a : Actor.t) execution ~ended =
  let claimed_operation_id = a.publishing_chat_operation in
  (* The child ignores this result and the row stays Running, so
     a refused settlement is otherwise invisible until store
     recovery or the next boot settles it. *)
  match settle_execution a claimed_operation_id execution ~ended with
  | Ok () -> project_settlement a ~claimed_operation_id execution; Ok ()
  | Error error as refused ->
    Store.remember_if_fenced a claimed_operation_id;
    Log.Keeper.error ~keeper_name:(Actor.keeper_name a)
      "chat operation settlement refused operation=%s: %s"
      (match claimed_operation_id with
       | Some operation_id -> Operation_id.to_string operation_id
       | None -> "unclaimed")
      (Keeper_owner_error.error_to_string error);
    refused
;;

let finish_child (a : Actor.t) completion ~answer =
  let result =
    match completion with
    | Keeper_owner_command.Operation_child_finished { execution; ended } ->
      finish_chat_child a execution ~ended
    | Keeper_owner_command.Autonomous_child_finished { outcome; resolve } ->
      Eio.Promise.resolve resolve
        (Ok
           (match outcome with
            | Ok value -> Keeper_turn_slot.Autonomous_ran value
            | Error (exn, backtrace) -> Keeper_turn_slot.Autonomous_raised (exn, backtrace)));
      Ok ()
  in
  a.publishing_chat_operation <- None;
  let cancels = List.rev a.cancels_after_child in
  a.cancels_after_child <- [];
  List.iter (fun finish -> finish ()) cancels;
  Handle.publish_turn_in_flight a.owner None;
  answer result;
  let waiters = List.rev a.stopping_waiters @ List.rev a.shutdown_idle_waiters in
  a.stopping_waiters <- [];
  a.shutdown_idle_waiters <- [];
  List.iter (fun waiter -> Eio.Promise.resolve waiter result) waiters
;;
