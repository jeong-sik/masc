(** GraphQL Patchbay & Keeper Groups projection and mutation resolvers.

    Private helper module owned by {!Graphql_api}. Reads and mutates server-owned
    TOML configurations under the workspace's resolved config root
    ([Config_dir_resolver.resolve_for_base_path]):
    - [<config_root>/groups/<id>.toml] via {!Keeper_group_config}
    - [<config_root>/patches/<id>.toml] via {!Patchbay_toml}
    - [<config_root>/patchbay-state.json] via {!Patchbay_engine.state_of_yojson}
      (absent [ENOENT] falls back to [empty_state] with [stateError = None];
      any read, JSON, or schema error surfaces explicitly in [stateError])
    - [<config_root>/lane-addons/*.toml] via {!Lane_addon_config.load}
      (declarative read-only; never starts workers)
    - MCP tool names from {!Config.all_tool_names} and
      {!Tool_dispatch.all_registered_names}.

    Every GraphQL enum exposed here is a payload-free closed sum annotated with
    [[@@deriving enumerate]] because [graphql] 0.14.0 compares enum values by
    physical equality ([==]).

    Blocking filesystem work runs inside {!Domain_pool_ref.submit_io_or_inline}. *)

type lane_cover_generator = {
  is_available : unit -> bool;
  generate :
    base_path:string -> prompt:string -> (string * string, string) result;
}

val with_lane_cover_generator_for_test :
  lane_cover_generator -> (unit -> 'a) -> 'a
(** Temporarily override the process-level lane cover image generator while
    executing a callback, restoring the previous override via [Fun.protect]. *)

val make_fields :
  authorize_read:
    ('ctx -> (Workspace_utils.config * Lane_addon_sources.access, string) result) ->
  authorize_patch_write:
    ('ctx -> (Workspace_utils.config * Patchbay_toml.caller, string) result) ->
  authorize_patch_delete:
    ('ctx -> (Workspace_utils.config * Patchbay_toml.caller, string) result) ->
  authorize_group_write:('ctx -> (Workspace_utils.config, string) result) ->
  authorize_group_delete:('ctx -> (Workspace_utils.config, string) result) ->
  authorize_keeper_group_assign:
    ('ctx -> (Workspace_utils.config, string) result) ->
  authorize_cover_generate:
    ('ctx -> (Workspace_utils.config, string) result) ->
  authorize_dock:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller,
      string )
    result) ->
  authorize_dock_targets:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller,
      string )
    result) ->
  authorize_draft:('ctx -> (Workspace_utils.config, string) result) ->
  authorize_reseat:('ctx -> (Workspace_utils.config, string) result) ->
  ('ctx, unit) Graphql.Schema.field list * ('ctx, unit) Graphql.Schema.field list
(** Construct the [Query] fields ([patchbay], [patchbayDock],
    [patchbayDockTargets], [patchbayDraft], [patchbayReseat]) and the six
    [Mutation] fields ([savePatch], [deletePatch], [saveKeeperGroup],
    [deleteKeeperGroup], [setKeeperGroup], [generateLaneCover]). The two dock
    fields store nothing; see {!Graphql_patchbay_dock}. [patchbayDraft] reads
    the editor's unsaved document as a patch, with the stages and cable routes
    a stored patch gets, and [patchbayReseat] reads it with another module in
    a seat it names ({!Patchbay_reseat}); neither stores anything.
    Must be invoked exactly once at top level when constructing the schema so
    every [Graphql.Schema.add_type] union registration executes once. *)
