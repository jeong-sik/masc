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
  ; read_turn_census :
      Workspace.config ->
      (Server_keeper_waiting_inventory.turns_waiting_typed, string) result
        (** The Keeper census with waiting summaries that [Query.keeperTurns]
            and [Keeper.activeTurn] read:
            {!Server_keeper_waiting_inventory.keeper_turns_by_name} outside
            tests. *)
  }

type keeper
(** A [Keeper] Node: a Keeper's name and the roster row observed for it
    (RFC every-entity-is-a-node §3.5). *)

type 'ctx roster_page_typ
(** The [KeeperRosterPage] type, the [Keeper] Node type and the roster types
    under them. *)

val make_roster_page_typ :
  node_typ:('ctx, [ `Node ]) Gql_field_error.Schema.abstract_typ -> unit -> 'ctx roster_page_typ
(** Builds the roster types and adds [Keeper] to [node_typ]. The entity
    graph's [Schema.fix] calls it once (RFC every-entity-is-a-node §3.1
    point 3). It takes no [recurse] yet: the first Keeper edge gives it one. *)

val keeper_typ : 'ctx roster_page_typ -> ('ctx, keeper option) Gql_field_error.Schema.typ
val keeper_as_node :
  'ctx roster_page_typ -> keeper -> ('ctx, [ `Node ]) Gql_field_error.Schema.abstract_value

val read_keeper : auth:authorized -> Keeper_id.Keeper_name.t -> keeper Graphql_node_ref.loaded
(** The Keeper the roster lists under this name: [Hidden] when the roster
    gives the name no row, [Failed] when the Keeper census cannot be read.
    Its [activeTurn] reads the turn census at most once, as a page does. *)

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
      closed when [reads_keeper] is [None] or the Keeper name census fails.
    - [Keeper.activeTurn] answers one Keeper's [KeeperTurnEntry]: the entry
      [Query.keeperTurns] gives it when [reads_keeper] admits the Keeper,
      [KeeperTurnRefused] when it does not, and a field error when
      [reads_keeper] is [None] or the census fails. The census is read at
      most once per page or node read, only when [activeTurn] is selected. *)
