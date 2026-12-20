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

include module type of struct include Graphql_activity_page end

type fork_view =
  | Kfv_recent
  | Kfv_outstanding
[@@deriving enumerate]

val fork_view_name : fork_view -> string

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  }

val webhook_receipt_readers :
  authorized -> (External_activity.owner list, Gql_field_error.t) result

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
