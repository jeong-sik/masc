(** Host-mediated machine calls. Published activity and credential policy belong here; emulator state
    stays in the worker. Exports may opt in to verified Patchbay webhook recipient context.
    Other exported tools pass through unchanged. *)
val host_tool_names : unit -> string list
(** Names no Add-on may export: masc's own tools and {!Machine_tools.names}. *)

val notify_activity : config:Workspace.config -> worker_tool:string -> unit
(** Wake what watches the machine that the worker tool moved. *)

val call :
  principal:Lane_addon_call_context.principal -> model:string option -> config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** [model] as in {!Lane_addon_tool_call.call_exported_tool_with_authority}. *)

val call_checked_webhook :
  route:Lane_addon_tool_export.webhook_route ->
  recheck:Lane_addon_call_context.dispatch_check ->
  principal:Lane_addon_call_context.principal -> config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_tool_export.t -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Requires a verified webhook recipient and checks it again together
    with [recheck] after the RPC wait. The guard performs local reads
    only. A failed check leaves the worker session intact. *)

val call_shared :
  principal:Lane_addon_call_context.principal -> config:Workspace.config ->
  name:string -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Resolve a currently attached shared export, then revalidate its exact
    installation on invocation. The caller must already have authorized this
    tool and principal. This never grants access to Keeper-private exports.
    Without an export, a shared installation that declares [name] and cannot
    serve is named with its reason. *)

val call_shared_for_account_seat :
  config:Workspace.config -> who:string -> name:string -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** As {!call_shared}, with durable participation admission for an already
    authenticated multi-account Admin or Player seat. *)

val shared_skill_owner :
  config:Workspace.config -> name:string -> Lane_addon_exports.skill_export_owner option
(** The owner whose package Skills belong to the attached shared installation
    serving [name], the installation {!call_shared} calls. Reads the same live
    export admission; [None] when no single one serves it now. *)

val release_shared_controller :
  events:Machine_addon_events.batch -> config:Workspace.config -> holder:string -> by:string ->
  reason:Machine_controller_contract.holder_departure ->
  (Mcp_protocol.Mcp_types.tool_result option, Lane_addon_exports.tool_call_error) result
(** Trusted lifecycle boundary only. The caller owns credential/lifecycle
    admission through this call; no credential lock is acquired here. [None]
    means no visible installation declares the controller tool. One that
    declares it but is starting, stopping, detaching or failed is [Unavailable]
    with its reason: its state may still hold the controller. The returned
    result preserves the worker's release outcome. *)

val dos_event_batch : author:string -> Machine_addon_events.batch
(** Lifecycle caller owns readiness and draining after credential admission. *)
