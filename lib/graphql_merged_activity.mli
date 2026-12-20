(** Read-only GraphQL projections unifying external Connector traffic, Patchbay
    webhook receipts, Keeper Fork/Walk executions, HITL tool-approval
    settlements, and Admin-only structured system logs behind a single Relay
    cursor connection, plus a fleet-wide Keeper Fork/Walk summary query.

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. Every Keeper-scoped source fails closed when [reads_keeper]
    or [authz_state] is [None]; [External_activity.Installation] requires an
    Admin non-PAT session; [FORK_WALK] and [keeperForksFleet] require
    [Keeper_access_scope.Operator_admin] (matching REST
    [/api/v1/keepers/<name>/forks]); [SYSTEM_LOG] requires [CanAdmin]. Each
    upstream reader inspects a bounded newest window (100 external activity
    rows, 100 HITL settlements, 20 forks per Keeper in
    [mergedActivityConnection], 200 system log entries) and surfaces
    [*:window_truncated] in [degradedSources] when older rows exist past that
    window. No SQLite store is created in an empty workspace, and no webhook
    body, credential, or private message text is returned.

    Non-[Node] object types avoid bare [id] fields so Relay store normalization
    never collides. *)

type source =
  | Mas_connector
  | Mas_fork_walk
  | Mas_patchbay_addon
  | Mas_hitl
  | Mas_system_log
[@@deriving enumerate]

val source_name : source -> string

type severity =
  | Mal_debug
  | Mal_info
  | Mal_warn
  | Mal_error
[@@deriving enumerate]

val severity_name : severity -> string

type fork_view =
  | Kfv_recent
  | Kfv_outstanding
[@@deriving enumerate]

val fork_view_name : fork_view -> string

type entry =
  { mae_entry_id : string
  ; mae_source : source
  ; mae_severity : severity
  ; mae_observed_at : float
  ; mae_keeper : string option
  ; mae_title : string
  ; mae_detail_code : string option
  ; mae_correlation_id : string option
  ; mae_route_href : string option
  ; mae_fields_json : string
  }

type cursor =
  { c_observed_at : float
  ; c_source_rank : int
  ; c_entry_id : string
  }

val encode_cursor : entry -> string
val decode_cursor : string -> (cursor, string) result

val compare_entry_desc : entry -> entry -> int

val prepare_page :
  ?first:int -> ?after:string -> unit ->
  (entry list -> entry Graphql_relay_connection.connection, string) result
(** Validate the request before opening any stores. The returned function
    expects a snapshot sorted by [compare_entry_desc] with a unique key
    (timestamp, source, entry id) for every entry. Existing v1 anchors and
    opaque Relay cursors are accepted. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

val make_fields :
  page_info_typ:('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  authorize:
    ('ctx ->
    parent:string ->
    field:string ->
    (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Returns:
    - [Query.mergedActivityConnection(first: Int, after: String, sources: [MergedActivitySource!], keeper: String, search: String): MergedActivityConnection!]
    - [Query.keeperForksFleet(keeper: String, view: KeeperForkView, limitPerKeeper: Int): KeeperForksFleetSnapshot!] *)
