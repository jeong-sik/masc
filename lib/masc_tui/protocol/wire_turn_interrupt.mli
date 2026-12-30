(** Turn interrupt wire codecs. *)

val keeper_turn_interrupt_path : string

(** Why an applied Steer did not interrupt the turn it named
    (Keeper_chat_wire interrupt_skipped). *)
type interrupt_skipped =
  | Skipped_not_current
  | Skipped_settling
  | Skipped_maintenance_running
  | Skipped_held_by_autonomous_turn

(** What an applied Steer's interrupt target came to: the receipt's
    signalled, interruptError (its public message) and interruptSkipped. *)
type applied_interrupt =
  | Applied_nothing_named
  | Applied_signalled
  | Applied_interrupt_failed of string
  | Applied_skipped of interrupt_skipped

type interactive_outcome =
  | Interactive_applied of applied_interrupt
  | Interactive_stale_control
  | Interactive_paused
  | Interactive_replayed

type target = [ `Turn_token of string | `Operation_id of string ]

type turn_interrupt_response =
  | Signal_sent
  | Pending_control_invalidated
  | Not_signalled of interrupt_skipped
  | Interrupt_failed of { detail : string; incident_id : string }

val encode :
  keeper:string -> target:target -> expected_control_token:string option -> Yojson.Safe.t

val decode_turn_interrupt_response :
  keeper:string -> target:target -> expected_control_token:string option ->
  Yojson.Safe.t -> (turn_interrupt_response, string) result
(** Match the keeper and exact target. A signal is not a terminal event.
    An invalidated pending Steer may still be retained as a queued message. *)

val decode_interactive_outcome : Yojson.Safe.t -> (interactive_outcome, string) result
