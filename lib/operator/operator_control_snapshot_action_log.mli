(** Operator action-log persistence and dashboard projection. *)

type action_result_status =
  | ActionOk
  | ActionDeferred
  | ActionError

val action_result_status_to_string : action_result_status -> string

type remote_client_type =
  | Mcp_remote
  | Local_api

val remote_client_type_to_string : remote_client_type -> string

type confirmation_state =
  | Preview
  | Expired
  | Denied
  | Confirmed

val confirmation_state_to_string : confirmation_state -> string

type action_log_entry =
  { trace_id : string
  ; actor : string
  ; remote_session_id : string option
  ; remote_client_type : remote_client_type
  ; action_type : Operator_action_catalog.t
  ; target_type : Operator_action_constants.target_type
  ; target_id : string option
  ; delegated_tool : string
  ; confirmation_state : confirmation_state
  ; result_status : action_result_status
  ; latency_ms : int
  ; created_at : string
  }

val action_log_path : Workspace.config -> string
val action_log_entry_to_yojson : action_log_entry -> Yojson.Safe.t
val append_action_log : Workspace.config -> action_log_entry -> unit
val recent_actions_json : Workspace.config -> Yojson.Safe.t
