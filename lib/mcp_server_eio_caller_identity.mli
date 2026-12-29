type owner_keeper_identity = string * string option

type direct_call_authority =
  | Catalog_policy
  | Restricted_profile
(** [Restricted_profile] means the call already passed an exact managed,
    operator or seat profile membership gate.  It does not weaken
    authentication. *)

val alias_may_rewrite_identity :
  credential_owner:string -> agent_name:string -> bool
(** Whether the workspace display alias ([Workspace.resolve_agent_name], a
    prefix scan over [agents_dir]) may replace this caller name.

    The resolved name becomes the agent the call acts as, so a prefix match
    onto an unrelated record would make the caller act as another agent.
    Answers [false] exactly when the admitted credential already owns
    [agent_name]. *)

val resolve_identity_alias :
  credential_owner:string ->
  resolve_alias:(string -> string) ->
  string ->
  string
(** The authorization subject: the caller name put through [resolve_alias]
    (the workspace display lookup) only where
    {!alias_may_rewrite_identity} allows it. *)

type t = {
  agent_name : string;
  agent_name_is_ephemeral : bool;
      (** Ephemerality of [agent_name] from the carried origin, for the
          resolved-name cache (no substring re-probe on read). *)
  bearer : Request_principal.t;
      (** The caller [Auth_gate] admitted
          (RFC a-request-reads-its-bearer-once-at-the-door, D5). *)
  has_explicit_agent_name : bool;
  owner_keeper_identity : owner_keeper_identity option;
  mode_gate_error : string option;
}

val resolve_owner_keeper_identity :
  Workspace_utils_backend_setup.config -> string -> owner_keeper_identity option
(** The Keeper whose meta file the owner name of a credential names, or [None]
    when there is none or it cannot be read. *)

val lane_access :
  owner_keeper:(unit -> owner_keeper_identity option) ->
  Request_principal.t ->
  Lane_addon_sources.access
(** The Lane authority of the caller [Auth_gate] admitted
    (RFC a-request-reads-its-bearer-once-at-the-door, D5): an Admin
    configures, and a Worker whose credential is owned by a Keeper acts as that
    Keeper. [owner_keeper] is asked for a Worker only. The tools a caller is
    listed and the calls it makes both ask here. *)

val lane_principal :
  access:Lane_addon_sources.access ->
  Request_principal.t ->
  Lane_addon_call_context.principal
(** The name an Add-on is told for a caller with that {!lane_access}. *)

val credential_caller :
  config:Workspace_utils_backend_setup.config ->
  role:Masc_domain.agent_role ->
  principal:Authz_types.Principal.t ->
  credential_owner:string ->
  agent_name:string ->
  (Goal_event_row.caller, string) result
(** Who an authenticated credential acts for, as a Goal ledger row names the
    caller. A [Worker] credential acts for the Keeper whose meta file
    [credential_owner] names, in the current schema or not, the same rule the
    Lane access of an MCP call keeps. Any other credential acts for its
    principal under the name [agent_name]: a person, or a service. [Error]
    when the Keeper registry cannot be read, so the kind is unknown. *)

val caller_agent_name_from_arguments : Yojson.Safe.t -> string option

val without_caller_marker : Yojson.Safe.t -> Yojson.Safe.t
(** The arguments without the caller marker that
    {!caller_agent_name_from_arguments} reads. The marker names the caller,
    not a tool input, so a Lane Add-on export is validated and invoked
    without it; its caller travels in the host-context envelope. Other
    underscore names stay, because an export schema may declare them. *)

val resolve :
  config:Workspace_utils_backend_setup.config ->
  tool_name:string ->
  arguments:Yojson.Safe.t ->
  identity:Client_identity.t ->
  cached_resolved_agent:(string * bool) option ->
  bearer:Request_principal.t ->
  direct_call_authority:direct_call_authority ->
  workspace_initialized:(unit -> bool) ->
  log_mcp_exn:(label:string -> exn -> unit) ->
  t
