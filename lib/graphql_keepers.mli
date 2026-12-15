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

val make_fields :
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
