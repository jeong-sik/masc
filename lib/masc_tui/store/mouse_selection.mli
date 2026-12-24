(** Text selected on screen with the mouse, from the first cell to the copy. *)

open Masc_tui_core

val equal_cell_pos : Model.cell_pos -> Model.cell_pos -> bool

val equal_mouse_selection_state : Model.mouse_selection_state -> Model.mouse_selection_state -> bool

val clear_mouse_selection : Model.t -> Model.t

val begin_mouse_selection : x:int -> y:int -> Model.t -> Model.t

val extend_mouse_selection : x:int -> y:int -> Model.t -> Model.t

val settle_mouse_selection : Model.t -> Model.t

val mark_mouse_selection_copied : Model.t -> Model.t

val mouse_selection_rect : Model.t -> Rect.t option

val mouse_selection_is_pending_copy : Model.t -> bool
