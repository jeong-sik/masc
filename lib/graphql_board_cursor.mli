(** The cursors of [Query.boardPosts] and [BoardPost.comments]. *)

val of_post_position : Board_dispatch.post_position -> string

val post_position :
  sort_by:Board_dispatch.sort_order ->
  string ->
  (Board_dispatch.post_position, string) result
(** The place {!of_post_position} wrote. A cursor of a list in another order
    is refused: its place means nothing in this one. *)

val comment_key : Board.comment -> float * string

val comment_codec : (float * string) Graphql_relay_connection.key_codec
(** Over {!comment_key}, oldest comment first, as the Board lists them. *)
