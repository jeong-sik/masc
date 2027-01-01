(** Standalone GraphQL [Query.keepers] (Gate roster) and [Query.keeperTurns]
    (live Owner turn & waiting projection).

    Polymorphic in ['ctx] so it never depends on [Graphql_api] or
    [masc.server]. All disk/store reads run through
    {!Domain_pool_ref.submit_io_or_inline}. *)

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; reads_keeper : string -> bool
  ; authz_state : Authz_state.t
  ; observer_instance_id : string
  ; include_addon_start_wait : bool
  ; read_turn_census :
      caller:Keeper_access.caller ->
      Workspace.config ->
      (Server_keeper_waiting_inventory.turns_waiting, string) result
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
    point 3). It takes no [recurse]: other types point at a Keeper, and no
    field of a Keeper points back into the entity graph. *)

val keeper_typ : 'ctx roster_page_typ -> ('ctx, keeper option) Gql_field_error.Schema.typ
val keeper_as_node :
  'ctx roster_page_typ -> keeper -> ('ctx, [ `Node ]) Gql_field_error.Schema.abstract_value

type keeper_reader = Keeper_id.Keeper_name.t -> keeper Graphql_node_ref.loaded

val keeper_reader : auth:authorized -> keeper_reader
(** Lists the roster's names once, when it is called, and gives the reader of
    the Keeper listed under a name: [Hidden] when the roster gives the name no
    row, [Failed] when the Keeper census cannot be read. The reader reads each
    name's row once, and its Keepers share one [activeTurn] census, as a page's
    do. One request keeps one reader; it is not for two fibers at once. *)

val make_fields :
  roster_page_typ:'ctx roster_page_typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Builds the [Query.keepers] and [Query.keeperTurns] fields once with the
    schema.
    - [Query.keepers] exposes the Gate roster ([/api/v1/gate/keepers]) to
      authorized [CanReadState] callers, tagging each row with its ownership
      from [authz_state] and restricting Candle wallet and supply
      observations strictly to active Admin browser sessions
      ({!Keeper_access.is_admin_session}). The row of a Keeper that
      [reads_keeper] does not admit says the kind of its fault without its
      words ({!Keeper_roster_row.row_for_reader}); so does the row
      {!keeper_reader} reads. If the roster tool reports a
      runtime failure, [extensions.code] is [KEEPER_ROSTER_UNAVAILABLE].
    - [Query.keeperTurns] exposes live Owner turn and waiting rows filtered
      through [reads_keeper]; it fails when the Keeper name census fails.
    - [Keeper.activeTurn] answers one Keeper's [KeeperTurnEntry]: the entry
      [Query.keeperTurns] gives it when [reads_keeper] admits the Keeper,
      [KeeperTurnRefused] when it does not, and a field error when the
      census fails. The census is read at
      most once per page or {!keeper_reader}, only when [activeTurn] is selected. *)
