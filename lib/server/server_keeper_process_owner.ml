module Own = Keeper_own_process
module Wire = Keeper_process_wire
module Operation_id = Keeper_chat_operation.Operation_id
module Slot = Keeper_turn_slot
module Store = Keeper_chat_operation_store
module Queue = Keeper_registry_event_queue
open Result.Syntax

let id = Operation_id.to_string

let rec each parse = function
  | [] -> Ok []
  | first :: rest ->
    let* first = parse first in
    let+ rest = each parse rest in
    first :: rest
;;

let optional parse = function
  | None -> Ok None
  | Some value -> Result.map Option.some (parse value)
;;

(* {1 Commands} *)

let target_to_wire : Slot.interrupt_target -> Wire.interrupt_target = function
  | Observed_turn { interrupt_token } -> Turn (Keeper_interrupt_token.to_string interrupt_token)
  | Direct_operation operation_id -> Operation (id operation_id)
;;

let profile_to_wire
  ({ instructions
   ; sandbox_profile
   ; sandbox_image
   ; microvm_backend
   ; microvm_memory
   ; microvm_cpus
   ; network_mode
   ; mention_targets
   ; board_interests
   ; max_context_override
   ; activation_mode
   ; telemetry_feedback_enabled
   ; telemetry_feedback_window_hours
   ; always_allow
   ; voice_always_allow
   ; masc_tools_enabled
   ; updated_at
   } :
    Keeper_owner_reducer.profile_update)
  : Wire.profile
  =
  { instructions
  ; sandbox_profile = Keeper_types_profile.sandbox_profile_to_string sandbox_profile
  ; sandbox_image
  ; microvm_backend = Option.map Keeper_microvm_backend.to_string microvm_backend
  ; microvm_memory = Option.map Keeper_microvm_guest_size.memory_argv microvm_memory
  ; microvm_cpus = Option.map Keeper_microvm_guest_size.cpus_count microvm_cpus
  ; network_mode = Keeper_types_profile.network_mode_to_string network_mode
  ; activation_mode = Keeper_activation_mode.to_string activation_mode
  ; mention_targets
  ; board_interests
  ; max_context_override
  ; telemetry_feedback_enabled
  ; telemetry_feedback_window_hours
  ; always_allow
  ; voice_always_allow
  ; masc_tools_enabled
  ; updated_at
  }
;;

let known what parse text =
  Option.to_result (parse text) ~none:(Printf.sprintf "%S is no %s" text what)
;;

let profile_of_wire
  ({ instructions
   ; sandbox_profile
   ; sandbox_image
   ; microvm_backend
   ; microvm_memory
   ; microvm_cpus
   ; network_mode
   ; mention_targets
   ; board_interests
   ; max_context_override
   ; activation_mode
   ; telemetry_feedback_enabled
   ; telemetry_feedback_window_hours
   ; always_allow
   ; voice_always_allow
   ; masc_tools_enabled
   ; updated_at
   } :
    Wire.profile)
  =
  let* sandbox_profile =
    known "sandbox profile" Keeper_types_profile.sandbox_profile_of_string sandbox_profile
  in
  let* microvm_backend =
    optional (known "microVM backend" Keeper_microvm_backend.of_string) microvm_backend
  in
  let* microvm_memory = optional Keeper_microvm_guest_size.memory_of_string microvm_memory in
  let* microvm_cpus = optional Keeper_microvm_guest_size.cpus_of_int microvm_cpus in
  let* network_mode =
    known "network mode" Keeper_types_profile.network_mode_of_string network_mode
  in
  let+ activation_mode =
    known "activation mode" Keeper_activation_mode.of_string activation_mode
  in
  { Keeper_owner_reducer.instructions
  ; sandbox_profile
  ; sandbox_image
  ; microvm_backend
  ; microvm_memory
  ; microvm_cpus
  ; network_mode
  ; activation_mode
  ; mention_targets
  ; board_interests
  ; max_context_override
  ; telemetry_feedback_enabled
  ; telemetry_feedback_window_hours
  ; always_allow
  ; voice_always_allow
  ; masc_tools_enabled
  ; updated_at
  }
