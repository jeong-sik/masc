(** [Query.connectorTurns] and the [KeeperTurn] Node: the finished turns in
    which a Keeper used a connected service, newest first
    (RFC connector-activity-is-read-as-posts-and-threads §3.5).

    Polymorphic in ['ctx] so this module does not depend on {!Graphql_api}.
    Both reads ask [reads_keeper] for every Keeper before its records are
    opened: what a turn wrote last is as private as its journal. *)

type authorized =
  { config : Workspace.config
  ; reads_keeper : (string -> bool) option
  }

(** An object of another Node type that a turn points at: its GraphQL type,
    and how the object of one id is read for this request. [Ok None] is an
    object that is gone or that this reader may not see. *)
type ('ctx, 'value) pointed =
  { typ : ('ctx, 'value option) Gql_field_error.Schema.typ
  ; read : 'ctx -> string -> ('value option, Gql_field_error.t) result
  }

type 'ctx bundle =
  { turn_typ : ('ctx, Keeper_connector_turns.turn option) Gql_field_error.Schema.typ
  ; query_fields : ('ctx, unit) Gql_field_error.Schema.field list
        (** [[connectorTurns]] *)
  }

val load_turn :
  authorized ->
  Graphql_node_ref.keeper_turn ->
  Keeper_connector_turns.turn Graphql_node_ref.loaded
(** The finished turn of this id, whether or not it used a connected service.
    [Hidden] when the Keeper's log has not closed such a turn, [Forbidden]
    when the reader may not read the Keeper, [Failed] when [reads_keeper] is
    [None] or a record of the turn could not be read. *)

val make_bundle :
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  authorize:('ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) ->
  keeper:('ctx, 'keeper) pointed ->
  task:('ctx, 'task) pointed ->
  board_post:('ctx, 'board_post) pointed ->
  'ctx bundle
(** Makes the types and the root field. The GraphQL library keeps one type per
    name, so a schema calls this once. *)
