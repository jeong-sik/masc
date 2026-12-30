(** Wire codecs of what an operator does to a Keeper: start, stop, clear, a directive, a note. *)

val keeper_operator_note_path : keeper:string -> string
val keeper_boot_path : keeper:string -> string
val keeper_up_path : keeper:string -> string
val keeper_shutdown_path : keeper:string -> string
val keeper_reset_path : keeper:string -> string
val keeper_clear_path : keeper:string -> string
val keeper_directive_path : keeper:string -> string
val keeper_run_next_path : string

type keeper_operator_note = {
  keeper : string;
  text : string;
  created_at : float;
  created_by : string;
  delivery : Shared_types.Operator_note.delivery;
}

type keeper_directive =
  | Directive_pause
  | Directive_wakeup
  | Directive_resume of { operator_operation_id : string }
val decode_keeper_operator_note :
  keeper:string -> Yojson.Safe.t -> (keeper_operator_note, string) result

val decode_operator_note_write :
  keeper:string -> text:string -> Yojson.Safe.t -> (keeper_operator_note, string) result
(** Require a pending note with the exact submitted text. *)

val encode_keeper_workspace_body : expected_workspace:Wire_common.expected_workspace -> Yojson.Safe.t
val encode_keeper_clear_body :
  expected_workspace:Wire_common.expected_workspace ->
  reason:string -> preserve_system_prompt:bool -> Yojson.Safe.t
val encode_keeper_directive_body :
  expected_workspace:Wire_common.expected_workspace ->
  keeper_directive ->
  Yojson.Safe.t
val operator_note_max_bytes : int
(** The server refuses a longer note. *)

val encode_operator_note_body : text:string -> Yojson.Safe.t
type priority_receipt =
  | Prioritized
  | Interrupt_signalled
  | Interrupt_failed of { incident_id : string }

val decode_keeper_run_next :
  keeper:string -> request_id:string -> interrupt_token:string option ->
  Yojson.Safe.t -> (priority_receipt, string) result
(** A priority change does not prove the turn started. Only a request
    carrying an interrupt token can have an interruption result. *)

val encode_keeper_run_next_body :
  keeper:string ->
  request_id:string ->
  ?interrupt_token:string ->
  unit ->
  Yojson.Safe.t
