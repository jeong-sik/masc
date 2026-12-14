(** Standalone GraphQL query fields for Board reads:
    - [Query.boardSubBoards]
    - [Query.boardPost]
    - [Query.boardPosts]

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

val make_fields :
  authorize:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** Build the root [Query] fields ([boardSubBoards], [boardPost], [boardPosts])
    once when constructing the schema. [authorize] must enforce
    [field_permissions], active human-member access (denying [Player] and
    non-member principals), and fail closed when [board_reader] is absent. *)
