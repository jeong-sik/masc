(** Calls into a running worker: exported tools, webhooks and the operator's private calls. *)

val operator_schema : config:Workspace.config -> access:Lane_addon_sources.access ->
  instance_id:string -> expected_incarnation:string -> (Yojson.Safe.t option, Lane_addon_instance.operator_error) result

val call_operator : config:Workspace.config -> access:Lane_addon_sources.access ->
  instance_id:string -> expected_incarnation:string -> arguments:Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_instance.operator_error) result
(** Admin-only private control, pinned to the original live incarnation and
    generative connection owner. No tool receipt, trace callback, raw failure
    detail or retained observation receives its arguments/result. The source
    credential must be [Operator_configuration]; caller strings confer no
    authority. Neither entrypoint starts or adopts a worker.
    A successful call requests a new observation unless the worker's reply
    explicitly declares [Reads_only] via
    {!Lane_addon_call_context.inspect_operator_reply}.
    A caller that is cancelled while it waits, as when a screen closes over
    HTTP/2, ends neither the call nor the installation. The call runs to its
    end, also when it still waits behind another one, and its reply is handled
    as usual. The caller gets its cancellation and no answer. *)

val call_installation : config:Workspace.config -> access:Lane_addon_sources.access ->
  installation_id:string -> addon_id:string -> arguments:Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_instance.operator_error) result
(** {!call_operator} for a caller that knows the installation and not its
    worker: the call goes to the one that serves this installation now, or
    ends in [Operator_unavailable]. The installation has the id of its
    declaration, or that of its package when it was attached by hand.
    [addon_id] is the package that the arguments are for; another one is not
    called. The worker can be a later one than the last call reached, so this
    is for a package that keeps on the disk whatever its calls refer to. *)

val retain_tool_request_owner : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:Lane_addon_exports.tool_export -> scope:string -> request_id:string -> summary:Yojson.Safe.t ->
  request:Yojson.Safe.t -> (unit, Lane_addon_exports.tool_call_error) result
(** Trusted host consumer boundary, before any RPC for an original request.
    Durably binds its scope/ID and captured request to this logical installation,
    package and tool. A restarted worker on that installation retains ownership;
    a replacement installation cannot claim absence and cause redispatch.
    Current export authority is checked here and still rechecked by each call.
    This binding neither executes work nor uses an observer receipt as authority. *)

val call_checked_webhook :
  route:Lane_addon_tool_export.webhook_route ->
  on_complete:(unit -> unit) -> on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) ->
  authorize:Lane_addon_call_context.mediation -> principal:Lane_addon_call_context.principal ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Trusted host dispatch with a confirmed delivery and a mandatory
    recipient check at the worker. Ordinary calls keep global isolation. *)

val call_exported_tool_with_authority :
  on_complete:(unit -> unit) -> on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) -> authorize:Lane_addon_call_context.mediation option -> principal:Lane_addon_call_context.principal option ->
  model:string option -> config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Trusted host boundary only: principal must come from host admission,
    never from caller-supplied tool arguments. [access] still controls visibility.
    [model] is what the host asked the calling Keeper's runtime for, as
    {!Lane_addon_call_context.asks_for_caller_model} says.
    [on_result] records replies under worker RPC serialization. [on_complete]
    runs on the owner domain after mediation unwinds, including cancellation;
    caller cancellation alone does not run it. Both callbacks must be synchronous
    and must not publish effects or acquire credential admission. A completed
    worker reply also schedules observation and, when this worker has host
    requests, a host cycle. This includes worker error replies that may follow
    a durable state change; host admission refusals do not trigger a cycle. *)

val call_exported_tool_with_principal : principal:Lane_addon_call_context.principal option ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Trusted host boundary only: principal must come from verified credentials,
    never from caller-supplied tool arguments. [access] still controls visibility. *)

val call_exported_tool : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Revalidates the exact installation and schema at invocation. Reattachment
    cannot redirect a handle retained by an earlier Keeper turn. *)

val explain : principal:Lane_addon_call_context.principal ->
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Lane_addon_call_context.explained option, Lane_addon_exports.tool_call_error) result
(** What this call stands for, in the words of its worker, for whoever approves
    it. The call itself is not made. [None]: the worker does not say. An error
    says why the call cannot be made as it is, or why the worker does not
    answer. *)

val raise_after : undo:(unit -> unit) -> exn -> 'a

val with_tool_call_owner : ?abandoned:(unit -> unit) -> (unit -> 'a) -> 'a

val end_after_unknown_effect :
  sw:Eio.Switch.t -> Lane_addon_instance.manager -> Lane_addon_instance.entry -> string -> unit
