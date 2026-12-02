(** The shared Board routes (RFC accounts-read-a-running-installation 3.2).

    Read-only GETs under [/api/v1/shared/board/], registered with
    [Token_permission CanReadShared]. They show the posts, comments and
    sub-boards of the hearths the operator chose in the [share] table of
    runtime.toml, and nothing else. The answer does not depend on who holds the
    credential: the Board is read as an anonymous reader whatever the caller
    is, and each record goes through {!Shared_post}, {!Shared_comment} or
    {!Shared_sub_board}, which hold only the columns the RFC lists.

    A post, comment or sub-board that was not chosen answers 404, the same as
    one that does not exist. When no hearth is chosen every list is empty. *)

type response = Httpun.Status.t * Yojson.Safe.t

val posts : Share_config.t -> base_path:string -> Httpun.Request.t -> response
(** [GET /api/v1/shared/board/posts]. Query: [hearth], [q], [sort_by],
    [exclude_system] and [exclude_automation] as the Board routes of this
    installation read them, [limit] (1 to 200, default 50) and [offset]
    (default 0, with no upper bound, so a reader that follows [has_more]
    reaches every chosen post). The two exclusions are applied before the
    page is cut. A [hearth] that was not chosen gives an empty list.
    [base_path] is where the attachments of the shown posts are read.

    The Board reads only chosen posts, on a worker. Without [signal_only] a
    Hot, Recent or Updated read stops at the first chosen post after the page,
    or at the end of the Board when fewer posts match. So a [hearth] that was
    not chosen, a [q] that few posts contain and an [offset] past the last
    chosen post walk the whole Board before they answer. Trending and
    Discussed order the chosen posts by a score, so they read every chosen
    post, as [signal_only] does because [filtered_out_count] counts the ones
    it hides. *)

val post :
  Share_config.t -> base_path:string -> Httpun.Request.t -> post_id:string -> response
(** [GET /api/v1/shared/board/posts/<id>]: the post and one page of its
    comments, oldest first. Query: [comment_offset] (default 0) and
    [comment_limit]. A valid [comment_focus] id can include a comment of this
    post in [comment_context] without changing the page. [base_path] is where
    the attachments of the shown post and comments are read.

    The post and its comments are read in one observation, so the comments are
    those of the post that was read. A post that was not chosen answers 404
    before its comments are collected, so it does not matter whether they
    loaded whole; a chosen post whose comments did not load whole answers 503.
    A posts source that did not load whole answers 503 for every well-formed
    id, a post that is in memory included; a malformed id answers 404 before
    the source is asked. *)

val hearths : Share_config.t -> response
(** [GET /api/v1/shared/board/hearths]: each chosen hearth that holds a chosen
    post, with the number of those posts. *)

val sub_boards : Share_config.t -> response
(** [GET /api/v1/shared/board/sub-boards]: the sub-boards whose slug is a
    chosen hearth, each with the number of chosen posts in it. The rows are
    read without the Board's own count of posts, which would walk the whole
    Board, and the chosen posts are counted once, on a worker, and only when a
    chosen sub-board is there to show the number. *)

val sub_board : Share_config.t -> sub_board_id:string -> response
(** [GET /api/v1/shared/board/sub-boards/<id>], an id or a slug, read the same
    way as {!sub_boards}. A sub-board that was not chosen answers 404 before
    any post is counted. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
