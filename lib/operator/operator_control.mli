include module type of Operator_pending_confirm
include module type of Operator_digest

val snapshot_json :
  ?actor:string ->
  ?view:string ->
  ?include_messages:bool ->
  ?include_keepers:bool ->
  Workspace.config ->
  Yojson.Safe.t
(** {!Operator_control_snapshot.snapshot_json}. *)

type actor =
  | Actor_name of string
  | Browser_operator of string

val action_json :
  ?actor:actor ->
  float Eio.Time.clock_ty context ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, string) result

val confirm_json :
  ?actor:actor ->
  ?keeper_caller:Keeper_access.caller ->
  float Eio.Time.clock_ty context ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, string) result
