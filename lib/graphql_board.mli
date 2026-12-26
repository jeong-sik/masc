(** Standalone GraphQL query fields and Node loads for Board reads:
    - [Query.boardSubBoards]
    - [Query.boardPost]
    - [Query.boardPosts]
    - [Node] resolution for [BoardPost], [BoardComment], [BoardSubBoard]
      and [Attachment]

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

type post_row
(** One post with what the caller's vote, reactions and place in a succession
    chain add to it. *)

type comment_row
(** One comment with the caller's vote and reactions on it. *)

type attachment_reader = {
  store : Attachment_store.t;
  reads_attachment :
    Attachment_store.t ->
    Attachment_store.meta ->
    (bool, Attachment_store.get_error) result;
      (** Whether the caller may read this attachment. *)
}

type 'ctx bundle = {
  query_fields : ('ctx, unit) Gql_field_error.Schema.field list;
      (** Execute on a pool domain ([Graphql_execution.create]'s [pool_fields]):
          each root and each value a row reads later comes from the Board, which
          a worker may read, and the other fields take theirs from those. *)
  post_typ : ('ctx, post_row option) Gql_field_error.Schema.typ;
  comment_typ : ('ctx, comment_row option) Gql_field_error.Schema.typ;
  sub_board_typ : ('ctx, Board.sub_board option) Gql_field_error.Schema.typ;
  attachment_typ : ('ctx, Attachment_store.meta option) Gql_field_error.Schema.typ;
}

val load_post :
  authorized -> Board_types.Post_id.t -> post_row Graphql_node_ref.loaded
(** The post [boardPost] gives for this id and reader, without its comments.
    [Hidden] when there is no such post or it is a [Direct] post the reader
    cannot see. [Failed] when the stored posts could not all be read. *)

val load_comment :
  authorized -> Board_types.Comment_id.t -> comment_row Graphql_node_ref.loaded
(** The comment [boardPost] gives in its post's thread for this reader.
    [Hidden] when there is no such comment or the reader cannot see its post.
    [Failed] for every id when the stored posts or comments could not all be
    read. *)

val load_sub_board :
  authorized ->
  Board_types.Sub_board_id.t ->
  Board.sub_board Graphql_node_ref.loaded
(** The sub-board [boardSubBoards] lists under this id for the same reader.
    [Hidden] when the list has none, [Failed] when the list cannot be read. *)

val load_attachment :
  attachment_reader -> string -> Attachment_store.meta Graphql_node_ref.loaded
(** The attachment the store keeps under this id, answered as
    [GET /api/v1/attachments/<id>] does: [Hidden] when there is none,
    [Forbidden] when it is an ephemeral one of a Keeper the caller cannot see,
    [Failed] when it cannot be read; the log then has the reason. *)

val make_bundle :
  authorize:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  'ctx bundle
(** Build the Board types and the root [Query] fields ([boardSubBoards],
    [boardPost], [boardPosts]) once when constructing the schema. [authorize]
    must enforce [field_permissions] and active human-member access (denying
    [Player] and non-member principals). *)
