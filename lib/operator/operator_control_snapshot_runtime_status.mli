(** Context helpers for operator control snapshots. *)

val remote_confirm_ttl_seconds : float

val remote_client_type_of_context :
  'a Operator_pending_confirm.context ->
  Operator_control_snapshot_action_log.remote_client_type
val operator_server_profile_json : Yojson.Safe.t
