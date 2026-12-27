module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id

type operation_execution =
  | Operation_deferred
  | Operation_succeeded of { outcome_ref : string }
  | Operation_handed_over of { outcome_ref : string }
  | Operation_failed of Chat_operation.failure

type operation_executor =
  sw:Eio.Switch.t ->
  keeper_name:string ->
  claim:(unit -> (Chat_operation.t option, Keeper_owner_error.error) result) ->
  operation_execution

type operation_runner =
  { ready : keeper_name:string -> bool
  ; execute : operation_executor
  ; on_execution_settled :
      keeper_name:string ->
      claimed_operation_id:Chat_operation.Operation_id.t option ->
      operations:Chat_operation.t list ->
      execution:operation_execution ->
      unit
  ; on_queued_operation_cancelled :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  ; on_interrupted_by_restart :
      keeper_name:string -> operations:Chat_operation.t list -> unit
  }

(* How an operation child ended, as far as the Owner can tell without asking
   the runner. The runner reports [operation_execution]; this records what the
   Owner itself did to the child. *)
type child_end =
  | Child_returned
  | Child_interrupted_by_operator
  | Child_stopped_by_owner
  | Child_raised

(* What the Owner found when a child ended with its native call possibly open. *)
type native_call_at_settlement =
  | Native_call_settleable
  | Native_call_effect_unknown
  | Native_call_left_for_restart_recovery
  | Native_call_closed_without_disposition

(* What to do with a native call that is still Active when its child ended. *)
type active_native_call_policy =
  | Close_active_call
  | Leave_active_call_for_restart

let native_call_unknown_effect_success_detail =
  "turn reported success, but its native call has an unknown effect; recorded as failed"
;;

(* An Active call has two futures. Leaving it lets the next process requeue the
   operation and resume the same call from its checkpoint, which is right when
   a restart is what ended the child: the Owner is stopping. Closing it is
   permanent and records an unknown effect. Any other failure closes it: no
   restart is coming to resume the call in this process, and a Running row
   with no child would hold the Keeper's queue until one did. That holds
   whether or not this process bound the call, so a claim that could not open
   an inherited call closes it too, and an operation lost to a momentary
   failure stays lost (operator decision, RFC
   restart-resumes-running-chat-operations 4.3). An operator interrupt is a
   permanent cancel, so it closes even on a stopping Owner. A deferral is
   settled without consulting this policy. Each failure kind is listed so that
   a new one has to take a side. *)
let active_native_call_policy ~owner_stopping ~ended execution =
  match ended with
  | Child_interrupted_by_operator | Child_raised -> Close_active_call
  | Child_stopped_by_owner -> Leave_active_call_for_restart
  | Child_returned ->
    (match execution with
     | Operation_succeeded _ | Operation_handed_over _ -> Close_active_call
     | Operation_deferred -> Leave_active_call_for_restart
     | Operation_failed { kind; _ } ->
       (match kind with
        | Chat_operation.Turn_cancelled
        | Chat_operation.Interrupted_by_restart
        | Chat_operation.Turn_exception
        | Chat_operation.Store_unavailable
        | Chat_operation.No_queued_operation
        | Chat_operation.Invalid_input
        | Chat_operation.Turn_invariant
        | Chat_operation.Delivery_failed ->
          if owner_stopping then Leave_active_call_for_restart else Close_active_call))
;;

(* A restart settles the turns it cut off with no child, so no execution
   settlement reaches the runner. Only what this settlement failed goes to
   it: {!failed_operations_at_start} holds every Failed row, and a runner
   that calls out once per row would repeat them on every start. A hook that
   raises is logged; the Failed rows stand. *)
let project_interrupted_by_restart ~operation_runner ~keeper_name operations =
  match operation_runner, operations with
  | None, _ | Some _, [] -> ()
  | Some runner, _ :: _ ->
    (try runner.on_interrupted_by_restart ~keeper_name ~operations with
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Keeper.error ~keeper_name "restart interruption projection raised: %s"
         (Printexc.to_string exn))
;;

(* At start the read-back runs only for a runner, outside the startup reads:
   a projection that cannot read its batches is logged, and the Owner still
   starts on the Failed rows the settlement committed. *)
let project_interrupted_at_start ~operation_runner ~keeper_name operation_store interrupted =
  match operation_runner, interrupted with
  | None, _ | Some _, [] -> ()
  | Some _, _ :: _ ->
    (match
       Keeper_operation_inventory.run_operation_store ~label:"read restart-interrupted batches" (fun () ->
         Keeper_operation_inventory.interrupted_batches operation_store interrupted)
     with
     | Error error ->
       Log.Keeper.error ~keeper_name "restart interruption projection pending: %s"
         (Keeper_owner_error.error_to_string (Keeper_owner_error.owner_error_of_operation_error error))
     | Ok operations -> project_interrupted_by_restart ~operation_runner ~keeper_name operations)
;;

let accepted_execution (operation : Chat_operation.t) =
  match operation.state with
  | Failed { failure; _ } -> Some (Operation_failed failure)
  | Succeeded { outcome_ref; _ } -> Some (Operation_succeeded { outcome_ref })
  | Queued | Cancelled _ -> Some Operation_deferred
  | Running _ -> None
;;

