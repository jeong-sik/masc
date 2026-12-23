(** The keys of the Models screen, for the line the person is on. *)

open Masc_tui_core
open Masc_tui_keymap

type hints = {
  here : (string * Say.t) list;  (** For this line, or for what is open. *)
  anywhere : (string * Say.t) list;  (** For the whole screen. *)
}

val hints : Models_store.t -> hints
(** Only the keys that do something now. *)

val press :
  page:int ->
  Keymap.Input.key_event ->
  Models_store.t ->
  (Models_store.t * Models_save.request list) option
(** [page] is how many lines one page moves. [None] for a key the screen has
    no use for: it is the app's. *)

val scroll : int -> Models_store.t -> Models_store.t
(** Moves by lines, in the list or in what is open over it. *)

type pasted =
  | Nothing_open  (** Over the list, which takes no text. *)
  | Taken of Models_store.t  (** Written where a letter would be written. *)
  | Not_taken  (** What is open takes no text now. *)

val paste : string -> Models_store.t -> pasted
