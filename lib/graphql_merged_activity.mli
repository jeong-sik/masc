(** Read-only GraphQL projections unifying external Connector traffic, Patchbay
    webhook receipts, Keeper Fork/Walk executions and HITL tool-approval
    settlements behind a single Relay cursor connection, plus a fleet-wide
    Keeper Fork/Walk summary query. Server log lines have their own reads and
    are not entries here.

    Polymorphic in ['ctx] so this module never depends on {!Graphql_api} or
    [masc.server]. [External_activity.Installation] requires an
    Admin non-PAT session; [FORK_WALK] and [keeperForksFleet] require
    [Keeper_access_scope.Operator_admin] (matching REST
    [/api/v1/keepers/<name>/forks]). Each upstream reader inspects a bounded
    newest window (100 external activity rows, 100 HITL settlements, 20 forks
    per Keeper in [mergedActivityConnection]) and surfaces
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
  ; reads_keeper : string -> bool
  ; authz_state : Authz_state.t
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
    - [Query.keeperForksFleet(keeper: String, view: KeeperForkView, limitPerKeeper: Int): KeeperForksFleetSnapshot!]

    Both execute on a pool domain ([Graphql_execution.create]'s [pool_fields]):
    every field below them takes its value from what the root read. *)
