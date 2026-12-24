(** What a direction key does in the Infra workspace. A list selection that moved
    asks for the file or the sandbox it now names. *)

val apply_move :
  delta:int -> pane_index:int -> viewport_rows:int -> Model.t -> Model.t * Cmd.t list
