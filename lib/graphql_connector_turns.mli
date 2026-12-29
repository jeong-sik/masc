(** [Query.connectorTurns], [Query.keeperTurnCollaboration] and the [KeeperTurn] Node: the finished turns in
    which a Keeper used a connected service, newest first
    (RFC connector-activity-is-read-as-posts-and-threads §3.5).

    Polymorphic in ['ctx] so this module does not depend on {!Graphql_api}.
    Both reads ask [reads_keeper] for every Keeper before its records are
    opened: what a turn wrote last is as private as its journal. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  }

type 'ctx bundle =
  { turn_typ : ('ctx, Keeper_connector_turns.turn option) Gql_field_error.Schema.typ
  ; query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[connectorTurns; keeperTurnCollaboration]]. Executes on a pool domain
            ([Graphql_execution.create]'s [pool_fields]), so [keeper], [task]
            and [board_post] of {!make_bundle} read nothing that belongs to the
            main domain. *)
  }

val load_turn :
  authorized ->
  Graphql_node_ref.keeper_turn ->
  Keeper_connector_turns.turn Graphql_node_ref.loaded
(** The finished turn of this id, whether or not it used a connected service.
    [Hidden] when the Keeper's log has not closed such a turn, [Forbidden]
    when the reader may not read the Keeper, [Failed] when a record of the turn
    could not be read. *)

val make_outcome_typ : unit -> ('ctx, Keeper_turn_log.outcome option) Gql_field_error.Schema.typ

val make_bundle :
  outcome_typ:('ctx, Keeper_turn_log.outcome option) Gql_field_error.Schema.typ ->
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  keeper:('ctx, 'keeper) Graphql_node_ref.pointed ->
  task:('ctx, 'task) Graphql_node_ref.pointed ->
  board_post:('ctx, 'board_post) Graphql_node_ref.pointed ->
  'ctx bundle
(** Makes the types and the root field. What a turn points at is null, and not
    an error, when it is gone or this reader may not see it. The GraphQL library keeps one type per
    name, so a schema calls this once. *)
