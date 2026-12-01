(** A Board comment as the shared routes show it (RFC
    accounts-read-a-running-installation 3.3).

    A comment is shown with the post it belongs to and only when that post was
    chosen, so {!of_comment} asks for the chosen {!Shared_post.t}. [meta],
    [origin] and [audience] are not columns of a [t]. *)

type t

val of_comment : post:Shared_post.t -> Board.comment -> t option
(** [None] when the comment belongs to another post. *)

val attachment_ids : t -> string list
val to_yojson : t -> Yojson.Safe.t
