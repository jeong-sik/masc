(** MCP admission and tool contracts, independent of the worker's execution
    engine. This module never creates, owns or proves cleanup of a process or
    container. The execution owner must revoke admission before cleanup. *)
type error = Invalid_contract of string | Protocol_failed of string
  | Host_refusal of Lane_addon_call_context.host_refusal
  | Invalid_observation of string | Stopped
type contract = private {
  action_tool : string option;
  tool_invocation : Lane_addon_types.tool_invocation;
  exported_tools : string list;
  tool_hooks : Lane_addon_types.tool_hook list;
  max_reply_bytes : int;
  host_requests : bool;
  selected_exact_outputs : string list;
}
val contract : action_tool:string option ->
  tool_invocation:Lane_addon_types.tool_invocation -> exported_tools:string list ->
  tool_hooks:Lane_addon_types.tool_hook list -> max_reply_bytes:int ->
  host_requests:bool ->
  (contract, error) result
val contract_of_package : Lane_addon_types.package -> (contract, error) result
val select_action_schema :
  contract -> Yojson.Safe.t -> (Yojson.Safe.t option, string) result
(** Validate an advertised action and resolve its optional Exact dependency.
    [None] leaves the action unavailable on this connection. *)

val message_offload : Agent_core.Mcp.offload
(** Where both execution owners parse and print this worker's MCP messages: a
    thread of the system-thread host. An observation can carry a whole screen. *)
type t
val create : instance_id:string -> contract:contract ->
  ?artifact_store:Lane_addon_store.t -> ?sampling_broker:Lane_addon_sampling.t ->
  unit -> t
(** Caller-admitted instance identity. A supplied observation sampling broker
    must already have been checked for this exact package/instance by its host
    factory. The owner connects with the contract's transport byte limit. *)
val initialize : t -> Agent_core.Mcp.t -> (unit, error) result
(** Takes the exact connection before initialization/discovery. A concurrent
    revoke refuses publication, even if initialization later returns. A second
    connection is refused without replacing the first; its caller still owns it.
    If revoked before its first connection, the first arriving connection is
    consumed and closed. Failed/cancelled discovery permanently revokes admission.
    Schema, exports and hooks become visible together only in Ready. *)
val revoked : t -> bool
val revoke : t -> unit
val close : t -> unit
(** Revoke and close this MCP connection. This says nothing about executor
    cleanup, child processes, profiles or resource release. *)
val exported_tools : t -> Mcp_protocol.Mcp_types.tool list
val action_schema : t -> Yojson.Safe.t option
type operator_error = Operator_unavailable | Operator_rejected | Operator_outcome_unknown
val operator_schema : t -> Yojson.Safe.t option
val observation_effect : t -> string -> Lane_addon_call_context.observation_effect
(** What the Ready worker declared on its {!Lane_addon_call_context.effects_tool}
    port for this export. An export it left out, a missing or unsupported port
    marker, a package that declares that name as an action or export, or a
    worker that is not Ready is [May_change]. MCP [readOnlyHint] never decides
    this. *)
val call_operator : ?on_dispatch:(unit -> unit) -> t ->
  admit:(unit -> (unit, operator_error) result) ->
  arguments:Yojson.Safe.t -> (Yojson.Safe.t, operator_error) result
(** Private [lane_operator] port. Only the authenticated operator HTTP boundary
    may call it. This bypasses model exports, hooks, result callbacks, receipts
    and observation retention. Errors never contain worker/request text.
    Discovery is optional, exact and atomic with Ready. A lost reply is never
    replayed. Cancellation after dispatch revokes the original connection. [admit] rechecks
    original host authority under the per-worker RPC mutex, just before send;
    the host must not hold global lifecycle locks while waiting for the reply.
    A worker that gives tickets
    ({!Lane_addon_call_context.unfinished}) answers other calls while one of
    this port or of {!call_exported_tool} goes on. All other calls hold the
    mutex until their reply. *)
val host_requests : ?on_dispatch:(unit -> unit) -> t -> after:string option ->
  (Yojson.Safe.t, error) result
val host_result : ?on_dispatch:(unit -> unit) -> t -> arguments:Yojson.Safe.t ->
  (Yojson.Safe.t, error) result
(** Private host request/result ports. Both must be advertised exactly once
    before a model-capable contract becomes Ready. They cannot be exported as
    model-facing tools or called through a contract that disabled them. *)
val explain : ?on_dispatch:(unit -> unit) -> t -> principal:Lane_addon_call_context.principal ->
  name:string -> arguments:Yojson.Safe.t -> (Lane_addon_call_context.explained option, error) result
(** What a call of this export stands for, on the private
    {!Lane_addon_call_context.explain_tool} port. [None]: the worker has no such
    port. A worker that says why the call cannot be made refuses it as
    [Rejected]. *)
val observe : ?on_dispatch:(unit -> unit) -> t -> binding:Yojson.Safe.t ->
  sources:Yojson.Safe.t -> (Lane_addon_types.output, error) result
val act : ?on_dispatch:(unit -> unit) -> t -> arguments:Yojson.Safe.t ->
  (Lane_addon_action.package_result, error) result
type result_finalizer = name:string -> arguments:Yojson.Safe.t ->
  principal:Lane_addon_call_context.principal -> result:Mcp_protocol.Mcp_types.tool_result ->
  (Mcp_protocol.Mcp_types.tool_result, string) result
(** Mandatory host receipt processing when supplied. *)
val call_exported_tool : ?on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) ->
  ?on_dispatch:(unit -> (unit, Lane_addon_call_context.host_refusal) result) ->
  ?finalize_result:result_finalizer ->
  ?stored_files:Lane_addon_stored_file.reader ->
  ?authorize:Lane_addon_call_context.mediation ->
  ?principal:Lane_addon_call_context.principal -> ?model:string -> t -> name:string ->
  arguments:Yojson.Safe.t -> (Mcp_protocol.Mcp_types.tool_result, error) result
(** Call the target through its exact initialized contract, without replay.
    [model] reaches only a worker that asks for it
    ({!Lane_addon_call_context.asks_for_caller_model}).
    [on_dispatch] runs under the RPC mutex right before each RPC of this call is
    written. A refusal here prevents the write. A call whose first RPC was
    never admitted leaves the protocol serving on cancellation. A call cancelled after it wrote
    revokes the protocol. A mediated call counts as written from its first
    RPC, the controller snapshot included, so one cancelled while its next
    RPC waits for the mutex also revokes: more than needed, never less.
    [on_result] sees each original RPC reply under the RPC mutex, and none
    that is only the ticket of a call that goes on.
    [stored_files] reads what the marked arguments name before anything is
    written, outside that mutex; its refusal is a [Host_refusal].
    After invocation succeeds, [finalize_result] runs once outside that mutex,
    before the output hooks validate its result.
    Finalization errors are post-dispatch protocol failures, never replayed.
    Cancellation always propagates to the execution owner. *)