;;

let meta_to_wire : Keeper_owner_reducer.meta_command -> (Wire.meta_command, string) result
  = function
  | Pause { reason; updated_at } ->
    Ok (Pause { reason = Keeper_latched_reason.Stable.to_yojson reason; updated_at })
  | Resume { updated_at } -> Ok (Resume { updated_at })
  | Reset_latch { updated_at } -> Ok (Reset_latch { updated_at })
  | Set_current_task { task_id; updated_at } ->
    Ok
      (Set_current_task
         { task_id = Option.map Keeper_id.Task_id.to_string task_id; updated_at })
  | Create _ -> Error "a Keeper that runs is not created"
  | Delete_if_snapshot _ -> Error "a Keeper that runs is not deleted"
  | Retain_shutdown_latch _ -> Error "a Keeper that runs has no shutdown latch to keep"
  | Update_profile profile -> Ok (Update_profile (profile_to_wire profile))
  | Commit_turn_runtime _ | Allocate_turn _ -> Error "only the process that runs a turn records it"
;;

let command_to_wire : type a. a Own.command -> (Wire.owner_command, string) result = function
  | Submit_operation { operation_id; source; input } ->
    Ok (Submit_operation { operation_id = id operation_id; source; input })
  | Submit_interactive_operation { operation_id; source; input; intent = { control_token; target } }
    ->
    Ok
      (Submit_interactive_operation
         { operation_id = id operation_id
         ; source
         ; input
         ; control_token
         ; target = Option.map target_to_wire target
         })
  | Edit_queued_operation { operation_id; input } ->
    Ok (Edit_queued_operation { operation_id = id operation_id; input })
  | Move_queued_operation_to_end operation_id ->
    Ok (Move_queued_operation_to_end { operation_id = id operation_id })
  | Cancel_queued_operation operation_id ->
    Ok (Cancel_queued_operation { operation_id = id operation_id })
  | Retry_direct_preparation { operation_id; expected_revision; execution_digest } ->
    Ok
      (Retry_direct_preparation
         { operation_id = id operation_id; expected_revision; execution_digest })
  | Run_next_operation { operation_id; priority_predecessors; interrupt_token } ->
    Ok
      (Run_next_operation
         { operation_id = id operation_id
         ; priority_predecessors = List.map id priority_predecessors
         ; interrupt_token = Option.map Keeper_interrupt_token.to_string interrupt_token
         })
  | Pause_observed_turn interrupt_token ->
    Ok (Pause_observed_turn { interrupt_token = Keeper_interrupt_token.to_string interrupt_token })
  | Pause_running_operation { operation_id; expected_control_token } ->
    Ok (Pause_running_operation { operation_id = id operation_id; expected_control_token })
  | Interrupt_current_turn -> Ok Interrupt_current_turn
  | Take_tool_results -> Ok Take_tool_results
  | Wake_operation_drain -> Ok Wake_operation_drain
  | Apply_meta command -> Result.map (fun command -> Wire.Apply_meta command) (meta_to_wire command)
;;

(* {1 Answers} *)

let interrupt_to_wire : Slot.operation_interrupt_result -> Wire.interrupt_result = function
  | Operation_interrupt_signalled -> Signalled
  | Operation_not_current { running_operation_id } -> Not_current (Option.map id running_operation_id)
  | Operation_settling -> Settling
  | Operation_maintenance_running -> Maintenance_running
  | Operation_slot_held_by_autonomous_turn -> Held_by_autonomous_turn
  | Operation_interrupt_failed detail -> Interrupt_failed detail
;;

