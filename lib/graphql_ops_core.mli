(** Read-only GraphQL projections for three core operational reads:
    - [Query.memoryDiff] (backing [/api/v1/memory/diff])
    - [Query.configSchema] (backing [/api/v1/config/schema])
    - [Query.taskInspection]

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every disk or SQLite read offloads via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  task_typ:('ctx, Masc_domain.task option) Gql_field_error.Schema.typ ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize ~task_typ] returns
    [[ memoryDiff; configSchema; taskInspection ]].

    They execute on a pool domain ([Graphql_execution.create]'s
    [pool_fields]). The optional selection of [runPlan] reads the plan of
    one observed task. No list of tasks reads their plans.

    [authorize] must enforce:
    - [CanReadState] for [memoryDiff] and [taskInspection]
    - [CanBroadcast] for [runPlan] on both backlog and archive results
    - [CanAdmin] for [configSchema]

    For [memoryDiff(scope: KEEPER, ...)], [reads_keeper] decides whether the
    Keeper's memory is read. For [memoryDiff(scope: WORLD, ...)] it decides
    which changes the diff holds and counts ({!Memory_diff_projection.read_diff}). *)
