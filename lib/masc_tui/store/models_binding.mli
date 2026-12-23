(** What the keys do on the Models screen. The hints under the screen and what
    a key does come from the same list, so a hint never names a key that does
    nothing. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

type act = Models_store.t -> Models_store.t * Models_request.t list

type key =
  | Enter
  | Escape
  | Tab
  | Back_tab
  | Left
  | Right
  | Up
  | Down
  | Delete  (** Ctrl+D too, for a keyboard without this key. *)
  | Letter of string

type t = {
  hint : (string * Say.t) option;
      (** [None] for a key that only says why it does nothing here. *)
  keys : (key * act) list;
      (** Empty for a key that belongs to the app and is worth naming here. *)
}

val on : ?key:key -> string -> ko:string -> en:string -> act -> t
(** One key. [key] is the letter that is shown unless it is given. *)

val pair : string -> ko:string -> en:string -> (key * act) list -> t

val close : ko:string -> en:string -> t
(** Escape, which closes what is open. *)

val refuses : string -> Say.t -> t
(** A letter that does nothing here and says why. *)

val read : Keymap.Input.key_event -> key option
(** [None] for another key with Ctrl or Alt held, and for one no binding uses. *)

val find : t list -> key -> act option

(** {1 What a key does} *)

val quiet : (Models_store.t -> Models_store.t) -> act
(** Changes only what is shown. *)

val show : Models_panel.t -> act

val change : Models_panel.t -> act
(** Goes on in the panel that is open. *)

val tell : Say.t -> act

val asks : Models_request.t -> act
(** Changes nothing that is shown. *)

val save : Models_edit.t -> act

val remove_order : Wire_models.t -> string -> act
(** Asks where the ones that use the order go, when somebody does. *)
