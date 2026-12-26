(** The middle tab of the Ctrl+T drawer: how full the Keeper's context is, what
    fills it, and what the last turns did to it. *)

val rows : Model.t -> keeper:string -> Queue_drawer_page.row list
