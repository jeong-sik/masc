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
  actor : string;
      (** Who the caller is on the Board: the author, voter and reactor of what
          they write, and whose vote and reactions a row shows. *)
  charge : int -> (unit, Gql_field_error.t) result;
      (** Counts what an edge reads against the most one request may read. *)
}

type post_row
(** One post as this caller reads it: with their vote and reactions, and with
    its comments and predecessors, read when a query asks for them. *)

val author_revision : Board.post -> string
(** A projection of the post under the author's control. Check it against
    the current post under the write lock, after checking authorship. *)

type comment_row
(** One comment as this caller reads it. *)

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
  entry_typ : ('ctx, [ `BoardEntry ]) Gql_field_error.Schema.abstract_typ;
      (** Posts and comments share the author's credits visible to this
          reader, the entry's votes and reactions. *)
  post_as_entry :
    post_row -> ('ctx, [ `BoardEntry ]) Gql_field_error.Schema.abstract_value;
  comment_as_entry :
    comment_row -> ('ctx, [ `BoardEntry ]) Gql_field_error.Schema.abstract_value;
}

val row_of_post : authorized -> Board.post -> post_row
(** The row of a post the caller has at hand. *)

val row_of_comment :
  authorized ->
  post:
    (post_row Graphql_node_ref.loaded ->
    (post_row option, Gql_field_error.t) result) ->
  Board.comment ->
  comment_row
(** The row of a comment the caller has at hand. Its post is looked up when a
    query asks for it, and [post] says what a lookup answers. *)

val load_post :
  authorized -> Board_types.Post_id.t -> post_row Graphql_node_ref.loaded
(** The post [boardPost] gives for this id and reader. [Hidden] when there is
    no such post or it is a [Direct] post the reader cannot see. [Failed] when
    the stored posts could not all be read. Its comments are read when a query
    asks for them, and a failure of that read is an error of [comments]. *)

val load_comment :
  authorized -> Board_types.Comment_id.t -> comment_row Graphql_node_ref.loaded
(** The comment [BoardPost.comments] gives in its post for this reader.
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
  attachment_reader ->
  Agent_core_sha256.t ->
  Attachment_store.meta Graphql_node_ref.loaded
(** The attachment the store keeps for this digest, answered as
    [GET /api/v1/attachments/<id>] does: [Hidden] when there is none,
    [Forbidden] when it is an ephemeral one of a Keeper the caller cannot see,
    [Failed] when it cannot be read; the log then has the reason. *)

val make_bundle :
  authorize:('ctx -> field:string -> (authorized, Gql_field_error.t) result) ->
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  'ctx bundle
(** Build the Board types and the root [Query] fields ([boardSubBoards],
    [boardPost], [boardPosts]) once when constructing the schema. [authorize]
    must enforce [field_permissions] and active human-member access (denying
    [Player] and non-member principals). *)
