(** Keeper lifecycle wire codecs: boot, wake, pause, resume, shut down, reset, and purge. *)

val keeper_purge_path : string

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_reset

val keeper_lifecycle_path : keeper:string -> keeper_lifecycle_op -> string

val encode_keeper_lifecycle_body :
  ?expected_workspace:string * string -> keeper_lifecycle_op -> Yojson.Safe.t

val encode_keeper_purge :
  agent_name:string -> expected_workspace:string * string -> Yojson.Safe.t

type purge_kind = Runtime_shutdown | Configuration_removal
type purge_receipt = { operation_id : string; kind : purge_kind }

(** The server accepted a purge operation. Its receipt does not confirm
    that the Keeper and its artifacts have been removed. *)
val decode_keeper_purge :
  keeper:string -> Yojson.Safe.t -> (purge_receipt, string) result

(** {1 Keeper Lifecycle Reply ([/boot], [/shutdown], [/directive], [/reset])} *)

type keeper_lifecycle_reply = {
  ok : bool;
  action : string option;
  name : string option;
  already_live : bool;
  already_absent : bool;
  committed : bool;
  error : string option;
}

val decode_keeper_lifecycle_reply :
  Yojson.Safe.t -> (keeper_lifecycle_reply, string) result
(** Decode JSON reply from [POST /api/v1/keepers/:name/{boot,shutdown,directive,reset}]
    (including HTTP 202 [committed = true, ok = false] partial resume replies). *)
