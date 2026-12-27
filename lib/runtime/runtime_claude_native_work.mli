(** What the client does by itself in a turn: its own tool calls, heartbeats and retries. *)

type native_call_owner =
  { observation : Runtime_native_tools.observation
  ; scope : Runtime_claude_frame.assistant_scope
  ; envelope_uuid : string
  ; ordinal : int
  }

type native_call_state =
  | Native_open of native_call_owner
  | Native_closed of native_call_owner
  | Native_ambiguous

type heartbeat =
  { uuid : string
  ; progress_id : string
  ; parent_id : string
  ; tool_name : string
  ; elapsed_seconds : int
  }

type agent_retry_frame =
  { retry_uuid : string
  ; progress_id : string
  ; parent_id : string
  ; subagent_type : string
  ; note : Runtime_native_tools.retry_note option
  }

type observed_progress =
  | Heartbeat_frame of heartbeat
  | Agent_retry_frame of agent_retry_frame

type retry_binding =
  { progress_id : string; agent : Runtime_native_tools.retry_agent; mutable pending : bool }

type native_call_registry =
  { calls : (string, native_call_state) Hashtbl.t
  ; progress_uuids : (string, observed_progress) Hashtbl.t
  ; retry_bindings : (string, retry_binding) Hashtbl.t
  ; native_posture : Runtime_native_tools.posture
  }

type native_start =
  | Native_start_new
  | Native_start_active_replay
  | Native_start_closed_replay
  | Native_start_conflict

val observe_native_start :
  native_call_registry -> scope:Runtime_claude_frame.assistant_scope -> uuid:string ->
  ordinal:int -> Runtime_native_tools.observation -> native_start

val finish_native_call :
  native_call_registry -> scope:Runtime_claude_frame.assistant_scope option -> string ->
  Runtime_native_tools.observation option

type heartbeat_ignored =
  | Not_heartbeat
  | Malformed_heartbeat
  | Other_session
  | Replayed_heartbeat
  | Conflicting_heartbeat
  | No_active_root_call

type heartbeat_projection =
  | Heartbeat_observed of Runtime_native_tools.action_identity * int
  | Heartbeat_ignored of heartbeat_ignored

val project_native_heartbeat :
  native_call_registry -> expected_session_id:string -> (string * Yojson.Safe.t) list ->
  heartbeat_projection

type retry_projection =
  | Retry_observed of Runtime_native_tools.action_identity * Runtime_native_tools.retry_observation
  | Retry_ignored

val project_agent_retry :
  native_call_registry -> expected_session_id:string -> (string * Yojson.Safe.t) list ->
  retry_projection
