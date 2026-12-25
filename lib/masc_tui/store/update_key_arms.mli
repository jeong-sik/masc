(** The confirmations that one key arms and the same key, pressed again, gives:
    quitting, stopping a Keeper, clearing the token and deleting a personal
    conversation. *)

open Masc_tui_core
open Masc_tui_keymap

type settled =
  | Goes_on of Model.t
      (** The key is still to be handled. Unless it gives a confirmation, that
          confirmation is no longer armed. *)
  | Cancelled of Model.t  (** Esc only took an armed confirmation back. *)

val settle :
  now:Clock.Mono.t -> Model.t -> Keymap.Input.key_event -> settled
(** Comes before every other use of a key, so no screen has to disarm these. *)
