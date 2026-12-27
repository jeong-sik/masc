(** What a direction key does in the Knowledge workspace. A list selection that
    moved asks for the page, post or document it now names. *)

val apply_move : delta:int -> Model.t -> Model.t * Cmd.t list

val read_board_selection : before:Model.t -> Model.t -> Model.t * Cmd.t list
(** Read the selected post after moving, folding or finishing a filter. *)

val settle : Model.t -> Model.t
(** Puts the focused pane back inside its list or its text, as a move by nothing
    would. Asks for nothing. *)
