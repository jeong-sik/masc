(** Read-only GraphQL projections for four core operational reads:
    - [Query.memoryDiff] (backing [/api/v1/memory/diff])
    - [Query.goalConfirmation] (backing [/api/v1/goals/confirmation])
    - [Query.configSchema] (backing [/api/v1/config/schema])
    - [Query.taskInspection]

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every disk or SQLite read offloads via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; operator_id : string
  ; reads_keeper : string -> bool
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[memoryDiff; goalConfirmation; configSchema; taskInspection]] *)
  ; pool_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** The ones for {!Graphql_execution.create}'s [pool_fields]: every
            field below them takes its value from what the root read, or is an
            edge of a Task. [goalConfirmation] is not one: it takes the Goal
            store's write lock, and a wait for it would hold a worker. *)
  }

val make_bundle :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  goal_typ:('ctx, Goal_store.goal option) Gql_field_error.Schema.typ ->
  task_typ:('ctx, Masc_domain.task option) Gql_field_error.Schema.typ ->
  goal_store_unavailable_typ:
    ('ctx, Goal_store.unavailable option) Gql_field_error.Schema.typ ->
  'ctx bundle
(** [authorize] must enforce:
    - [CanReadState] for [memoryDiff] and [taskInspection]
    - [CanAdmin] for [goalConfirmation] and [configSchema]
    and supply the caller's principal actor as [operator_id]. For
    [memoryDiff(scope: KEEPER, ...)], [reads_keeper] decides whether
    the Keeper's memory is read. For [memoryDiff(scope: WORLD, ...)] it decides
    which changes the diff holds and counts ({!Memory_diff_projection.read_diff}). *)
