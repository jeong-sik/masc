(** The endpoint one tool call runs on.

    A Keeper keeps its own sandbox, and a call may name another registered
    SSH endpoint with its [endpoint] argument. Each tool that takes the
    argument asks here, once per call, and carries the answer to path
    resolution, the Gate and dispatch. *)

type refusal =
  { class_ : Tool_result.tool_failure_class
        (** [Policy_rejection] for what the caller wrote, and
            [Dependency_unavailable] for configuration or an endpoint the
            caller did not choose. *)
  ; detail : string
  }

val requested : Yojson.Safe.t -> (string option, string) result
(** The call's [endpoint] argument: a trimmed name, or nothing. A blank name
    is an error, since reading it as the Keeper's own endpoint would run the
    call somewhere the caller did not say. *)

val resolve :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  requested:string option ->
  (Exec_ssh_endpoint.t option, refusal) result
(** The declaration the call runs on. A [remote_ssh] Keeper always gets one:
    its own endpoint when the call named nothing, the named one otherwise, as
    {!Keeper_sandbox_ssh.resolve_call_endpoint} decides. A Docker or microVM
    Keeper has no SSH endpoint and gets [None]; a name from one is refused.
    Reads the Keeper's manifest and runtime.toml, and contacts nothing. *)

val result_field : string
(** The key a tool result names its endpoint under, ["remote_endpoint"]. *)

val named_result_fields : string option -> (string * Yojson.Safe.t) list
(** The result fields of a file tool call for the other endpoint it named:
    {!result_field} with that name, or nothing for a call that ran in the
    Keeper's own sandbox, whose result stays as it was. *)

type read_route =
  { authority : Keeper_sandbox_remote_lane.read_authority option
        (** [None] is a shared Docker tree, or a microVM whose endpoint the
            read backend finds. *)
  ; named : string option
        (** The other endpoint the call named. That endpoint holds its own
            copy of the Keeper's folder, so a file read there is not the file
            of the same name in the Keeper's workspace. [None] when the call
            named nothing or spelled out the Keeper's own endpoint
            ({!Keeper_sandbox_ssh.is_own_endpoint}). *)
  }

type read_plan = private
  { named : string option  (** As in {!read_route}, known before preflight. *)
  ; workspace_root : string option
  ; declared_lookup :
      path:string -> cwd:string option ->
      (Keeper_sandbox_remote_lane.declared_lookup, string) result
  ; acquire : unit -> (Keeper_sandbox_remote_lane.read_authority option, refusal) result
  }

val plan_read :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_sandbox_remote_lane.read_authority option ->
  (read_plan, refusal) result
(** Select the exact declaration or an already captured authority. File reads
    can check their target against this selection before [acquire] runs any
    SSH preflight. Only the acquired authority may be used for dispatch. *)

val read_route :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_sandbox_remote_lane.read_authority option ->
  (read_route, refusal) result
(** Where one Read or Grep call reads. With no captured authority the call's
    own [endpoint] argument decides, through {!resolve}. A caller that
    already captured an authority keeps it, and a call that names an endpoint
    on top of one is refused: the captured endpoint is the only one that read
    may reach. *)

type write_route =
  { endpoint : Keeper_sandbox_remote.t
        (** Created and, when preflight is enabled, checked for writing. *)
  ; named : string option
        (** The other endpoint the call named, as in {!read_route}. A file
            written there is not the file of the same name in the Keeper's
            workspace. *)
  }

val write_route :
  ?turn_sandbox_factory:Keeper_sandbox_factory.t ->
  ?approved_endpoint_matches:(Exec_ssh_endpoint.t -> bool) ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  unit ->
  (write_route, refusal) result
(** Where one Edit or Write of a Keeper whose tree an endpoint owns writes.
    The call's own [endpoint] argument decides, through {!resolve}. A microVM
    Keeper, which names no endpoint, writes to its guest: the turn factory
    finds it, as {!Keeper_sandbox_remote_lane.endpoint} does. An endpoint
    that cannot be reached or fails its preflight is
    [Dependency_unavailable]. A replay must match an approved SSH
    declaration before the endpoint is created or checked. *)

val host_tree_write :
  meta:Keeper_meta_contract.keeper_meta -> args:Yojson.Safe.t -> (unit, refusal) result
(** An Edit or Write on this host's shared tree reaches no endpoint, so a
    call that names one is refused with the refusal {!resolve} gives a
    Keeper whose sandbox is not [remote_ssh]. *)

val named_by_logged_call :
  base_path:string -> keeper_name:string -> tool_name:string -> Yojson.Safe.t -> string option
(** The other endpoint a logged call named, for a record of that call.
    [Some] only when [tool_name] resolves, the way a tool call does
    ({!Keeper_tool_descriptor_resolution.descriptor_for_tool_name}), to a
    tool whose handler settles [endpoint] for its own call (Execute, Read,
    Grep, Edit, Write) and the input names an endpoint that is not the
    Keeper's own; another tool's [endpoint] key means something else and is
    not read. A record with [Some] is about the copy of the Keeper's tree
    that endpoint holds, not about the Keeper's workspace. The name is the
    one the call gave: a call the handler then refused still named it. *)
