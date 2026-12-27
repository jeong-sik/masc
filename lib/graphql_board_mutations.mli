(** The writes of the Board include creating sub-boards, posting, editing,
    commenting, voting, reacting, closing, reopening, pinning and deleting.

    Each answers with the object it changed, so a client that keeps objects by
    [id] shows the change without reading the Board again. What the Board
    itself says no to is a member of the result union with its reason; a field
    error is a request that could not mean anything, such as the [id] of
    another type. *)

val make_fields :
  authorize:
    ('ctx -> field:string -> (Graphql_board.authorized, Gql_field_error.t) result) ->
  'ctx Graphql_board.bundle ->
  ('ctx, unit) Gql_field_error.Schema.field list
(** [authorize] makes the check of one [Mutation] field, as
    {!Graphql_board.make_bundle} takes it for [Query]. *)
