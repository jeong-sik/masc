(** Read-only GraphQL projections for the runtime tool catalog and its usage
    ([Query.dashboardTools]) and operator provider usage history
    ([Query.providerUsageHistory]).

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server].

    - [Query.dashboardTools] reads the tool registry and the tool metrics when
      a query asks. When [keeper] is supplied, per-Keeper [Sandbox_or_stop] +
      PAT mutation authorization is enforced before resolving that Keeper's
      effective surface. Each inventory entry answers [usage] by its
      [backendToolName]: a visible tool nobody called reports zero calls, and
      a name with no observation has null usage. Latencies are null when
      [durationObservedCount] is zero.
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
  ; authz_state : Authz_state.t
  }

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
  window_kind_typ:('ctx, 'window_kind) Gql_field_error.Schema.abstract_typ ->
  window_kind_of:
    (limit_id:string option ->
    Runtime_provider_usage_window.window_kind ->
    ('ctx, 'window_kind) Gql_field_error.Schema.abstract_value) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** The fields [dashboardTools] and [providerUsageHistory]. [window_kind_typ] and
    [window_kind_of] are how the accounts say which limit a window is, so the
    history says it in the same type.
    [authorize] must enforce [CanReadState] for [dashboardTools] and
    [CanAdmin] for [providerUsageHistory].

    Both are [Graphql_execution.create]'s [read_first_fields]: the request's own
    fiber asks the Lane Add-on runtime for its exported names and reads the
    history. {!type:request} keeps both answers, so the fields below them take
    their values from it on a pool domain. *)

module For_testing : sig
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