let interrupt_of_wire : Wire.interrupt_result -> (Slot.operation_interrupt_result, string) result
  = function
  | Signalled -> Ok Slot.Operation_interrupt_signalled
  | Not_current running ->
    let+ running_operation_id = optional Operation_id.of_string running in
    Slot.Operation_not_current { running_operation_id }
  | Settling -> Ok Operation_settling
  | Maintenance_running -> Ok Operation_maintenance_running
  | Held_by_autonomous_turn -> Ok Operation_slot_held_by_autonomous_turn
  | Interrupt_failed detail -> Ok (Operation_interrupt_failed detail)
;;

let receipt_to_wire ({ outcome; chat_control_token; interrupt; resumed } : Slot.interactive_receipt)
  : Wire.interactive_receipt
  =
  { outcome =
      (match outcome with
       | Applied -> Applied
       | Stale_control -> Stale_control
       | Paused -> Paused
       | Replayed -> Replayed)
  ; chat_control_token
  ; interrupt = Option.map interrupt_to_wire interrupt
  ; resumed
  }
;;

let receipt_of_wire ({ outcome; chat_control_token; interrupt; resumed } : Wire.interactive_receipt)
  =
  let+ interrupt = optional interrupt_of_wire interrupt in
  { Slot.outcome =
      (match outcome with
       | Applied -> Slot.Applied
       | Stale_control -> Stale_control
       | Paused -> Paused
       | Replayed -> Replayed)
  ; chat_control_token
  ; interrupt
  ; resumed
  }
;;

let pause_to_wire (result, control_token) : Wire.owner_answer =
  Paused_turn
    { result =
        (match (result : Slot.pause_result) with
         | Interrupt_result result -> Interrupt_result (interrupt_to_wire result)
         | Pending_admission_paused -> Pending_admission_paused)
    ; control_token
    }
;;

let pause_of_wire (result : Wire.pause_result) control_token =
  match result with
  | Interrupt_result result ->
    let+ result = interrupt_of_wire result in
    Slot.Interrupt_result result, control_token
  | Pending_admission_paused -> Ok (Slot.Pending_admission_paused, control_token)
;;

let current_turn_to_wire
  : Keeper_registry.exact_turn_interrupt_result -> Wire.current_turn_interrupt
  = function
  | Exact_turn_cancelled turn_id -> Turn_signalled { turn_id }
  | Exact_no_turn_in_flight -> No_turn_in_flight
  | Exact_turn_cancel_failed { turn_id; detail } -> Turn_not_signalled { turn_id; detail }
;;

let current_turn_of_wire
  : Wire.current_turn_interrupt -> Keeper_registry.exact_turn_interrupt_result
  = function
  | Turn_signalled { turn_id } -> Exact_turn_cancelled turn_id
  | No_turn_in_flight -> Exact_no_turn_in_flight
  | Turn_not_signalled { turn_id; detail } -> Exact_turn_cancel_failed { turn_id; detail }
;;

let store_error_to_wire : Store.error -> Wire.store_error = function
  | Invalid_input detail -> Invalid_input detail
  | Unknown_operation operation_id -> Unknown_operation (id operation_id)
  | Not_queued operation_id -> Not_queued (id operation_id)
  | Not_running operation_id -> Not_running (id operation_id)
  | Idempotency_conflict operation_id -> Idempotency_conflict (id operation_id)
  | Store_unavailable detail -> Store_unavailable detail
  | Integrity_error detail -> Integrity_error detail
  | Native_call_unsettled -> Native_call_unsettled
;;

let store_error_of_wire (error : Wire.store_error) : (Store.error, string) result =
  match error with
  | Invalid_input detail -> Ok (Invalid_input detail)
  | Unknown_operation text ->
    let+ operation_id = Operation_id.of_string text in
    Store.Unknown_operation operation_id
  | Not_queued text ->
    let+ operation_id = Operation_id.of_string text in
    Store.Not_queued operation_id
  | Not_running text ->
    let+ operation_id = Operation_id.of_string text in
    Store.Not_running operation_id
  | Idempotency_conflict text ->
    let+ operation_id = Operation_id.of_string text in
    Store.Idempotency_conflict operation_id
  | Store_unavailable detail -> Ok (Store_unavailable detail)
  | Integrity_error detail -> Ok (Integrity_error detail)
  | Native_call_unsettled -> Ok Native_call_unsettled