(* The row of a handed-over request says [Succeeded]. That a next turn has to
   take its decision is what the child of this settlement reported. *)
let settled_execution ~reported operation =
  match accepted_execution operation, reported with
  | Some (Operation_succeeded accepted), Operation_handed_over handed
    when String.equal accepted.outcome_ref handed.outcome_ref -> Some reported
  | accepted, (Operation_handed_over _ | Operation_succeeded _ | Operation_deferred | Operation_failed _) ->
    accepted
;;

type answer_place =
  | Empty
  | Answered of
      { outcome_ref : string
      ; tell_the_asker : unit -> (unit, string) result
      }
  | Not_an_answer

(* A call that is still open, or whose effect nobody knows, refuses a success. *)
let admits_success = function
  | Keeper_native_call.No_native_call
  | Keeper_native_call.Terminal_unacknowledged
      (_, { Agent_core.Agent.recovery = Agent_core.Agent.Retire; _ }) -> true
  | Keeper_native_call.Active _
  | Keeper_native_call.Terminal_unacknowledged
      ( _
      , { Agent_core.Agent.recovery =
            Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown
        ; _
        } ) -> false
;;

(* The journal of an open call is not read here. What the call did is unknown
   to this start, and the request is over either way. *)
let fail_concluded store ~cause ~now (ran : Chat_operation.t) native_call =
  let open Result.Syntax in
  let* () =
    match native_call with
    | Keeper_native_call.No_native_call | Keeper_native_call.Terminal_unacknowledged _ -> Ok ()
    | Keeper_native_call.Active call ->
      Keeper_chat_native_call.update_direct_native_call store ~now ~operation_id:ran.operation_id
        ~execution_digest:ran.execution_digest
        (Keeper_native_call.Terminal
           { call_id = call.Keeper_native_call.call_id
           ; disposition = Keeper_native_call.unknown_effect_disposition
           })
  in
  let kind, detail = Keeper_chat_operation_settlement.running_settlement_failure cause in
  Keeper_chat_operation_settlement.fail_running store ~now ~operation_id:ran.operation_id
    ~kind ~detail ~outcome_ref:None
;;

let settle_concluded store ~keeper_name ~stored_answer ~cause ~now =
  let open Result.Syntax in
  let run = Keeper_operation_inventory.run_operation_store in
  let* left =
    run ~label:"read running Keeper chat batch" (fun () ->
      let* running = Keeper_chat_operation_store.running_operation_id store in
      match running with
      | None -> Ok None
      | Some operation_id ->
        let* batch = Keeper_chat_operation_store.batch_operations store ~operation_id in
        let+ native_call = Keeper_chat_native_call.direct_native_call store ~operation_id in
        Some (batch, native_call))
  in
  match left with
  | None | Some ([], _) -> Ok []
  | Some (((ran : Chat_operation.t) :: _ as batch), native_call) ->
    let id = Operation_id.to_string ran.operation_id in
    let fail () =
      let+ failed =
        run ~label:"fail concluded Keeper chat operation" (fun () ->
          fail_concluded store ~cause ~now ran native_call)
      in
      Log.Keeper.info ~keeper_name
        "the conversation already concludes chat operation %s without an answer; settled as failed" id;
      [ failed ]
    in
    (match stored_answer batch with
     | Empty -> Ok []
     | Not_an_answer -> fail ()
     | Answered _ when not (admits_success native_call) -> fail ()
     | Answered { outcome_ref; tell_the_asker } ->
       (match tell_the_asker () with
        | Error detail ->
          Log.Keeper.error ~keeper_name
            "the Keeper that asked cannot be told the answer of chat operation %s: %s" id detail;
          fail ()
        | Ok () ->
          (match
             run ~label:"succeed answered Keeper chat operation" (fun () ->
               Keeper_chat_operation_settlement.succeed_running store
                 ~now ~operation_id:ran.operation_id ~outcome_ref)
           with
           | Ok (_ : Chat_operation.t) ->
             Log.Keeper.info ~keeper_name
               "chat operation %s had stored its answer; settled as succeeded" id;
             Ok []
           | Error (Keeper_chat_operation_store.Store_unavailable _ as fault) -> Error fault
           (* [Integrity_error] is also how the store refuses a success that the
              execution's phase does not admit. *)
           | Error
               (( Keeper_chat_operation_store.Invalid_input _ | Unknown_operation _ | Not_queued _
                | Not_running _ | Idempotency_conflict _ | Integrity_error _
                | Native_call_unsettled ) as refusal) ->
             Log.Keeper.error ~keeper_name
               "answered chat operation %s cannot be settled as succeeded: %s" id
               (Keeper_chat_operation_store.error_to_string refusal);
             fail ())))
;;

let read_pending_projection store operation_id =
  let open Result.Syntax in
  let* operations = Keeper_chat_operation_store.batch_operations store ~operation_id in
  match operations with
  | [] -> Error (Keeper_chat_operation_store.Integrity_error "recovery found an empty operation batch")
  | leader :: _ ->
    match accepted_execution leader with
    | Some (Operation_failed _ | Operation_succeeded _ | Operation_handed_over _ as execution) ->
      Ok (Some (operation_id, operations, execution))
    | Some Operation_deferred -> Ok None
    | None -> Error (Keeper_chat_operation_store.Integrity_error "operation still Running after recovery")
;;
