(** The tools and Skills the running instances export, and the last observation behind an exported tool. *)

type tool_export = Lane_addon_tool_export.t = private
  { owner : Lane_addon_tool_export.owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }

type tool_call_error = Unavailable of string | Outcome_unknown of string
  | Host_refusal of Lane_addon_call_context.host_refusal

type export_snapshot = {
  exports : tool_export list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
(** The usable exports, the names left out because they are claimed twice, and,
    from the same read, every visible non-detached installation that cannot
    serve now. A caller that finds no export for a name reports its conflict
    or its declaring [unready] installations instead of absence. *)

type serving
(** What the visible public installations serve at one moment, and which of them
    cannot serve. Nothing in it changes afterwards. *)

val serving_now : config:Workspace.config -> access:Lane_addon_sources.access -> serving
(** Reads the live workers on the domain that owns them. Its cost there is one
    step per installation and not per exported tool. *)

val exports_of_serving : ?principal:Lane_addon_call_context.principal ->
  reserved:string list -> serving -> export_snapshot
(** {!tool_export_snapshot} of that moment. MCP supplies the verified principal
    to restrict providers before resolving conflicts and reporting unavailable
    installations. Internal inventory reads keep the full visible set. *)

val tool_export_snapshot : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> export_snapshot
(** Reads initialized live workers only; does not start or recover installations.
    The caller supplies the complete reserved host namespace. A name that two
    visible installations export, or that a host tool already has, is left out
    of [exports] and listed in [conflicts]; every other export stays usable.
    Visibility follows verified caller authority; an installation the caller
    cannot read is in no list. Public tools only: the exports and unready
    installations of MCP tool packages. Browser services are read with
    {!Lane_addon_browser_service.browser_service_reading}. The owning domain
    only takes {!serving_now}; the caller's domain does the rest. *)

val webhook_exports : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> route:Lane_addon_tool_export.webhook_route ->
  Lane_addon_tool_export.snapshot
(** Host-directed delivery only. Restrict the visible public exports to
    the original installation before checking for name collisions. *)

val webhook_availability : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> route:Lane_addon_tool_export.webhook_route ->
  Lane_addon_tool_export.webhook_availability
(** Classify a directed route and any replacement using one live inventory. *)

type skill_export_owner = Declaration of string | Instance of string

type skill_export = {
  owner : skill_export_owner;
  instance_id : string;
  package : Lane_addon_types.package;
}

val skill_source_id : skill_export_owner -> string

val withheld_skill_sources : config:Workspace.config -> access:Lane_addon_sources.access -> string list
(** The {!skill_source_id} of every installation whose tools this authority may
    not have. Its Skills say how to use tools that are not there. *)

val register_skill_export_handler :
  (config:Workspace.config -> skill_export list -> (unit, string) result) -> unit
(** Server publication bridge for package-declared Skills. The callback receives
    applied package state, including manual installations. It never becomes a
    Keeper turn prerequisite. Bodies are not inserted into Keeper instructions. *)

val exported_tool_names : config:Workspace.config -> string list
(** Deduplicated names of public tools exported by live ready MCP tool
    installations under [config]. Returns [[]] when no manager is active. *)

type tool_execution = {
  export : tool_export;
  installation_id : string option;
  (** [None] for a manual attachment with no declaration owner. *)
  package_id : string;
  configuration_revision : string option;
  (** [None] for a manual attachment; otherwise the applied semantic revision. *)
  exact_waiting : Lane_addon_instance.exact_wait list;
  last_cycle_at : float option;
  (** [None] until a host cycle has completed. *)
  host_issue : Lane_addon_instance.host_issue option;
  (** [None] if the last cycle reported no host issue, including before its
      first cycle; this is not evidence of a successful provider call. *)
}

type tool_execution_snapshot = {
  serving : tool_execution list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}

val tool_execution_snapshot : config:Workspace.config -> access:Lane_addon_sources.access ->
  reserved:string list -> tool_execution_snapshot
(** The same live export admission as {!tool_export_snapshot}, with the
    original package/installation and typed last-cycle waits. Reads only the
    existing manager on its owner domain; no retained-store scan, worker RPC,
    reconciliation or model call. A later invocation still checks authority. *)

val tool_execution_skill_owner : tool_execution -> skill_export_owner
(** The owner the installation serving this export publishes its package
    Skills under ({!skill_source_id}): its declaration, or the instance itself
    for a manual attachment. *)

type export_observation = {
  instance_id : string;
  observation_seq : int;
  max_bytes : int;
  refreshing : bool;
  output : Lane_addon_types.output;
}
(** Why the observation of an export cannot be read now. *)

type export_refusal =
  | Unready_installations of Lane_addon_unready.t * Lane_addon_unready.t list
      (** The visible installation exporting the name cannot serve, or every
          one that does is detaching with no replacement serving. *)
  | Not_yet_observed of { installation : string; package_id : string }
      (** The serving installation has not completed an observation yet. *)
  | Ambiguous_installations of string list
      (** More than one visible installation serves the name. *)

val export_refusal_message : export_refusal -> string
(** The refusal for any caller; see {!Lane_addon_unready.message}. *)

val observation_for_export :
  config:Workspace.config -> access:Lane_addon_sources.access -> name:string ->
  (export_observation option, export_refusal) result
(** Read the last completed observation of the visible installation exporting
    [name], without an RPC or starting a worker. No installation is [None];
    the refusal tells a starting or failed installation from one that is
    serving and not yet observed, and from an ambiguous name. *)

val skill_export_owner :
  installation_id:string option -> instance_id:string -> skill_export_owner

val skill_export_handler :
  (config:Workspace.config -> skill_export list -> (unit, string) result) option ref

val serves_public_tools : Lane_addon_types.worker_service -> bool

val browser_reading_exports : Lane_addon_instance.live_reading -> Lane_addon_tool_export.t list

val export_current :
  ?principal:Lane_addon_call_context.principal ->
  reserved:string list -> Lane_addon_instance.live_reading -> tool_export -> bool
(** Recheck a held tool with the same caller policy used for discovery. *)

val ended_export : Lane_addon_instance.live_reading -> tool_export -> tool_call_error

val current_reading :
  config:Workspace_utils_backend_setup.config -> access:Lane_addon_sources.access ->
  Lane_addon_instance.live_reading

val directed_exports :
  Lane_addon_instance.live_reading -> reserved:string list ->
  route:Lane_addon_tool_export.webhook_route -> Lane_addon_tool_export.snapshot
