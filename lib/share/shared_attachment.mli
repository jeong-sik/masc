(** An attachment as the shared routes serve it (RFC
    accounts-read-a-running-installation 3.2 and 3.3).

    A [t] exists only for a [Durable] attachment that a chosen record points at,
    and the route gets the bytes through {!meta}, so an attachment nothing
    chosen points at cannot be served. The records are the chosen
    {!Shared_post.t}, {!Shared_comment.t} and {!Shared_page.t}; text in a body
    is not searched. *)

type record =
  | Post of Shared_post.t
  | Comment of Shared_comment.t
  | Wiki_page of Shared_page.t

type t

val points_at : record -> sha256:string -> bool
(** The one decision about pointing, for the attachment whose bytes have the
    digest [sha256]: a post or a comment points at it by its id
    ([att_<sha256>]) in [attachment_ids], a wiki page by [sha256] in
    [media_refs]. A [sha256] that is not 64 lowercase hex characters is pointed
    at by nothing. It reads no store, so a route asks it before it reads the
    metadata of an attachment. *)

val of_meta : record -> Attachment_store.meta -> t option
(** [None] unless [record] {!points_at} the attachment of [meta] and [meta] is
    [Durable]. *)

val meta : t -> Attachment_store.meta
