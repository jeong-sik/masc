(** What a direction key does in the Runtime workspace. A list selection that
    moved asks for what it now names: a browser's tabs, a package's preview or a
    connector's channels. *)

val apply_move :
  delta:int -> pane_index:int -> viewport_rows:int -> Model.t -> Model.t * Cmd.t list
