(** x *)

val make_fields :
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (Graphql_keeper_read_access.authorized, Gql_field_error.t) result) ->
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
    Graphql_memory_health.server_memory_health_reader option -> (unit -> 'a) -> 'a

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
