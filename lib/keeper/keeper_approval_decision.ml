module Decision_line = Keeper_scheduling_laws.Decision_line

(* A person calls a request off by taking it out of the queue or by stopping
   its turn. [Interrupted_by_restart] does not say that a person did. *)
let request_stage : Keeper_chat_operation.state -> Decision_line.stage = function
  | Keeper_chat_operation.Queued -> Decision_line.Stands
  | Keeper_chat_operation.Running _ -> Decision_line.Runs
  | Keeper_chat_operation.Cancelled _
  | Keeper_chat_operation.Failed
      { failure = { kind = Keeper_chat_operation.Turn_cancelled; _ }; _ } ->
    Decision_line.Called_off
  | Keeper_chat_operation.Succeeded _
  | Keeper_chat_operation.Failed
      { failure =
          { kind =
              ( Keeper_chat_operation.Interrupted_by_restart
              | Keeper_chat_operation.Turn_exception
              | Keeper_chat_operation.Store_unavailable
              | Keeper_chat_operation.No_queued_operation
              | Keeper_chat_operation.Invalid_input
              | Keeper_chat_operation.Turn_invariant
              | Keeper_chat_operation.Delivery_failed )
          ; _
          }
      ; _
      } -> Decision_line.Ended
;;

let owner ~approval_id request =
  let run (request : Keeper_chat_operation_inspection.request_approvals) =
    { Decision_line.at_stage = request_stage request.request_state
    ; names = List.mem approval_id request.approval_ids
    }
  in
  Decision_line.whose (Option.map run request)
;;
