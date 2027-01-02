(** Live ownership of a host-process Addon. Uses the shared MCP protocol and
    an owned foreground process group; makes no container isolation claim.
    Requires durable admission before scheduling. Descendants leaving the group are outside
    its release receipt and need their package's explicit resource cleanup. *)
type command = { executable : string; arguments : string list }
type release = {
  instance_id : string;
  pid : int;
  started : string option;
  exit_status : Eio.Process.exit_status;
}
type error = Invalid_specification of string | Start_failed of string
  | Admission of Native_addon_lease.error
  | Protocol of Lane_addon_worker_protocol.error | Cleanup_unconfirmed of string
  | Stopped
val error_to_string : error -> string
type t
type phase = Initializing | Validating_owner | Serving | Retired
val phase : t -> phase
val process_identity : t -> Lane_addon_lifecycle.resource option
(** The actual connected child, available before discovery; not signal authority. *)
val start : sw:Eio.Switch.t -> clock:_ Eio.Time.clock ->
  grace_seconds:float -> installation_id:string -> admission:Native_addon_lease.t -> launcher:string ->
  contract:Lane_addon_worker_protocol.contract -> command:command ->
  ?cwd:Eio.Fs.dir_ty Eio.Path.t -> ?env:string array ->
  ?artifact_store:Lane_addon_store.t ->
  ?on_created:(t -> (unit, string) result) -> unit -> (t, error) result
(** The switch belongs to the host owner, not a Keeper turn. Calls are admitted
    only after discovery and exact kernel-owner validation succeed. Instance ID
    comes from [admission]; [launcher] is the trusted installed host executable.
    Scheduling transfers this claim to one host owner; before scheduling, errors
    or cancellation leave retirement to the caller. [on_created] runs before discovery and can
    retain this exact handle or request stop while initialization is blocked.
    Cancellation of startup or an operation requests background cleanup and
    propagates. No retry.
    Call and lifecycle operations run on the host owner's Eio domain.
    The child's stderr is a pipe this worker reads to its end; each line is
    kept in the system log under [installation_id] and the instance ID. *)
val request_stop : t -> unit
(** Non-blocking revocation and stop request, including from [on_created]. *)
val stop : t -> (release, error) result
(** Revoke first, then terminate/reap the owned group. A release is returned
    only after exact child exit, durable retirement and admission settlement.
    Retirement and owned-group cleanup run concurrently so a launcher holding
    its gates cannot prevent its own termination. Neither alone proves release.
    Repeated calls await the same child completion, then retry idempotent
    retirement of this exact admission and reread settlement. A failed durable
    write is not a permanent child-cleanup result. No command is restarted. *)
val release : t -> (release, error) result option
(** A confirmed receipt remains evidence for this original incarnation after
    replacement. An exited child with unconfirmed retirement remains retryable
    through this same handle. Pending checks may yield for kernel/file writes
    and observations; they never admit a new execution. *)
val await_completion : t -> (release, error) result
(** Waits until the owned child has ended, through [stop] or on its own. It
    neither requests stop nor confirms retirement; [stop] still does both. *)
val exported_tools : t -> Mcp_protocol.Mcp_types.tool list
val action_schema : t -> Yojson.Safe.t option
val operator_schema : t -> Yojson.Safe.t option
val observation_effect : t -> string -> Lane_addon_call_context.observation_effect
val call_operator : t -> admit:(unit -> (unit, Lane_addon_worker_protocol.operator_error) result) -> arguments:Yojson.Safe.t ->
  (Yojson.Safe.t, Lane_addon_worker_protocol.operator_error) result
val host_requests : t -> after:string option -> (Yojson.Safe.t, error) result
val host_result : t -> arguments:Yojson.Safe.t -> (Yojson.Safe.t, error) result
val observe : t -> binding:Yojson.Safe.t -> sources:Yojson.Safe.t ->
  (Lane_addon_types.output, error) result
val act : t -> arguments:Yojson.Safe.t -> (Lane_addon_action.package_result, error) result
val explain : t -> principal:Lane_addon_call_context.principal -> name:string -> arguments:Yojson.Safe.t ->
  (Lane_addon_call_context.explained option, error) result
val call_exported_tool : ?on_result:(Mcp_protocol.Mcp_types.tool_result -> unit) ->
  ?on_dispatch:(unit -> (unit, Lane_addon_call_context.host_refusal) result) ->
  ?finalize_result:Lane_addon_worker_protocol.result_finalizer ->
  ?stored_files:Lane_addon_stored_file.reader ->
  ?authorize:Lane_addon_call_context.mediation ->
  ?principal:Lane_addon_call_context.principal -> ?model:string -> t -> name:string ->
  arguments:Yojson.Safe.t -> (Mcp_protocol.Mcp_types.tool_result, error) result
(** Finalization uses the shared protocol's original-call and no-replay contract.
    A cancellation after the call wrote to the worker requests cleanup of this
    same native owner; one before it wrote anything leaves the owner serving. *)
