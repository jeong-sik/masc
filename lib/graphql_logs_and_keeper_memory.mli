(** Standalone GraphQL queries for Logs snapshots and Keeper Memory inspection:
    - [Query.dashboardLogs] (backing [/api/v1/dashboard/logs])
    - [Query.keeperSandboxLogs] (backing [/api/v1/gate/keeper-sandbox-logs])
    - [Query.keeperMemoryFacts] (backing [/api/v1/keepers/:k/memory-facts])
    - [Query.keeperMemoryJournal] (backing [/api/v1/keepers/:k/memory-journal])
    - [Query.keeperMemoryOsInternals] (backing [/api/v1/keepers/:k/memory-os-internals])
    - [Query.keeperPersonalMemory] (backing [/api/v1/keepers/:k/memory/personal])
    - [Query.keeperMemoryHealth] (backing [/api/v1/dashboard/keeper-memory-health])

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Disk reads run on the pool. [Query.keeperSandboxLogs]
    starts processes on the caller's request fiber (main domain), so the
    main domain's [Eio.Switch.t] is never touched from a worker domain.

    The readings themselves live beside their stores
    ({!Keeper_memory_facts}, {!Keeper_memory_journal},
    {!Keeper_memory_internals}, {!Keeper_personal_memory},
    {!Keeper_memory_health}, {!Keeper_sandbox_control.logs}); the REST routes
    print the same values as JSON. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

val make_fields :
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds the 7 query fields once with the schema:
    [[ dashboardLogs
     ; keeperSandboxLogs
     ; keeperMemoryFacts
     ; keeperMemoryJournal
     ; keeperMemoryOsInternals
     ; keeperPersonalMemory
     ; keeperMemoryHealth
    ]].
    Every Keeper-scoped read fails closed when its authorization judge
    ([reads_keeper] or [authz_state]) is [None] and returns
    {!Gql_field_error.Forbidden} when the caller is unauthorized. *)

module For_testing : sig
  val with_sandbox_logs_reader :
    (config:Workspace.config ->
    keeper_name:string ->
    timeout_sec:float ->
    tail:int ->
    ( Keeper_sandbox_control.sandbox_logs
    , Keeper_sandbox_control.sandbox_logs_error )
    result)
    option ->
    (unit -> 'a) ->
    'a
end
