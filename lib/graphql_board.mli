(** Standalone GraphQL query fields and Node loads for Board reads:
    - [Query.boardSubBoards]
    - [Query.boardPost]
    - [Query.boardPosts]
    - [Node] resolution for [BoardSubBoard]

    Every read enforces {!Masc_board_handlers.Board_access.reader} visibility
    (including [Direct] post privacy) and requires an authorized active human
    workspace member via [authorize], matching [Query.boardHearths] and the
    Board HTTP routes. *)

type authorized = {
  base_path : string;
  reader : Masc_board_handlers.Board_access.reader;
  actor : string option;
      (** Canonical Board voter / reaction actor for the caller, used to
          project [currentVote] and per-emoji [reacted] flags. *)
}

type 'ctx bundle = {
  query_fields : ('ctx, unit) Gql_field_error.Schema.field list;
  sub_board_typ : ('ctx, Board.sub_board option) Gql_field_error.Schema.typ;
}

val load_sub_board :
  authorized ->
  Board_types.Sub_board_id.t ->
  Board.sub_board Graphql_node_ref.loaded
(** The sub-board [boardSubBoards] lists under this id for the same reader.
    [Hidden] when the list has none, [Failed] when the list cannot be read. *)

val make_bundle :
  authorize:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  'ctx bundle
(** Build the Board types and the root [Query] fields ([boardSubBoards],
    [boardPost], [boardPosts]) once when constructing the schema. [authorize]
    must enforce [field_permissions], active human-member access (denying
    [Player] and non-member principals), and fail closed when [board_reader] is
    absent. *)
