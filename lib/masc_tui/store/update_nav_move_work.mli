(** What a direction key does in the Work workspace, by its active tab. *)

open Masc_tui_keymap

val apply_move :
  delta:int ->
  pane_index:int ->
  viewport_rows:int ->
  Model.t ->
  Keymap.move_dir ->
  Model.t * Cmd.t list

val move_focused_dive : delta:int -> Model.t -> Model.t * Cmd.t list
(** Moves the focused pane of the Goal, Task or verification that is open on the
    whole screen: a selection in a list, or what the pane scrolls. *)
