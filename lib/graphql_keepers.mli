(** Standalone GraphQL [Query.keepers] (Gate roster) and [Query.keeperTurns]
    (live Owner turn & waiting projection).

    Polymorphic in ['ctx] so it never depends on [Graphql_api] or
    [masc.server]. All disk/store reads run through
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : (string -> bool) option
  ; authz_state : Authz_state.t option
  ; observer_instance_id : string
  }

type 'ctx roster_page_typ
(** The [KeeperRosterPage] type and the roster types under it. *)

val make_roster_page_typ : unit -> 'ctx roster_page_typ
(** Builds the roster types. The entity graph's [Schema.fix] calls it once
    (RFC every-entity-is-a-node §3.1 point 3). It takes no [recurse] and no
    Node accessors yet: layer 2 gives it both when Keeper becomes a Node and
    its first edges need them. *)

val make_fields :
  roster_page_typ:'ctx roster_page_typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds the [Query.keepers] and [Query.keeperTurns] fields once with the
    schema.
    - [Query.keepers] exposes the Gate roster ([/api/v1/gate/keepers]) to
      authorized [CanBroadcast] callers, tagging each row with its ownership
      from [authz_state] and restricting Candle wallet, supply, and decay
      observations strictly to active Admin browser sessions
      ({!Keeper_access.is_admin_session}). If the roster tool reports a
      runtime failure, [extensions.code] is [KEEPER_ROSTER_UNAVAILABLE].
    - [Query.keeperTurns] exposes live Owner turn and waiting rows
      ([/api/v1/keepers/turns]) filtered through [reads_keeper]; it fails
      closed when [reads_keeper] is [None] or the Keeper name census fails. *)
