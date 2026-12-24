(** GraphQL Patchbay & Keeper Groups projection and mutation resolvers.

    Private helper module owned by {!Graphql_api}. Reads and mutates server-owned
    TOML configurations under the workspace's resolved config root
    ([Config_dir_resolver.resolve_for_base_path]):
    - [<config_root>/groups/<id>.toml] via {!Keeper_group_config}
    - [<config_root>/patches/<id>.toml] via {!Patchbay_toml}
    - [<config_root>/patchbay-goal-producer.json] via
      {!Patchbay_goal_producer.stopped} ([goalProducerHold]: why the last
      pass stopped, as a ledger that could not be read or a pass that raised,
      or why the file cannot be read; [null] while the producer reads on)
    - [<config_root>/lane-addons/*.toml] (declarative read-only; never starts
      workers), the MCP tool names, the Keeper profiles, the goals, the
      sub-boards and the schedules via {!Patchbay_offered_jacks.load}, which
      names the jacks outside a patch. The person's MCP tool
      [masc_my_patch_jacks] offers the same out jacks and refused group and
      add-on files for the same access and reader; an Admin's browser reads
      as the operator, a PAT never does.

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

type group_goal_check =
  | Group_goals_exist
  | Group_goals_missing of string list
  | Group_goals_unverifiable of Goal_store.unavailable

val pending_patchbay_rows :
  base_path:string ->
  string ->
  (Patchbay_passage.queued_row list, string) result
(** The rows of the Keeper's queue a cable can have added, each with the
    running turn that took it. [Error] when the queue was not read. The
    patchbay's waiting counts and the server's cable line watch both read a
    queue with it. *)

val check_group_goals : config:Workspace_utils.config -> string list -> group_goal_check
(** RFC keeper-group-is-a-config-file-that-names-its-goals D4, for every write
    that stores a group's [goals]. [Group_goals_missing] lists the ids the Goal
    store does not hold. [Group_goals_unverifiable] says the store could not be
    read, so nothing can show the ids exist. A list that names no goal reads
    nothing. *)

val unknown_group_identities : string list -> string list
(** RFC a-production-template-brings-qualified-desks-and-typed-checks D2, for
    every write that stores a group's [[requires].identity]: the trimmed,
    non-blank ids no [config/identity/<id>.toml] declares, sorted and each once.
    [[]] means every id is declared. *)

val unknown_group_identities_message : string list -> string
(** The refusal a write gives for {!unknown_group_identities}. *)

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
