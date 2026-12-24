include module type of Operator_pending_confirm
include module type of Operator_digest

val invalidate_snapshot_cache : unit -> unit

val snapshot_read :
  ?read_policy:Dashboard_projection_read.t ->
  ?actor:string ->
  ?view:string ->
  ?include_messages:bool ->
  ?include_keepers:bool ->
  ?include_summary_fields:bool ->
  ?lightweight_summary:bool ->
  audience:Dashboard_projection_read.audience ->
  'a context -> Operator_control_snapshot.snapshot_read

val snapshot_json :
  ?read_policy:Dashboard_projection_read.t ->
  ?actor:string ->
  ?view:string ->
  ?include_messages:bool ->
  ?include_keepers:bool ->
  ?include_summary_fields:bool ->
  ?lightweight_summary:bool ->
  audience:Dashboard_projection_read.audience ->
  'a context ->
  Yojson.Safe.t

type actor =
  | Actor_name of string
  | Browser_operator of string

val action_json :
  ?actor:actor ->
  float Eio.Time.clock_ty context ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, string) result

type confirm_error =
  | Policy_rejected of string
  | Request_rejected of string

val confirm_error_to_string : confirm_error -> string

val confirm_json :
  ?actor:actor ->
  ?keeper_caller:Keeper_access.caller ->
  float Eio.Time.clock_ty context ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, confirm_error) result
