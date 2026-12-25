(** What each key does: exhaustive over {!Keymap.action}. *)

open Masc_tui_core
open Masc_tui_keymap

val execute_action :
  now:Clock.Mono.t -> Model.t -> Keymap.action -> Model.t * Cmd.t list
