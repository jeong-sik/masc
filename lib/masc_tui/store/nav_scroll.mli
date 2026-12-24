(** Scrolls a pane whose offset the navigation state keeps. [max_scroll] is how
    far the pane goes; the offset stays between it and zero. *)

val json_card : max_scroll:int -> delta:int -> Model.t -> Model.t * Cmd.t list

val inspector : max_scroll:int -> delta:int -> Model.t -> Model.t * Cmd.t list
