(** A Board sub-board as the shared routes show it (RFC
    accounts-read-a-running-installation 3.3). A sub-board's slug is a hearth,
    so it is shown when that hearth was chosen. [owner], [members] and
    [access] are not columns of a [t]. *)

type t

val of_sub_board : Share_config.t -> post_count:int -> Board.sub_board -> t option
(** [Some] when the slug is a chosen hearth. [post_count] is the number of
    chosen posts in that hearth, counted by [Board_dispatch.list_hearths] with
    {!Shared_post.selected}: the count the Board keeps includes posts that were
    not chosen. *)

val to_yojson : t -> Yojson.Safe.t
