(** Capability_registry — canonical tool/capability SSOT.

    Public MCP tools and internal agent-facing tool surfaces are
    projections over one capability inventory. Some surfaces
    intentionally reuse the same tool name with a narrower schema
    (e.g. spawned-agent projections).

    Static inventory entries retain the declared backend for each
    projection, including the public names that differ from it. *)

(** {1 Audience / surface} *)

type audience =
  | External_mcp_client
  | Spawned_managed_agent
  | Keeper_agent

type surface =
  | Public_mcp
  | Spawned_agent_mcp
  | Keeper

val surface_to_string : surface -> string
(** Stable ["public_mcp"] / ["spawned_agent_mcp"] / ... names used
    in JSON snapshots and dashboard payloads. *)

(** {1 Projections + capabilities} *)

type projection = {
  surface : surface;
  tool_name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  backend_tool_name : string;
}

type capability_def = {
  capability_id : string;
  audiences : audience list;
  supports_audit_evidence : bool;
  supports_direct_user_discovery : bool;
  projections : projection list;
}

type capability_seed = {
  capability_id : string;
  audiences : audience list;
  supports_audit_evidence : bool;
  supports_direct_user_discovery : bool;
  projection : projection;
}

(** {1 Seed / capability builders} *)

val all_projection_seeds_from :
  Masc_domain.tool_schema list -> capability_seed list
(** Combine public and keeper seeds into one flat list keyed off
    [public_tool_source_schemas] (the canonical public schema list
    owned by [Tool_help_registry]). *)

val all_capabilities_from :
  Masc_domain.tool_schema list -> capability_def list
(** Group {!all_projection_seeds_from} by [capability_id]. Duplicate
    surface/name projections are rejected. *)

(** {1 Public surface accessors} *)

val canonical_tool_schemas_from :
  Masc_domain.tool_schema list -> Masc_domain.tool_schema list
(** Canonicalized full tool inventory. Duplicate names are rejected. Public
    surface membership is projected separately through {!surface}. *)

val visible_tool_schemas_from :
  ?include_hidden:bool ->
  Masc_domain.tool_schema list ->
  Masc_domain.tool_schema list
(** [canonical_tool_schemas_from] filtered through [Tool_catalog.is_visible].
    [include_hidden] defaults to [false]. *)

(** {1 Snapshot} *)

type inventory_row = private {
  name : string;
  backend : string;
  description : string;
  domain : Tool_domain.t;
  surfaces : surface list;
}

val inventory_from : Masc_domain.tool_schema list -> inventory_row list * Yojson.Safe.t
(** Inventory rows sorted by name and per-surface counts and name lists.
    Raw schemas supply their descriptions. Projected names carry the
    backend domain. Refuse duplicate projections, conflicting backends
    or missing built-in definitions before serving a partial inventory. *)
