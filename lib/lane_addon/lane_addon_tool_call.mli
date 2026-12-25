(** Calls into a running worker: exported tools, captured requests, webhooks and the operator's private calls. *)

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
    {!Lane_addon_call_context.inspect_operator_reply}. *)

val retain_tool_request_owner : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:Lane_addon_exports.tool_export -> scope:string -> request_id:string -> summary:Yojson.Safe.t ->
  request:Yojson.Safe.t -> (Lane_addon_tool_request_owner.holder, Lane_addon_exports.tool_call_error) result
(** Trusted host consumer boundary, before any RPC for an original request.
    Durably binds its scope/ID and captured request to this logical installation,
    package and tool. A restarted worker on that installation retains ownership;
    a replacement installation cannot claim absence and cause redispatch, and is
    told [Another_installation] ({!Lane_addon_tool_request_owner.hold}).
    Current export authority is checked here and still rechecked by each call.
    This binding neither executes work nor uses an observer receipt as authority. *)

type tool_request_destination = private {
  installation_id : string;
  package_id : string;
  tool : string;
  source_revision : Agent_core_sha256.t;
  configuration_revision : string;
  max_reply_bytes : int;
  (** The destination package's declared worker frame. Arguments the host
      sends this destination must measure at most this many
      {!Lane_addon_host_delivery.arguments_bytes}. *)
}

val with_tool_request_destination :
  config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:Lane_addon_exports.tool_export ->
  publish:(tool_request_destination -> ('a, Lane_addon_exports.tool_call_error) result) ->
  ('a, Lane_addon_exports.tool_call_error) result
(** Trusted host publication of new configured work. Hold configuration then
    action serialization; strictly reread the actual complete declaration set
    and revalidate its enabled state, semantic revision, package and live export
    before invoking [publish]. A committed Off/save cannot borrow a stale cached
    reconciliation. The callback may yield only for local original journal
    publication/recovery, never call Runtime or execute a worker/model/domain
    effect. It runs cancellation-protected after lock acquisition; exceptions
    release the locks without poisoning the shared action serializer. Caller
    cancellation joins the actual owner task through local publication and
    lock release before returning, including calls from a pool worker. An error
    may follow publication, requiring strict original recovery. The destination
    is not authority for an effect after the callback returns. *)

val capture_tool_request_owner : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export:Lane_addon_exports.tool_export -> scope:string -> request_id:string ->
  capture:(tool_request_destination -> ('a * Yojson.Safe.t * Yojson.Safe.t, string) result) ->
  ('a, Lane_addon_exports.tool_call_error) result
(** New configured work only. Under the shared configuration/action serializers,
    revalidate the live export and freshly read enabled declaration, invoke the pure host
    capture factory with its original destination/revisions, and durably retain
    the request and summary it returns, in that order after the host value,
    before returning the host value. The callback must not yield,
    perform effects or call Runtime. A failed publication may already be visible;
    discover the original ID rather than minting another one. This does not
    dispatch, commit or authorize a later RPC. Manual/missing/conflicting
    configuration is refused rather than supplying invented revisions. *)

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
  config:Workspace.config -> access:Lane_addon_sources.access -> reserved:string list ->
  export:Lane_addon_exports.tool_export -> arguments:Yojson.Safe.t ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Trusted host boundary only: principal must come from host admission,
    never from caller-supplied tool arguments. [access] still controls visibility.
    [on_result] records replies under worker RPC serialization. [on_complete]
    runs on the owner domain after mediation unwinds, including cancellation;
    caller cancellation alone does not run it. Both callbacks must be synchronous
    and must not publish effects or acquire credential admission. A completed
    worker reply also schedules observation and, when this worker has host
    requests, a host cycle. This includes worker error replies that may follow
    a durable state change; host admission refusals do not trigger a cycle. *)

val call_captured_tool_request : config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list -> export:Lane_addon_exports.tool_export ->
  installation_id:string -> package_id:string -> tool:string ->
  configuration_revision:string -> original:Lane_addon_tool_request_owner.Record.t ->
  prepare_arguments:(max_reply_bytes:int -> (Yojson.Safe.t, string) result) ->
  (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result
(** Call the original configured tool while holding the existing configuration
    and action serializers from fresh complete declaration verification through
    the worker RPC. Validate the immutable logical destination and semantic
    configuration revision, plus the original owner record, before the call.
    The record of that ID is read again and must name the same installation,
    package, tool, digest and summary; an absent record or one naming anything
    else is [Unavailable]. Then [prepare_arguments] purely prepares the wire
    command on the I/O executor, using this same declaration's current reply
    frame. Its refusal is a pre-dispatch [Host_refusal]. It must not mutate
    state or perform I/O. The request body is neither read nor written here.
    Raw source revision stays original provenance; formatting does not transfer
    an original request. The host caller still restores physical input authority
    and publishes its dispatch intent first. No model is called by this port;
    the request worker only retains or reads its original host request. *)

val reconcile_captured_exact_replacement : config:Workspace.config ->
  access:Lane_addon_sources.access -> reserved:string list -> export:Lane_addon_exports.tool_export ->
  original:Lane_addon_tool_request_owner.Record.t -> request:Lane_addon_exact.request ->
  (Lane_addon_exact.replacement_reconciliation, Lane_addon_exports.tool_call_error) result
(** Trusted ending-only host boundary. Under the actual complete configured
    destination's configuration/action serializers, confirm this original's
    logical owner, ID, retained record and complete Exact body through the
    registered host authority. The complete request must hold its captured
    schema; there is no current-package schema fallback. The current declaration
    may be a new semantic revision of that same installation/package/tool. After releasing those
    serializers, reconcile under the real Exact claim and freshly recheck the
    original's physical owner, input binding and Runtime replacement authority.
    No worker RPC, runner or model is invoked. No caller-supplied current
    revision or refusal payload grants an ending. Existing unknowns and actual
    terminals keep their evidence; no Memory or source ACK is authorized. *)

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

val raise_after : undo:(unit -> unit) -> exn -> 'a

val with_tool_call_owner : ?abandoned:(unit -> unit) -> (unit -> 'a) -> 'a

val end_after_unknown_effect :
  sw:Eio.Switch.t -> Lane_addon_instance.manager -> Lane_addon_instance.entry -> string -> unit
