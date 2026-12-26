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
  ; reads_keeper : string -> bool
  ; authz_state : Authz_state.t
  }

type 'ctx bundle =
  { query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** The seven fields, in the order above. *)
  ; pool_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** The ones for {!Graphql_execution.create}'s [pool_fields]: every
            field below them takes its value from what the root read.
            [keeperSandboxLogs] starts processes on the main domain's switch,
            and [keeperMemoryHealth] reads every Keeper's memory in a CPU job
            of its own. *)
  }

val make_bundle :
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  'ctx bundle
(** Builds the query fields once with the schema. Every Keeper-scoped read returns {!Gql_field_error.Forbidden} when the
    caller is unauthorized. *)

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
