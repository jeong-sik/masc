(** Runs the action the keymap gives a key. A key without one leaves the model
    as it is. *)

open Masc_tui_core
open Masc_tui_keymap

val run :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
(** In the scopes of whatever has the focus. *)

val run_only :
  Keymap.action list ->
  scope_chain:Keymap.scope list ->
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
(** Only these actions. A surface that hides the others uses it, so that no key
    changes what cannot be seen. *)

val quit_only :
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.Input.key_event ->
  Model.t * Cmd.t list
