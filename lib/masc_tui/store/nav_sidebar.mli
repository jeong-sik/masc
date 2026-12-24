(** The sidebar's focus and cursor, and what a move to another surface puts away. *)

val enter_sidebar_focus : Model.t -> Model.t

val exit_sidebar_focus : Model.t -> Model.t

val clear_btw_if_leaving : Model.t -> Drafts.t -> Drafts.t

val sidebar_inner_height : Model.t -> int
(** Rows inside the sidebar: the height of its rect, or the inner body height
    when there is no sidebar rect, less two; at least 1. *)

val close_drawer_if_floating : Model.t -> bool option
