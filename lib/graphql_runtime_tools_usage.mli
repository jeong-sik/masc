(** Read-only GraphQL projections for runtime tools catalog/usage
    ([Query.dashboardTools], backing [/api/v1/dashboard/tools]) and operator
    provider usage history ([Query.providerUsageHistory], backing
    [/api/v1/dashboard/provider-usage-history]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server].

    - On a warm server, [Query.dashboardTools] without [keeper] reads the
      immutable published {!Dashboard_snapshot.tools_for_config} projection
      wait-free and reuses the decoded view by physical JSON identity.
      When [keeper] is supplied, per-Keeper [Sandbox_or_stop] + PAT mutation
      authorization is enforced before resolving the fresh effective surface.
      Each inventory entry resolves [usage] by its published [backendToolName].
      A visible uncalled backend reports zero calls. A missing observation
      has null usage. Latencies are null when [durationObservedCount] is zero.
      Contradictory publications produce a field error.
    - [Query.providerUsageHistory] requires [CanAdmin], validates [days] in
      [{1, 7, 14}], and shares the server's incremental
      {!Dated_jsonl_kept_days} projection when installed (falling back to a
      per-workspace incremental {!Dated_jsonl_kept_days} fold standalone). *)

type request

val create_request : Workspace.config -> request
(** Fresh per-operation cache. No data is read until an authorized field
    requests it. Equal arguments, including defaulted days, share a result. *)

type authorized =
  { request : request
  ; caller : Auth_gate.authenticated
  ; authz_state : Authz_state.t option
  }

val install_published_tools_reader :
  (Workspace.config -> Yojson.Safe.t option) -> unit
(** Register the wait-free [Dashboard_snapshot.tools_for_config] JSON reader
    from [masc.dashboard] without introducing a library cycle. *)

val install_provider_usage_history_reader :
  (Workspace.config ->
  now:float ->
  days:int ->
  (Runtime_provider_usage_history_projection.response, string) result) ->
  unit
(** Register the live server's typed [Server_provider_usage_history.read_response]
    adapter from [masc.server] so GraphQL shares the same incremental day-file
    cache and write-failure tracking without a JSON round-trip. *)

val install_lane_addon_exported_tools_reader :
  (Workspace.config -> string list) -> unit
(** Register the live Lane Add-on runtime's exported tool-name reader so
    [DashboardToolInventoryEntry.boundary] classifies add-on exports from
    authoritative runtime state rather than string heuristics. *)

val make_fields :
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [make_fields ~authorize] returns [[ dashboardTools; providerUsageHistory ]].
    [authorize] must enforce [CanReadState] for [dashboardTools] and
    [CanAdmin] for [providerUsageHistory]. *)

module For_testing : sig
  val with_published_tools_reader :
    (Workspace.config -> Yojson.Safe.t option) option ->
    (unit -> 'a) ->
    'a

  val with_provider_usage_history_reader :
    (Workspace.config ->
    now:float ->
    days:int ->
    (Runtime_provider_usage_history_projection.response, string) result)
    option ->
    (unit -> 'a) ->
    'a

  val with_lane_addon_exported_tools_reader :
    (Workspace.config -> string list) option ->
    (unit -> 'a) ->
    'a

  val reset_caches : unit -> unit
end
