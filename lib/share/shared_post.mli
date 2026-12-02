(** A Board post as the shared routes show it (RFC
    accounts-read-a-running-installation 3.3).

    A [t] holds the columns the shared routes show and exists only for a post
    the operator chose. {!to_yojson} writes those columns and no others, so a
    column left out here cannot reach a response: [meta], [origin],
    [thread_id], [audience], who reacted, and where a closed post continues. *)

type t

val in_chosen_hearth : Share_config.t -> Board.post -> bool
(** Whether the hearth of the post is in {!Share_config.board_hearths}, whatever
    the visibility of the post. {!selected} is this and a visibility other than
    [Direct]. The preview of the [share] table counts a [Direct] post of a
    chosen hearth with this, to say that it is never shown. *)

val selected : Share_config.t -> Board.post -> bool
(** The one decision about a post. A [Public], [Unlisted] or [Internal] post is
    chosen when its hearth is in {!Share_config.board_hearths}. A [Direct] post
    is never chosen, whatever its hearth, and a post without a hearth is never
    chosen. *)

val of_post :
  Share_config.t -> reactions:Board.reaction_summary list -> Board.post -> t option
(** [Some] exactly when {!selected}. Of each reaction summary only the emoji
    and its count are kept. *)

val id : t -> string

val attachment_ids : t -> string list

val to_yojson :
  attachment_meta:(string -> Attachment_store.meta option) -> t -> Yojson.Safe.t
(** The columns of [t]. [is_signal] is the Board feed's classification;
    [attachments] is the {!Shared_attachment_ref} list of the
    [attachment_ids] of [t]. *)
