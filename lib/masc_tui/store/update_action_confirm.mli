(** Enter. *)

open Masc_tui_core
open Masc_tui_keymap

val confirm_selected :
  now:Clock.Mono.t ->
  press:(Model.t -> Keymap.action -> Model.t * Cmd.t list) ->
  Model.t ->
  Model.t * Cmd.t list
(** Goes to what has the focus: the sidebar, the composer, the open overlay, or
    the selected row. [press] is for a palette line that stands for a key. *)
