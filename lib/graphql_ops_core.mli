(** Read-only GraphQL projections for five core operational reads:
    - [Query.memoryDiff] (backing [/api/v1/memory/diff])
    - [Query.goalConfirmation] (backing [/api/v1/goals/confirmation])
    - [Query.configSchema] (backing [/api/v1/config/schema])
    - [Query.taskHistoryPage] (backing [/api/v1/dashboard/tasks/history/page])
    - [Query.taskInspection] (backing [/api/v1/dashboard/tasks/inspection])

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every disk or SQLite read offloads via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; operator_id : string
  ; reads_keeper : (string -> bool) option
  }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  goal_typ:('ctx, Goal_store.goal option) Gql_field_error.Schema.typ ->
  task_typ:('ctx, Masc_domain.task option) Gql_field_error.Schema.typ ->
  goal_store_unavailable_typ:
    ('ctx, Goal_store.unavailable option) Gql_field_error.Schema.typ ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize ~goal_typ ~task_typ ~goal_store_unavailable_typ]
    returns [[ memoryDiff; goalConfirmation; configSchema; taskHistoryPage;
    taskInspection ]].

    [authorize] must enforce:
    - [CanReadState] for [memoryDiff], [taskHistoryPage], and [taskInspection]
    - [CanAdmin] for [goalConfirmation] and [configSchema]
    and supply the caller's principal actor as [operator_id]. For
    [memoryDiff(scope: KEEPER, ...)], [reads_keeper] is checked and fails
    closed when absent or denied. *)
