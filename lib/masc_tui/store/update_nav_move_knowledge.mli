(** What a direction key does in the Knowledge workspace. A list selection that
    moved asks for the page, post or document it now names. *)

val apply_move :
  delta:int -> pane_index:int -> viewport_rows:int -> Model.t -> Model.t * Cmd.t list
