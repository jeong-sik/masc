(** x *)

val make_fields :
  authorize_read:
    ('ctx ->
    ( Workspace_utils.config
      * Lane_addon_sources.access
      * Keeper_access.caller
      * string list,
      Gql_field_error.t )
    result) ->
  authorize_patch_write:
    ('ctx ->
    ( Workspace_utils.config * Patchbay_toml.caller * Lane_addon_sources.access,
      Gql_field_error.t )
    result) ->
  authorize_patch_delete:
    ('ctx -> (Workspace_utils.config * Patchbay_toml.caller, Gql_field_error.t) result) ->
  authorize_group_write:('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_group_delete:('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_check_harness_upload:
    ('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_check_run_cancel:('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_keeper_group_assign:
    ('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_cover_generate:
    ('ctx -> (Workspace_utils.config, Gql_field_error.t) result) ->
  authorize_dock:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller
      * Keeper_access.caller,
      Gql_field_error.t )
    result) ->
  authorize_dock_targets:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_sources.access * Patchbay_toml.caller,
      Gql_field_error.t )
    result) ->
  authorize_draft:
    ('ctx -> (Workspace_utils.config * Lane_addon_sources.access, Gql_field_error.t) result) ->
  authorize_reseat:
    ('ctx -> (Workspace_utils.config * Lane_addon_sources.access, Gql_field_error.t) result) ->
  authorize_cable_passages:
    ('ctx -> (Workspace_utils.config * Lane_addon_sources.access, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list * ('ctx, unit) Gql_field_error.Schema.field list
(** Construct the [Query] fields ([patchbay], [patchbayDock],
    [patchbayDockTargets], [patchbayDraft], [patchbayReseat],
    [patchbayCablePassages]) and the six
    [Mutation] fields ([savePatch], [deletePatch], [saveKeeperGroup],
    [deleteKeeperGroup], [setKeeperGroup], [generateLaneCover]). The two dock
    fields store nothing; see {!Graphql_patchbay_dock}. [patchbayDraft] reads
    the editor's unsaved document as a patch, with the stages and cable routes
    a stored patch gets, and [patchbayReseat] reads it with another module in
    a seat it names ({!Patchbay_reseat}); neither stores anything.
    [patchbayCablePassages] reads the newest lines the passage record holds
    for one cable's two jacks ({!Patchbay_passage_store.cable_lines_at}); a
    caller that is not an operator reads the host paths in them as
    placeholders.
    It also says, for each line that added a row to a Keeper's queue, whether
    the queue holds the row at the time of the call.
    Every [Query] field may execute on a pool domain
    ([Graphql_execution.create]'s [pool_fields]): each root reads the workspace
    as a pool job already, and the fields below it take their values from that
    reading and from the caller's rights.
    Must be invoked exactly once at top level when constructing the schema so
    every [Gql_field_error.Schema.add_type] union registration executes once. *)
