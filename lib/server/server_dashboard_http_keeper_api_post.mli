(** Keeper HTTP API POST handlers and runtime-trace helpers. *)

module Http = Http_server_eio

include module type of Server_dashboard_http_keeper_api_types

val json_list_length : Yojson.Safe.t -> int

(** Operator-initiated deliberation on behalf of [keeper]. The run is owned by
    the keeper named in the route, so its wake, board post and chat delivery
    are indistinguishable from a self-initiated run; the prompt, preset and
    topology come from the request body. Omitted preset/topology fall back to
    the tool's own defaults; validation stays in the tool so this endpoint
    cannot drift from what a keeper-side call would accept. *)
val handle_keeper_fusion_post :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val handle_keeper_operator_note_post :
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit

val handle_keeper_board_attention_quarantine_recovery_post :
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  keeper_name:string ->
  raw_partition_id:string ->
  string ->
  unit

val stat_json_of_path : string -> Yojson.Safe.t
val agent_core_checkpoint_summary_json :
  source_kind:string ->
  snapshot_id:string ->
  path:string ->
  is_current:bool ->
  string Keeper_checkpoint_store.checkpoint_summary ->
  Yojson.Safe.t
val keeper_checkpoint_inventory_json :
  Workspace.config -> string -> [ `Not_found | `OK ] * Yojson.Safe.t

include module type of Server_dashboard_http_keeper_runtime_manifest_scan

val keeper_runtime_trace_json :
  Workspace.config ->
  string ->
  ?trace_id:string ->
  ?turn_id:int ->
  ?cursor:string ->
  ?limit:int ->
  unit ->
  [ `Not_found | `OK | `Bad_request | `Conflict ] * Yojson.Safe.t

val handle_keeper_checkpoints_post :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val refresh_keeper_execution_surfaces :
  config:Workspace_utils.config ->
  name:String.t ->
  Keeper_lifecycle_events.lifecycle_event ->
  Server_dashboard_http_keeper_api_lifecycle_post.surface_refresh
val invalidate_keeper_execution_surfaces :
  config:Workspace_utils.config -> unit -> unit

(** A checked [max_context_override] value: [null] clears the cap, a
    positive integer sets it. *)
type max_context_override_change =
  | Clear_max_context_override
  | Set_max_context_override of int

(** Pure validation of a dashboard config patch body: duplicate keys, the
    allowed-field list, and per-field types/contracts. [remote_endpoint] is
    checked for shape only -- a non-blank string, or null to detach it;
    whether the name is declared under [exec.ssh.endpoints] and whether the
    profile admits an endpoint at all are decided by [Keeper_turn_up_args.parse]
    on the apply path. [Ok patch] means {!handle_keeper_config_post} would
    proceed to apply [patch.config_fields]. [confirm_context_shrink] defaults
    to [false]; [expected_config_revision] is parsed and required by the
    handler before this check and is only kept out of [config_fields] here. *)
type dashboard_config_patch = {
  confirm_context_shrink : bool;
  max_context_override : max_context_override_change option;
      (** [None] when the patch does not send the field. *)
  config_fields : (string * Yojson.Safe.t) list;
      (** The patch without its two control fields, in request order. *)
}

val validate_dashboard_config_patch :
  (string * Yojson.Safe.t) list ->
  (dashboard_config_patch, string) result

(** [context_shrink_of_patch ~meta patch] is [Some (previous_display, new_value)]
    when [patch] reduces the keeper's context window below its current
    setting (introduces a cap where there was none, or lowers an existing cap),
    else [None]. Used by {!handle_keeper_config_post} to require an explicit
    [confirm_context_shrink] acknowledgement before applying a shrink. *)
val context_shrink_of_patch :
  meta:Keeper_meta_contract.keeper_meta ->
  dashboard_config_patch ->
  (string * int) option

val handle_keeper_config_post :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit

val handle_keeper_secrets_post :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val handle_keeper_github_login_post :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> unit

val handle_keeper_github_token_post :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val handle_keeper_oauth_login_post :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val handle_keeper_identity_refresh_post :
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit

val handle_keeper_identity_switch_post :
  Mcp_server.server_state ->
  actor:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit

type lifecycle_action = Server_dashboard_http_keeper_api_lifecycle_post.lifecycle_action =
  | Lifecycle_boot
  | Lifecycle_up
  | Lifecycle_shutdown
  | Lifecycle_reset
  | Lifecycle_clear

val handle_keeper_lifecycle_post :
  ?body_str:string ->
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  action:lifecycle_action ->
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit

val handle_keeper_directive_post :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit
(** A resume body requires a stable [operator_operation_id]; raw
    action-only resume is rejected. *)

val handle_keeper_bulk_directive_post :
  sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Time.clock ->
  Mcp_server.server_state ->
  string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  string ->
  unit
(** Pause/wakeup accept a [names] list. Resume accepts a [targets] list whose
    entries carry [name] and [operator_operation_id]. *)

module For_testing : sig
  val respond_config_refusal :
    request:Httpun.Request.t ->
    Http_reqd.t ->
    name:string ->
    refusal:Keeper_turn_up_update.refusal ->
    receipt:Yojson.Safe.t option ->
    unit

  val github_login_stream_request_headers : Httpun.Request.t -> Httpun.Headers.t
  val github_login_stream_frame : string -> Yojson.Safe.t -> string

  val parse_resume_request :
    Yojson.Safe.t -> (string, string) result

  val parse_bulk_resume_requests :
    Yojson.Safe.t -> ((string * string) list, string) result
end
