(** Two operational reads of the graph:
    - [Query.configSchema] (backing [/api/v1/config/schema])
    - [Query.taskInspection]

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every disk or SQLite read offloads via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized = { config : Workspace.config }

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  task_typ:('ctx, Masc_domain.task option) Gql_field_error.Schema.typ ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize ~task_typ] returns
    [[ configSchema; taskInspection ]].

    They execute on a pool domain ([Graphql_execution.create]'s
    [pool_fields]). The optional selection of [runPlan] reads the plan of
    one observed task. No list of tasks reads their plans.

    [authorize] must enforce:
    - [CanReadState] for [taskInspection]
    - [CanBroadcast] for [runPlan] on both backlog and archive results
    - [CanAdmin] for [configSchema] *)
