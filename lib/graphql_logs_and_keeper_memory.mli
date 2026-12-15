(** Standalone GraphQL queries for Logs snapshots and Keeper Memory inspection:
    - [Query.dashboardLogs] (backing [/api/v1/dashboard/logs])
    - [Query.keeperSandboxLogs] (backing [/api/v1/gate/keeper-sandbox-logs])
    - [Query.keeperMemoryFacts] (backing [/api/v1/keepers/:k/memory-facts])
    - [Query.keeperMemoryJournal] (backing [/api/v1/keepers/:k/memory-journal])
    - [Query.keeperMemoryOsInternals] (backing [/api/v1/keepers/:k/memory-os-internals])
    - [Query.keeperPersonalMemory] (backing [/api/v1/keepers/:k/memory/personal])
    - [Query.keeperMemoryHealth] (backing [/api/v1/dashboard/keeper-memory-health])

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Blocking disk reads offload via
    {!Domain_pool_ref.submit_io_or_inline}; [Query.keeperSandboxLogs] and
    server-cached [Query.keeperMemoryHealth] execute Eio-aware work directly on
    the caller's request fiber (main domain) so main-domain [Eio.Switch.t] is
    never touched from a worker domain. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

type server_memory_health_reader =
  { read_fleet : base_path:string -> Yojson.Safe.t
  ; read_row : base_path:string -> keeper:string -> Yojson.Safe.t
  }

val install_server_memory_health_reader :
  server_memory_health_reader option -> unit
(** Register (or clear with [None]) the live server's warm-cached memory-health
    readers from [masc.server] without introducing a library dependency cycle.
    Invoked directly on the caller's request fiber (main domain) so it may
    safely use {!Dashboard_cache} and {!Pool_work}. *)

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
  val with_server_memory_health_reader :
    server_memory_health_reader option -> (unit -> 'a) -> 'a

  val with_sandbox_logs_reader :
    (config:Workspace.config ->
    keeper_name:string ->
    timeout_sec:float ->
    tail:int ->
    (Yojson.Safe.t, Keeper_sandbox_control.sandbox_logs_error) result)
    option ->
    (unit -> 'a) ->
    'a
end
