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
   operation and go on from the call's checkpoint, which is right when
   a restart is what ended the child: the Owner is stopping. A server stop
   leaves the call Active because Core does not close a journal the host
   stopped ([Keeper_owner_signals.is_server_stop]). Closing it is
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
  | Child_stopped_by_owner ->
    if owner_stopping then Leave_active_call_for_restart else Close_active_call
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

let settleable_batch store =
  let open Result.Syntax in
  let* running = Keeper_chat_operation_store.running_operation_id store in
  match running with
  | None -> Ok []
  | Some operation_id ->
    let* native_call = Keeper_chat_native_call.direct_native_call store ~operation_id in
    (match native_call with
     | Keeper_native_call.No_native_call
     | Keeper_native_call.Goes_on _
     | Keeper_native_call.Terminal_unacknowledged
         (_, { Agent_core.Agent.recovery = Agent_core.Agent.Retire; _ }) ->
       Keeper_chat_operation_store.batch_operations store ~operation_id
     | Keeper_native_call.Active _
     | Keeper_native_call.Terminal_unacknowledged
         ( _
         , { Agent_core.Agent.recovery =
               Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown
           ; _
           } ) -> Ok [])
;;

type settleable =
  { batch : Chat_operation.t list
  ; send : Keeper_answer_send.t
  }

let settleable store =
  let open Result.Syntax in
  let* batch = settleable_batch store in
  match batch with
  | [] -> Ok None
  | (ran : Chat_operation.t) :: _ ->
    let+ send = Keeper_chat_answer_send.state store ~operation_id:ran.operation_id in
    Some { batch; send }
;;

type told =
  | Answered of { outcome_ref : string }
  | Delivery_unknown of Chat_operation.failure

let delivery_unknown ~outcome_ref detail =
  Some
    (Delivery_unknown
       { kind = Chat_operation.Delivery_failed
       ; detail
       ; issue = Some Connector_laws.Check_effect
       ; outcome_ref
       })
;;

(* An outside channel cannot be asked whether it has a message, so only the
   record says how far the send came. *)
let told ~stored_answer { batch; send } =
  match send with
  | Keeper_answer_send.Not_begun ->
    Option.map (fun outcome_ref -> Answered { outcome_ref }) (stored_answer batch)
  | Keeper_answer_send.Confirmed { turn_ref = Some outcome_ref } -> Some (Answered { outcome_ref })
  | Keeper_answer_send.Confirmed { turn_ref = None } ->
    delivery_unknown ~outcome_ref:None
      "the channel took the reply, but its record does not name the turn it is from"
  | Keeper_answer_send.Begun { turn_ref } ->
    delivery_unknown ~outcome_ref:turn_ref
      "the reply began to go out and nothing recorded how that ended: it may have \
       arrived, so it is not sent again; the conversation keeps its text"
;;

let settle_told store ~keeper_name ~stored_answer ~now =
  let open Result.Syntax in
  let run = Keeper_operation_inventory.run_operation_store in
  let settle ~operation_id = function
    | Answered { outcome_ref } ->
      Keeper_chat_operation_settlement.succeed_running store ~now ~operation_id ~outcome_ref
    | Delivery_unknown { kind; detail; outcome_ref; issue } ->
      Keeper_chat_operation_settlement.fail_running ?issue store ~now ~operation_id ~kind ~detail
        ~outcome_ref
  in
  let* found = run ~label:"read running Keeper chat batch" (fun () -> settleable store) in
  match Option.bind found (fun found -> Option.map (fun told -> found.batch, told) (told ~stored_answer found)) with
  | None | Some ([], _) -> Ok []
  | Some ((ran :: _), told) ->
    let operation_id = ran.operation_id in
    (match run ~label:"settle told Keeper chat operation" (fun () -> settle ~operation_id told) with
     | Ok settled ->
       Log.Keeper.info ~keeper_name "chat operation %s: %s" (Operation_id.to_string operation_id)
         (match told with
          | Answered _ -> "its answer was already given; settled as succeeded"
          | Delivery_unknown { detail; _ } -> detail);
       Ok [ settled ]
     | Error (Keeper_chat_operation_store.Store_unavailable _ as fault) -> Error fault
     (* [Integrity_error] is also how the store refuses a settlement that the
        execution's phase does not admit. The settlement that runs next reads
        the same rows and reports the ones that are damaged. *)
     | Error
         (( Keeper_chat_operation_store.Invalid_input _ | Unknown_operation _ | Not_queued _
          | Not_running _ | Idempotency_conflict _ | Integrity_error _
          | Native_call_unsettled ) as refusal) ->
       Log.Keeper.error ~keeper_name "told chat operation %s cannot be settled: %s"
         (Operation_id.to_string operation_id)
         (Keeper_chat_operation_store.error_to_string refusal);
       Ok [])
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
