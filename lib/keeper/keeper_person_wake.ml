module Tick = Patchbay_loop_laws.Tick

let row_of_payload = function
  | Keeper_event_queue.Bootstrap -> Tick.First_start
  | Keeper_event_queue.Patchbay_event event -> Tick.Cable_row event.pe_receiver_admitted
  | Keeper_event_queue.Board_signal _
  | Keeper_event_queue.Board_routing_pending _
  | Keeper_event_queue.Board_attention _
  | Keeper_event_queue.Tool_result_ready _
  | Keeper_event_queue.Schedule_due _
  | Keeper_event_queue.Connector_attention _
  | Keeper_event_queue.Hitl_resolved _
  | Keeper_event_queue.Ask_answered _
  | Keeper_event_queue.Completion_authority_rejected _
  | Keeper_event_queue.Task_cancelled _
  | Keeper_event_queue.Workspace_message _
  | Keeper_event_queue.Delegate_completed _
  | Keeper_event_queue.Composition_completed _
  | Keeper_event_queue.Check_run_finished _
  | Keeper_event_queue.Fork_completed _
  | Keeper_event_queue.Task_outcome _ -> Tick.Other_row
;;

let row_opens_a_turn payload = Tick.opens_on_a_persons_runtime (row_of_payload payload)

let owned_by_a_person ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Active_person_keeper _ | Runtime_account_access.Owner_disabled _ -> true
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> false
;;

let waits_for_a_runtime ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Active_person_keeper { runtime_assigned; owner = _; keeper_id = _ } ->
    Option.is_none runtime_assigned
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Registered_operator_keeper
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> false
;;

let opens_a_turn ~keeper_name =
  if owned_by_a_person ~keeper_name
  then fun (row : Keeper_event_queue.stimulus) -> row_opens_a_turn row.payload
  else fun (_ : Keeper_event_queue.stimulus) -> true
;;
