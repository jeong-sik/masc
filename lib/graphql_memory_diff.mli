(** What changed in memory over a range, as two entrances of the graph:
    - [Query.keeperMemoryDiff]: the Memory of one Keeper
    - [Query.worldMemoryDiff]: the World Memory every Keeper shares

    The reads themselves are {!Memory_diff_projection}'s and run on the pool. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  }

val make_fields :
  reviews:'ctx Graphql_world_memory_review.fields ->
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  world:'ctx Graphql_world_memory_and_skills.fields ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [[ keeperMemoryDiff; worldMemoryDiff ]]. [world] shares the graph's store state, edge kind, observer limits and type of
    a Keeper's Memory writer, named by its Keeper.

    [keeperMemoryDiff] answers only for a Keeper that [reads_keeper] lets the
    caller read ({!Graphql_keeper_access.readable}). [worldMemoryDiff] lists and
    counts only the changes the caller may read
    ({!Memory_diff_projection.read_world}).

    The two fields are also [pool_fields] of {!Graphql_execution.create}, so
    that a range with thousands of changes is assembled on a pool worker. A
    field added below them that reaches state of the main domain breaks that. *)
