module Chat_operation = Keeper_chat_operation
module Operation_id = Chat_operation.Operation_id

type operation_interrupt_result =
  | Operation_interrupt_signalled
  | Operation_not_current of
      { running_operation_id : Operation_id.t option }
  | Operation_settling
  | Operation_maintenance_running
  | Operation_slot_held_by_autonomous_turn
  | Operation_interrupt_failed of string

type pause_result = Interrupt_result of operation_interrupt_result | Pending_admission_paused

type interrupt_target =
  | Observed_turn of { interrupt_token : Keeper_interrupt_token.t }
  | Direct_operation of Chat_operation.Operation_id.t

type run_next_result =
  | Run_next_paused
  | Run_next_applied of { signalled : bool; interrupt_error : string option }

type interactive_outcome = Applied | Stale_control | Paused | Replayed
type interactive_receipt =
  { outcome : interactive_outcome; chat_control_token : string
  ; interrupt : operation_interrupt_result option; resumed : bool }
type interactive_intent = { control_token : string; target : interrupt_target option }

type turn_lane =
  | Autonomous
  | Chat_operation
  | Maintenance

type turn_in_flight =
  { lane : turn_lane
  ; started_at : float
  ; interrupt_token : Keeper_interrupt_token.t
  }

type autonomous_block =
  | Turn_busy of turn_in_flight option
  | Admission_paused
  | Shutdown_requested of Keeper_shutdown_types.Operation_id.t

type shutdown_reservation =
  { operation_id : Keeper_shutdown_types.Operation_id.t
  ; in_flight : turn_in_flight option
  }

type begin_shutdown_result =
  | Shutdown_reserved of shutdown_reservation
  | Shutdown_already_reserved of shutdown_reservation

type rollback_shutdown_result =
  | Shutdown_rolled_back
  | Shutdown_not_reserved
  | Shutdown_reserved_by_other of Keeper_shutdown_types.Operation_id.t

type restore_shutdown_result =
  | Shutdown_restored
  | Shutdown_already_restored
  | Shutdown_restore_conflict of Keeper_shutdown_types.Operation_id.t

type transition_shutdown_result =
  | Shutdown_transition_applied
  | Shutdown_transition_already_applied
  | Shutdown_transition_reserved_by_other of Keeper_shutdown_types.Operation_id.t

type 'a autonomous_response =
  | Autonomous_ran of 'a
  | Autonomous_busy of autonomous_block
  | Autonomous_raised of exn * Printexc.raw_backtrace

let turn_in_flight_equal (left : turn_in_flight option) (right : turn_in_flight option) =
  match left, right with
  | None, None -> true
  | Some left, Some right ->
    left.lane = right.lane
    && Float.equal left.started_at right.started_at
    && Keeper_interrupt_token.equal left.interrupt_token right.interrupt_token
  | None, Some _ | Some _, None -> false
;;

let shutdown_operation_id_equal =
  Option.equal Keeper_shutdown_types.Operation_id.equal
;;

let turn_lane_to_string = function
  | Autonomous -> "autonomous"
  | Chat_operation -> "chat_operation"
  | Maintenance -> "maintenance"
;;

let autonomous_block_kind = function
  | Admission_paused -> "admission_paused"
  | Turn_busy _ -> "turn_busy"
  | Shutdown_requested _ -> "shutdown_requested"
;;

let autonomous_block_to_string = function
  | Admission_paused -> "reason=admission_paused"
  | Turn_busy None -> "reason=turn_busy holder=unpublished"
  | Turn_busy (Some { lane; started_at }) ->
    Printf.sprintf
      "reason=turn_busy holder_lane=%s holder_started_at=%.17g"
      (turn_lane_to_string lane)
      started_at
  | Shutdown_requested operation_id ->
    Printf.sprintf
      "reason=shutdown_requested operation_id=%s"
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
;;

let autonomous_block_to_yojson = function
  | Admission_paused -> `Assoc ["kind", `String "admission_paused"]
  | Turn_busy in_flight ->
    let holder =
      match in_flight with
      | None -> `Null
      | Some { lane; started_at } ->
        `Assoc
          [ "lane", `String (turn_lane_to_string lane)
          ; "started_at", `Float started_at
          ]
    in
    `Assoc [ "kind", `String "turn_busy"; "holder", holder ]
  | Shutdown_requested operation_id ->
    `Assoc
      [ "kind", `String "shutdown_requested"
      ; ( "operation_id"
        , `String (Keeper_shutdown_types.Operation_id.to_string operation_id) )
      ]
;;

let send_interrupt interrupt =
  try interrupt (); Ok () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)
;;

let signal_interrupt interrupt =
  match send_interrupt interrupt with
  | Ok () -> Operation_interrupt_signalled
  | Error detail -> Operation_interrupt_failed detail
;;
