(** What a direction key does while an overlay is open. *)

open Masc_tui_core
open Masc_tui_keymap

val apply_move :
  delta:int ->
  viewport_rows:int ->
  Nav.overlay ->
  Model.t ->
  Keymap.move_dir ->
  Model.t * Cmd.t list
