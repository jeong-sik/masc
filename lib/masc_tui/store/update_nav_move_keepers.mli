(** What a direction key does in the Keepers workspace: it moves the roster, or
    the tab of the selected Keeper when that has the focus. *)

open Masc_tui_keymap

val apply_move :
  delta:int ->
  pane_index:int ->
  viewport_rows:int ->
  Model.t ->
  Keymap.move_dir ->
  Model.t * Cmd.t list

val settle_identity_selection : before:Model.t -> Model.t -> name:string -> Model.t
(** Keeps Keeper [name]'s identity selection on what it named after a reply
    changed the tab's rows ([before] is the model the reply arrived on): a
    selected account's row that went moves the selection to its service's
    row, and the scroll moves as far as the selection did. *)
