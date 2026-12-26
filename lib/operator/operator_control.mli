include module type of Operator_pending_confirm
include module type of Operator_digest

val snapshot_json :
  ?actor:string ->
  ?view:string ->
  ?include_messages:bool ->
  ?include_keepers:bool ->
  caller:Keeper_access.caller ->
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

type confirm_error =
  | Policy_rejected of string
  | Request_rejected of string
  | Authorization_unread of string
      (** Whether the caller has access was not judged, because the
          authorization records cannot be trusted. The confirmation still
          waits. *)

val confirm_error_to_string : confirm_error -> string

val confirm_json :
  ?actor:actor ->
  keeper_caller:Keeper_access.caller ->
  float Eio.Time.clock_ty context ->
  Yojson.Safe.t ->
  (Yojson.Safe.t, confirm_error) result
