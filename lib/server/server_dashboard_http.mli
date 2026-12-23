(** Server_dashboard_http — Dashboard HTTP handlers (facade).

    Runtime-includes these sub-modules so callers reach the
    dashboard surface through a single namespace:
    - {!Server_dashboard_http_runtime_info}
    - {!Server_dashboard_http_composite_enrich}

    Plus its own helpers and types — board / memory /
    Gate / verification /
    keeper composite / operator
    action+confirm HTTP route entries.

    Reached via [open Server_dashboard_http] in the two route modules
    (server_routes_http_routes_dashboard,
    server_routes_http_routes_keeper_gate), and via dotted call from
    server_runtime_bootstrap. *)

include module type of struct
  include Server_dashboard_http_runtime_info
end

(** {1 Approval-resolve HTTP error} *)

type approval_resolve_http_error =
  | Bad_request of string
  | Gone of Keeper_approval_queue.resolve_error
  | Unavailable of Keeper_approval_queue.resolve_error

val approval_resolve_http_error_to_string :
  approval_resolve_http_error -> string

(** {1 Board / memory / Gate HTTP entries} *)

val scoped_gate_http_json :
  Httpun.Request.t ->
  base_path:string ->
  keepers:string list ->
  decides:(string -> bool) option ->
  principal:(string -> string option) ->
  Yojson.Safe.t
(** The Gate queue and history of the Keepers one reader may read, computed
    for that request. *)

val dashboard_scheduled_automation_http_json :
  config:Workspace.config -> Yojson.Safe.t
(** The fleet list of the schedule projection, cached and offloaded: the
    answer to [GET /api/v1/dashboard/scheduled-automation] with no selector.
    The route calls {!dashboard_scheduled_automation_query_http_json}, which
    delegates here. *)

val dashboard_scheduled_automation_query_http_json :
  config:Workspace.config -> Httpun.Request.t -> Yojson.Safe.t
(** Query-aware owner for the scheduled-automation route. With no selector it
    delegates to {!dashboard_scheduled_automation_http_json}.
    [active_only=true] answers the active-only list, cached the same way. A
    [payload_target], a [cursor] and an exact [schedule_id] lookup read the
    schedule store without populating a client-controlled cache key. *)

type scheduled_automation_http_response =
  | Scheduled_automation_payload of Dashboard_cache.cached_payload
  | Scheduled_automation_json of Yojson.Safe.t

val dashboard_scheduled_automation_query_http_response :
  config:Workspace.config -> Httpun.Request.t -> scheduled_automation_http_response
(** Pre-encoded payload variant of {!dashboard_scheduled_automation_query_http_json}
    for cached list reads so HTTP responses reuse prepared encodings and ETags. *)

val dashboard_gate_resolve_http_json :
  ?workspace_config:Workspace.config ->
  base_path:string ->
  reviewer:(keeper:string -> Authz_types.User_id.t option) ->
  args:Yojson.Safe.t ->
  unit ->
  (Yojson.Safe.t, approval_resolve_http_error) result

val dashboard_gate_retry_http_json :
  workspace_config:Workspace.config ->
  base_path:string ->
  requested_by:string ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, string) result

val dashboard_gate_rule_delete_http_json :
  base_path:string ->
  deleted_by:string ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, string) result

val dashboard_schedule_prune_http_json :
  config:Workspace_utils.config ->
  operator_name:string ->
  (Yojson.Safe.t, string) result

(** {1 Verification + goals} *)

val install_goal_projection_observer : unit -> unit
(** After Goal rows, audit events, the verification ledger or the measurement
    store commit: drop the workspace's planning projection, then announce
    {!Goal_projection_broadcast.changed_event} to its observers. *)

(** {1 Keeper composite} *)

val dashboard_keeper_composite_json :
  config:Workspace.config ->
  Keeper_registry.registry_entry ->
  Yojson.Safe.t

(** {1 Operator digest, action and confirm} *)

val operator_digest_http_json :
  state:Mcp_server.server_state ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  actor:string option ->
  (Yojson.Safe.t, string) result
(** The workspace's digest, read when it is asked on a pool worker. [actor]
    chooses which waiting confirmations are listed as visible. *)

val legacy_operator_keeper_caller : unit -> Keeper_access.caller

val operator_action_http_json :
  ?keeper_caller:Keeper_access.caller ->
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  authorized_actor:string ->
  Httpun.Request.t ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, string) result

val operator_action_for_caller_http_json :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  caller:Auth_gate.authenticated ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, string) result
(** Uses the already admitted caller, including whether a human Admin
    signed in through a browser session. *)

val operator_confirm_http_json :
  ?keeper_caller:Keeper_access.caller ->
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  authorized_actor:string ->
  Httpun.Request.t ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, Operator_control.confirm_error) result

val operator_confirm_for_caller_http_json :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  caller:Auth_gate.authenticated ->
  args:Yojson.Safe.t ->
  (Yojson.Safe.t, Operator_control.confirm_error) result
(** Confirms with the caller admitted by {!Auth_gate}. *)

val operator_error_json : string -> Yojson.Safe.t
