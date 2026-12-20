(** Standalone GraphQL [Query.sandboxes] (fleet sandbox inventory) and
    [Query.keeperSandbox] (per-Keeper sandbox telemetry).

    Polymorphic in ['ctx] so it never depends on [Graphql_api] or
    [masc.server]. On a live server, [masc.server] installs its non-blocking
    single-flight probe cache reader via {!install_server_fleet_reader} so
    GraphQL and REST share one observation without duplicate probes or a
    library dependency cycle. When no server reader is installed (offline
    tests), falls back to a bounded 15s TTL warm-cached projection via
    {!Domain_pool_ref.submit_io_or_inline} without spawning external probe
    subprocesses or TCP sockets synchronously. *)

type fleet_request
val create_request : base_path:string -> fleet_request
(** One lazy inventory reading per GraphQL request, shared by the list and
    the Keeper selections that use it. Creating a request performs no I/O. *)

type authorized =
  { fleet : fleet_request
  ; caller : Auth_gate.authenticated
  ; authz_state : Authz_state.t option
  }

type server_fleet_observation =
  | Server_probe_pending
  | Server_unavailable of string
  | Server_snapshot of Sandbox_fleet_types.fleet_snapshot

val install_server_fleet_reader :
  (base_path:string -> server_fleet_observation) -> unit
(** Register the live server's non-blocking fleet sandbox inventory reader
    from [masc.server] without introducing a library dependency cycle.
    Invoked directly on the caller's request fiber (main domain) so it may
    safely schedule background probes on the server's [Eio.Switch.t]; must
    remain non-blocking. *)

val make_fields :
  tool_series_stat_typ:('ctx, Tool_metrics_series.stat option) Gql_field_error.Schema.typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds [Query.sandboxes] and [Query.keeperSandbox] once with the schema.
    - [Query.sandboxes] exposes the fleet sandbox inventory
      ([/api/v1/infra/sandboxes]) to [CanAdmin] callers.
    - [Query.keeperSandbox(keeper: String!)] exposes per-Keeper sandbox
      telemetry ([/api/v1/infra/sandboxes/:keeper]) to [CanReadState] callers
      that pass {!Keeper_access.check} at scope
      {!Keeper_access_scope.Sandbox_or_stop} and
      {!Keeper_access.pat_allows_keeper_mutation}; fails closed when
      [authz_state] is [None]. *)

module For_testing : sig
  val clear_caches : unit -> unit
  val with_server_fleet_reader :
    (base_path:string -> server_fleet_observation) option -> (unit -> 'a) -> 'a
end
