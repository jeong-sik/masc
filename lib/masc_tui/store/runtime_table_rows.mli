(** How many rows the list of a Runtime screen shows at once, by the pane that
    has the focus. A selection moves its list by this many. *)

val addons_browser : pane:int -> Runtime_state.t -> Model.t -> int

val tools_usage : pane:int -> Runtime_state.t -> Model.t -> int