;;

let refusal_of_wire : Wire.owner_refusal -> Own.refusal = function
  | Operation_rejected error ->
    (match store_error_of_wire error with
     | Ok error -> Rejected (Operation_rejected error)
     | Error detail -> Not_taken ("its refusal does not decode: " ^ detail))
  | Owner_store_unavailable detail -> Rejected (Store_unavailable detail)
  | Owner_store_fenced detail -> Rejected (Store_fenced detail)
  | Owner_ending -> Rejected Owner_stopping
  | Not_taken detail -> Not_taken detail
;;

let answer_of_wire
  : type a. a Own.command -> Wire.owner_outcome -> (a, Own.refusal) result
  =
  fun command outcome ->
  let decoded value =
    Result.map_error
      (fun detail -> Own.Not_taken ("its answer does not decode: " ^ detail))
      value
  in
  let other () = Error (Own.Not_taken "its answer is one to another command") in
  match outcome with
  | Refused refusal -> Error (refusal_of_wire refusal)
  | Done answer ->
    (match command, answer with
     | Submit_operation _, Submitted { existing; queued_count; interactive = None } ->
       Ok { Own.existing; queued_count }
     | Submit_interactive_operation _, Submitted { existing; queued_count; interactive = Some receipt }
       ->
       decoded
         (let+ receipt = receipt_of_wire receipt in
          { Own.existing; queued_count }, receipt)
     | Edit_queued_operation _, Operation_changed -> Ok ()
     | Move_queued_operation_to_end _, Operation_changed -> Ok ()
     | Cancel_queued_operation _, Operation_changed -> Ok ()
     | Retry_direct_preparation _, Operation_changed -> Ok ()
     | Run_next_operation _, Next_operation Run_next_paused -> Ok Slot.Run_next_paused
     | Run_next_operation _, Next_operation (Run_next_applied { signalled; interrupt_error }) ->
       Ok (Slot.Run_next_applied { signalled; interrupt_error })
     | Pause_observed_turn _, Paused_turn { result; control_token } ->
       decoded (pause_of_wire result control_token)
     | Pause_running_operation _, Paused_turn { result; control_token } ->
       decoded (pause_of_wire result control_token)
     | Take_tool_results, Tool_results_taken { failure } ->
       Ok (Option.fold failure ~none:(Ok ()) ~some:Result.error)
     | Interrupt_current_turn, Current_turn result -> Ok (current_turn_of_wire result)
     | Wake_operation_drain, Drain_woken -> Ok ()
     | Apply_meta _, Meta_changed { removed } -> Ok (if removed then `Removed else `Kept)
     | ( Submit_operation _
       , ( Submitted { interactive = Some _; _ } | Operation_changed | Next_operation _
         | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _ ) ) -> other ()
     | ( Submit_interactive_operation _
       , ( Submitted { interactive = None; _ } | Operation_changed | Next_operation _
         | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _ ) ) -> other ()
     | ( Edit_queued_operation _
       , (Submitted _ | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Move_queued_operation_to_end _
       , (Submitted _ | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Cancel_queued_operation _
       , (Submitted _ | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Retry_direct_preparation _
       , (Submitted _ | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Run_next_operation _
       , (Submitted _ | Operation_changed | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Pause_observed_turn _
       , (Submitted _ | Operation_changed | Next_operation _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Pause_running_operation _
       , (Submitted _ | Operation_changed | Next_operation _ | Current_turn _ | Tool_results_taken _ | Drain_woken | Meta_changed _) ) ->
       other ()
     | ( Interrupt_current_turn
       , ( Submitted _ | Operation_changed | Next_operation _ | Paused_turn _
         | Tool_results_taken _ | Drain_woken | Meta_changed _ ) ) -> other ()
     | ( Take_tool_results
       , ( Submitted _ | Operation_changed | Next_operation _ | Paused_turn _ | Current_turn _
         | Drain_woken | Meta_changed _ ) ) -> other ()
     | ( Wake_operation_drain
       , (Submitted _ | Operation_changed | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Meta_changed _) ) ->
       other ()
     | ( Apply_meta _
       , (Submitted _ | Operation_changed | Next_operation _ | Paused_turn _ | Current_turn _ | Tool_results_taken _ | Drain_woken) ) ->
       other ())
;;

(* {1 Running a command} *)

let refusal_to_wire (error : Keeper_owner_registry.command_error) : Wire.owner_refusal =
  match error with
  | Command_rejected (Operation_rejected error) -> Operation_rejected (store_error_to_wire error)
  | Command_rejected (Store_unavailable detail) -> Owner_store_unavailable detail
  | Command_rejected (Store_fenced detail) -> Owner_store_fenced detail
  | Command_rejected (Owner_stopping | Owner_closed) -> Owner_ending
  | Command_rejected (Reducer_rejected _) | Command_lookup_failed _ | Command_lifecycle_reserved _
    -> Not_taken (Keeper_owner_registry.command_error_to_string error)
;;

let meta_of_wire (command : Wire.meta_command)
  : (Keeper_owner_reducer.meta_command, string) result
  =
  match command with
  | Pause { reason; updated_at } ->
    let+ reason = Keeper_latched_reason.Stable.of_yojson reason in
    Keeper_owner_reducer.Pause { reason; updated_at }
  | Resume { updated_at } -> Ok (Resume { updated_at })
  | Reset_latch { updated_at } -> Ok (Reset_latch { updated_at })
  | Set_current_task { task_id; updated_at } ->
    let+ task_id = optional Keeper_id.Task_id.of_string task_id in
    Keeper_owner_reducer.Set_current_task { task_id; updated_at }
  | Update_profile profile ->
    let+ profile = profile_of_wire profile in
    Keeper_owner_reducer.Update_profile profile
;;

let target_of_wire (target : Wire.interrupt_target)
  : (Keeper_owner_registry.interactive_target, string) result
  =
  match target with
  | Turn token ->
    let+ token = Keeper_interrupt_token.of_string token in
    Keeper_owner_registry.Observed_turn_token token
  | Operation text ->
    let+ operation_id = Operation_id.of_string text in
    Keeper_owner_registry.Direct_operation_id operation_id
;;

(* The lane follows the meta, as it does where the server holds the Keeper. *)
let show_in_lane ~base_path ~keeper_name (command : Wire.meta_command) =
  let show paused =
    Option.iter
      (Keeper_keepalive.show_paused_state ~paused)
      (Keeper_registry.get ~base_path keeper_name)
  in
  match command with
  | Pause _ -> show true
  | Resume _ -> show false
  | Reset_latch _ | Set_current_task _ | Update_profile _ -> ()
;;

let run_command ~base_path ~keeper_name (command : Wire.owner_command) : Wire.owner_outcome =
  let module Registry = Keeper_owner_registry in
  let parsed value = Result.map_error (fun detail -> Wire.Not_taken detail) value in
  let answered to_wire result = Result.map_error refusal_to_wire result |> Result.map to_wire in
  let changed (_ : Keeper_chat_operation.t) = Wire.Operation_changed in
  let submitted ({ existing; queued_count; operation = _ } : Keeper_operation_inventory.operation_acceptance)
        interactive =
    Wire.Submitted { existing; queued_count; interactive }
  in
  let outcome =
    match command with
    | Submit_operation { operation_id; source; input } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source ~input
      |> answered (fun accepted -> submitted accepted None)
    | Submit_interactive_operation { operation_id; source; input; control_token; target } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      let* target = parsed (optional target_of_wire target) in
      Registry.submit_interactive_operation ~base_path ~keeper_name ~operation_id ~source ~input
        ~control_token ~target
      |> answered (fun (accepted, receipt) -> submitted accepted (Some (receipt_to_wire receipt)))
    | Edit_queued_operation { operation_id; input } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.edit_queued_operation ~base_path ~keeper_name ~operation_id ~input
      |> answered changed
    | Move_queued_operation_to_end { operation_id } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.move_queued_operation_to_end ~base_path ~keeper_name operation_id
      |> answered changed
    | Cancel_queued_operation { operation_id } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.cancel_queued_operation ~base_path ~keeper_name operation_id |> answered changed
    | Retry_direct_preparation { operation_id; expected_revision; execution_digest } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.retry_direct_preparation ~base_path ~keeper_name ~operation_id ~expected_revision
        ~execution_digest
      |> answered changed
    | Run_next_operation { operation_id; priority_predecessors; interrupt_token } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      let* priority_predecessors = parsed (each Operation_id.of_string priority_predecessors) in
      let* interrupt_token = parsed (optional Keeper_interrupt_token.of_string interrupt_token) in
      Registry.run_next_operation ~priority_predecessors ~base_path ~keeper_name ~operation_id
        ~interrupt_token ()
      |> answered (fun (result : Slot.run_next_result) ->
        Wire.Next_operation
          (match result with
           | Run_next_paused -> Run_next_paused
           | Run_next_applied { signalled; interrupt_error } ->
             Run_next_applied { signalled; interrupt_error }))
    | Pause_observed_turn { interrupt_token } ->
      let* interrupt_token = parsed (Keeper_interrupt_token.of_string interrupt_token) in
      Registry.pause_observed_turn ~base_path ~keeper_name ~interrupt_token
      |> answered pause_to_wire
    | Pause_running_operation { operation_id; expected_control_token } ->
      let* operation_id = parsed (Operation_id.of_string operation_id) in
      Registry.pause_running_operation ?expected_control_token ~base_path ~keeper_name operation_id
      |> answered pause_to_wire
    | Interrupt_current_turn ->
      Ok (Current_turn (current_turn_to_wire (Keeper_registry.interrupt_current_turn ~base_path keeper_name)))
    | Take_tool_results ->
      let failure =
        match Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name with
        | Ok () -> None
        | Error error -> Some (Keeper_client_tool_outbox_wake.notify_error_to_string error)
      in
      Ok (Tool_results_taken { failure })
    | Wake_operation_drain ->
      Registry.wake_operation_drain ~base_path ~keeper_name
      |> answered (fun () -> Wire.Drain_woken)
    | Apply_meta command ->
      let* meta_command = parsed (meta_of_wire command) in
      let+ answer =
        Registry.apply_meta ~base_path ~keeper_name meta_command
        |> answered (fun meta -> Wire.Meta_changed { removed = Option.is_none meta })
      in
      show_in_lane ~base_path ~keeper_name command;
      answer
  in
  match outcome with
  | Ok answer -> Done answer
  | Error refusal -> Refused refusal
;;

(* {1 What the process says of itself} *)

let turn_to_wire ({ lane; started_at; interrupt_token } : Slot.turn_in_flight)
  : Wire.turn_in_flight
  =
  { lane =
      (match lane with
       | Autonomous -> Autonomous
       | Chat_operation -> Chat_operation
       | Maintenance -> Maintenance)
  ; started_at
  ; interrupt_token = Keeper_interrupt_token.to_string interrupt_token
  }
;;

let observation_to_wire
      ({ phase
       ; conditions
       ; turn_in_flight
       ; operations
       ; chat_control_token
       ; meta_write_unsettled
       } :
        Own.observation)
      ~pending_stimuli
  : Wire.projection
  =
  { phase = Keeper_state_machine.phase_to_string phase
  ; conditions =
      { launch_pending = conditions.launch_pending
      ; fiber_alive = conditions.fiber_alive
      ; operator_paused = conditions.operator_paused
      ; stop_requested = conditions.stop_requested
      ; restart_requested = conditions.restart_requested
      ; drain_complete = conditions.drain_complete
      }
  ; turn_in_flight =
      Option.map turn_to_wire turn_in_flight
  ; operations =
      { queued_count = operations.queued_count
      ; oldest_queued_created_at = operations.oldest_queued_created_at
      ; has_claimable_queued = operations.has_claimable_queued
      ; channel_observation_due = operations.channel_observation_due
      ; next_runtime_retry_wake = operations.next_runtime_retry_wake
      ; running_operation_id = Option.map id operations.running_operation_id
      ; terminal_count = operations.terminal_count
      ; interrupted_count = operations.interrupted_count
      ; store_unavailable = operations.store_unavailable
      }
  ; chat_control_token
  ; meta_write_unsettled
  ; pending_stimuli
  }
;;

let turn_of_wire ({ lane; started_at; interrupt_token } : Wire.turn_in_flight) =
  let+ interrupt_token = Keeper_interrupt_token.of_string interrupt_token in
  { Slot.lane =
      (match lane with
       | Autonomous -> Slot.Autonomous
       | Chat_operation -> Chat_operation
       | Maintenance -> Maintenance)
  ; started_at
  ; interrupt_token
  }
;;

let observation_of_wire
      ({ phase
       ; conditions
       ; turn_in_flight
       ; operations
       ; chat_control_token
       ; meta_write_unsettled
       ; pending_stimuli = _
       } :
        Wire.projection)
  =
  let* phase =
    Keeper_state_machine.phase_of_string phase
    |> Option.to_result ~none:(Printf.sprintf "%S is no phase" phase)
  in
  let* turn_in_flight =
    optional turn_of_wire turn_in_flight
  in
  let+ running_operation_id = optional Operation_id.of_string operations.running_operation_id in
  { Own.phase
  ; conditions =
      { launch_pending = conditions.launch_pending
      ; fiber_alive = conditions.fiber_alive
      ; operator_paused = conditions.operator_paused
      ; stop_requested = conditions.stop_requested
      ; restart_requested = conditions.restart_requested
      ; drain_complete = conditions.drain_complete
      }
  ; turn_in_flight
  ; operations =
      { queued_count = operations.queued_count
      ; oldest_queued_created_at = operations.oldest_queued_created_at
      ; has_claimable_queued = operations.has_claimable_queued
      ; channel_observation_due = operations.channel_observation_due
      ; next_runtime_retry_wake = operations.next_runtime_retry_wake
      ; running_operation_id
      ; terminal_count = operations.terminal_count
      ; interrupted_count = operations.interrupted_count
      ; store_unavailable = operations.store_unavailable
      }
  ; chat_control_token
  ; meta_write_unsettled
  }
;;

(* {1 Rest} *)

let rest ~base_path ~keeper_name ~defer_to_chat ~resting : Wire.rest_refusal option =
  match
    Keeper_owner_registry.run_maintenance_if_idle ~defer_to_chat ~base_path ~keeper_name resting
  with
  | Ok (`Ran ()) -> None
  | Ok (`Busy (Turn_busy turn)) -> Some (Turn_runs (Option.map turn_to_wire turn))
  | Ok (`Busy Admission_paused) -> Some Admission_paused
  | Ok (`Busy (Shutdown_requested operation_id)) ->
    Some (Shutdown_requested (Keeper_shutdown_types.Operation_id.to_string operation_id))
  | Error error -> Some (Owner_refused (refusal_to_wire error))
;;

let rest_refusal_of_wire (refusal : Wire.rest_refusal) =
  let block parsed =
    match parsed with
    | Ok block -> Ok block
    | Error detail -> Error (Own.Not_taken ("why it does not rest does not decode: " ^ detail))
  in
  match refusal with
  | Turn_runs turn ->
    block
      (let+ turn = optional turn_of_wire turn in
       Slot.Turn_busy turn)
  | Admission_paused -> Ok Slot.Admission_paused
  | Shutdown_requested text ->
    block
      (let+ operation_id = Keeper_shutdown_types.Operation_id.of_string text in
       Slot.Shutdown_requested operation_id)
  | Owner_refused refusal -> Error (refusal_of_wire refusal)
;;

(* {1 Stimuli} *)

let admission_to_wire : Keeper_stimulus_delivery.admission -> Wire.stimulus_admission = function
  | Any -> Any
  | Never_delivered_since since -> Never_delivered_since since
  | Board_event event_id -> Board_event event_id
  | External_decision -> External_decision
  | Verdict -> Verdict
;;

let stimulus_answer_of_wire : Wire.stimulus_outcome -> Keeper_stimulus_delivery.answer = function
  | Stimulus_queued -> Queued
  | Stimulus_already_present -> Already_present
  | Stimulus_already_retired -> Already_retired
  | Stimulus_receipt_unavailable detail -> Receipt_unavailable detail
  | Stimulus_identity_conflict detail -> Identity_conflict detail
  | Stimulus_storage_error detail -> Storage_error detail
  | Stimulus_shutdown_reserved text ->
    (match Keeper_shutdown_types.Operation_id.of_string text with
     | Ok operation_id -> Shutdown_reserved operation_id
     | Error detail -> Storage_error ("its shutdown does not decode: " ^ detail))
;;

let shown_result : Queue.enqueue_stimulus_durable_result -> Wire.stimulus_outcome = function
  | Stimulus_enqueued -> Stimulus_queued
  | Stimulus_already_present -> Stimulus_already_present
  | Stimulus_shutdown_reserved operation_id ->
    Stimulus_shutdown_reserved (Keeper_shutdown_types.Operation_id.to_string operation_id)
  | Stimulus_storage_error detail -> Stimulus_storage_error detail
;;

let deliver ~base_path ~keeper_name (admission : Wire.stimulus_admission) stimulus
  : Wire.stimulus_outcome
  =
  let outcome : Wire.stimulus_outcome =
    match admission with
    | Any -> shown_result (Queue.enqueue_stimulus_durable_result ~base_path keeper_name stimulus)
    | Never_delivered_since not_before ->
      shown_result
        (Queue.enqueue_stimulus_once_durable_result ~not_before ~base_path keeper_name stimulus)
    | Board_event event_id ->
      (match Queue.enqueue_if_missing_durable_result ~base_path ~event_id keeper_name stimulus with
       | Enqueued -> Stimulus_queued
       | Already_present -> Stimulus_already_present
       | Already_retired -> Stimulus_already_retired
       | Receipt_unavailable detail -> Stimulus_receipt_unavailable detail
       | Identity_conflict detail -> Stimulus_identity_conflict detail
       | Storage_error detail -> Stimulus_storage_error detail)
    | External_decision ->
      (match Queue.enqueue_durable_result ~base_path keeper_name stimulus with
       | Ok () -> Stimulus_queued
       | Error detail -> Stimulus_storage_error detail)
    | Verdict ->
      (match
         Queue.enqueue_verdict_deferred_notifications_result ~base_path keeper_name stimulus
       with
       | Ok (Pending_verdict notify) ->
         notify ();
         Stimulus_queued
       | Ok Settled_verdict -> Stimulus_already_retired
       | Error detail -> Stimulus_storage_error detail)
  in
  (match outcome with
   | Stimulus_queued -> Keeper_keepalive_signal.wakeup_keeper ~base_path ~stimulus keeper_name
   | Stimulus_already_present | Stimulus_already_retired | Stimulus_shutdown_reserved _
   | Stimulus_receipt_unavailable _ | Stimulus_identity_conflict _ | Stimulus_storage_error _ -> ());
  outcome
;;
