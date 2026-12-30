(** Keeper lifecycle wire codecs: boot, wake, pause, resume, shut down, reset, and purge. *)

val keeper_purge_path : string

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_up
  | Keeper_clear of { reason : string; preserve_system_prompt : bool }
  | Keeper_reset

val action_name : keeper_lifecycle_op -> string
val keeper_lifecycle_path : keeper:string -> keeper_lifecycle_op -> string

val encode_keeper_lifecycle_body :
  expected_workspace:Wire_common.expected_workspace -> keeper_lifecycle_op -> Yojson.Safe.t

val encode_keeper_purge :
  agent_name:string -> expected_workspace:Wire_common.expected_workspace -> Yojson.Safe.t

type purge_kind = Runtime_shutdown | Configuration_removal
type purge_receipt = { operation_id : string; kind : purge_kind }

(** The server accepted a purge operation. Its receipt does not confirm
    that the Keeper and its artifacts have been removed. *)
val decode_keeper_purge :
  keeper:string -> Yojson.Safe.t -> (purge_receipt, string) result

(** {1 Keeper Lifecycle Reply ([/boot], [/shutdown], [/directive], [/reset])} *)

type keeper_lifecycle_reply =
  | Applied
  | Already_live
  | Already_absent
  | Shutdown_submitted of string
  | Shutdown_pending of string
  | Pause_committed of Keeper_state_machine_phase.phase option
  | Resume_committed of Keeper_state_machine_phase.phase
  | Projection_failed of string
  | Clear_history_unconfirmed
  | Clear_followup_failed
  | Clear_session_record_unreadable
  | Clear_pause_not_saved
  | Unreadable_checkpoint_removed
  | Rejected of string

(** An up failure can follow a successful configuration write. *)
val decode_up_failure :
  keeper:string -> Yojson.Safe.t -> (keeper_lifecycle_reply, string) result

val decode_clear_failure :
  keeper:string -> status:int -> Yojson.Safe.t -> (keeper_lifecycle_reply, string) result
(** A refusal is distinct from a session already cleared or a clear whose
    final record could not be written. *)

val decode_keeper_lifecycle_reply :
  keeper:string -> op:keeper_lifecycle_op ->
  Yojson.Safe.t -> (keeper_lifecycle_reply, string) result
(** Confirm the action, Keeper and disposition. A committed resume also
    requires the operation id supplied by this client. *)
