(** GraphQL Patchbay & Keeper Groups projection and mutation resolvers.

    Private helper module owned by {!Graphql_api}. Reads and mutates server-owned
    TOML configurations under the workspace's resolved config root
    ([Config_dir_resolver.resolve_for_base_path]):
    - [<config_root>/groups/<id>.toml] via {!Keeper_group_config}
    - [<config_root>/patches/<id>.toml] via {!Patchbay_toml}
    - [<config_root>/lane-addons/*.toml] (declarative read-only; never starts
      workers), the MCP tool names, the Keeper profiles, the goals, the
      sub-boards and the schedules via {!Patchbay_offered_jacks.load}, which
      names the jacks outside a patch. The person's MCP tool
      [masc_my_patch_jacks] offers the same out jacks and refused group files
      for the same reader; an Admin's browser reads as the operator, a PAT
      never does.

    Patch authority answers [editable] and [deletable] independently with the
    same caller and document checks as [savePatch] and [deletePatch]. An
    operator may delete another person's patch without being able to edit it.

    Every GraphQL enum exposed here is a payload-free closed sum annotated with
    [[@@deriving enumerate]] because [graphql] 0.14.0 compares enum values by
    physical equality ([==]).

    Blocking filesystem work runs inside {!Domain_pool_ref.submit_io_or_inline}. *)

(** Who changes a patch: as the store judges them, as the answer's view reads
    for them, and the account id the audit row names. *)
type patch_change = {
  config : Workspace_utils.config;
  caller : Patchbay_toml.caller;
  reader : Lane_addon_visibility.reader;
  actor : string;
}

(** One schema type for the turns that received an event or a Gate decision. *)
val make_turn_history_typ :
  outcome_typ:('ctx, Keeper_turn_log.outcome option) Gql_field_error.Schema.typ ->
  ('ctx, Keeper_patchbay_turns.history option) Gql_field_error.Schema.typ

val make_fields :
  outcome_typ:('ctx, Keeper_turn_log.outcome option) Gql_field_error.Schema.typ ->
  history_typ:('ctx, Keeper_patchbay_turns.history option) Gql_field_error.Schema.typ ->
  authorize_read:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_visibility.reader * string list,
      Gql_field_error.t )
    result) ->
  authorize_patch_write:('ctx -> (patch_change, Gql_field_error.t) result) ->
  patch_writer:('ctx -> Patchbay_toml.caller option) ->
  authorize_patch_delete:('ctx -> (patch_change, Gql_field_error.t) result) ->
  patch_deleter:('ctx -> Patchbay_toml.caller option) ->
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
    ( Workspace_utils.config * Lane_addon_visibility.reader * Patchbay_toml.caller,
      Gql_field_error.t )
    result) ->
  authorize_dock_targets:
    ('ctx ->
    ( Workspace_utils.config * Lane_addon_visibility.reader * Patchbay_toml.caller,
      Gql_field_error.t )
    result) ->
  authorize_draft:
    ('ctx -> (Workspace_utils.config * Lane_addon_visibility.reader, Gql_field_error.t) result) ->
  authorize_reseat:
    ('ctx -> (Workspace_utils.config * Lane_addon_visibility.reader, Gql_field_error.t) result) ->
  authorize_cable_passages:
    ('ctx -> (Workspace_utils.config * Lane_addon_sources.access, Gql_field_error.t) result) ->
  reads_keeper:('ctx -> string -> bool) ->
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
    Turn details require [reads_keeper] for the recipient. [readTurns: true]
    alone asks for the latest status of each delivery in a batch.
    [historyForEvent] selects only the matching [eventRef] and includes
    earlier attempts in [turnHistory] even when the delivery is still
    queued. [readTurns: false] explicitly disables both.
    A check run of a group shows its paths and its ending sentence, which
    quotes the check's output, only where [reads_keeper] admits the caller to
    the Keeper that started it, as the check tools answer no other Keeper.
    Everything else about the run goes to every reader of [patchbay].
    Every [Query] field may execute on a pool domain
    ([Graphql_execution.create]'s [pool_fields]): each root reads the workspace
    as a pool job already, and the fields below it take their values from that
    reading and from the caller's rights.
    [patch_writer] is the reader as [savePatch] sees them, [None] for one who
    cannot save a patch. [Query] fields ask it, so it does not start the
    mutation as [authorize_patch_write] does: the request keeps what it has
    read.
    Must be invoked exactly once at top level when constructing the schema so
    every [Gql_field_error.Schema.add_type] union registration executes once. *)
