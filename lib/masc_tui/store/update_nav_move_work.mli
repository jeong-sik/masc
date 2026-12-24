(** What a direction key does in the Work workspace, by its active tab. *)

open Masc_tui_keymap

val apply_move :
  delta:int ->
  pane_index:int ->
  viewport_rows:int ->
  Model.t ->
  Keymap.move_dir ->
  Model.t * Cmd.t list
