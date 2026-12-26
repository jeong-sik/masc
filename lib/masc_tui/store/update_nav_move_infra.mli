(** What a direction key does in the Infra workspace. A list selection that moved
    asks for the file or the sandbox it now names. *)

val apply_move : delta:int -> viewport_rows:int -> Model.t -> Model.t * Cmd.t list

val settle : viewport_rows:int -> Model.t -> Model.t
(** Puts the focused pane back inside its list or its text, as a move by nothing
    would. Asks for nothing. *)
