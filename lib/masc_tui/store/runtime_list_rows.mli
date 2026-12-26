(** How many rows the list of the open Runtime tab shows at once, by the pane
    that has the focus. A selection moves its list by this many. *)

val shown : pane:int -> Runtime_state.t -> Model.t -> int
