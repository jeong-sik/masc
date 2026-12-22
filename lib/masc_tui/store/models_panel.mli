(** What is open over the Models screen: a list to pick from, or one value to
    write. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type orders_for =
  | Keepers_go of string list  (** Where these Keepers go. *)
  | Users_go of string
      (** Where the ones that use this order go when it is removed. *)

type keepers_of = {
  order : string option;  (** Its Keepers come first in the list. *)
  marked : string list;  (** The names to move together. *)
}

type 'a finder = {
  subject : 'a;
  query : string;
  cursor : int;
}

type t =
  | Model of Models_choice.t
  | Keepers of keepers_of finder
  | Orders of orders_for finder
  | Menu of { row : Models_rows.t; cursor : int }
  | Value of { value : Models_value.t; text : string }

val find_keepers : string option -> t
(** Every Keeper, those of the order first. *)

val find_keeper : string -> t
(** The Keepers with this name typed, so it stands first. *)

val find_order : Wire_models.t -> from:string option -> orders_for -> t
(** Starts on [from], and where a Keeper that is there already walks now. *)

val write : Wire_models.t -> Models_value.t -> t
(** Starts with what it is now. *)

val keepers : Wire_models.t -> keepers_of finder -> keeper list
val orders : Wire_models.t -> orders_for finder -> order list
(** What the typed words leave, without the order that is being removed. A name
    typed in full stands first. *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** Stays on the same name when the settings are read again. *)

(** {1 What can be set on a line besides its steps} *)

type does =
  | Save of Models_edit.t
  | Write of Models_value.t
  | Remove of string  (** An order. *)

type item = {
  words : Say.t;
  now : string;  (** What it is set to, when it is a value. *)
  does : does;
}

val menu : Wire_models.t -> Models_rows.t -> item list
(** Empty when nothing can be set there. *)

val menu_title : Wire_models.t -> Models_rows.t -> Say.t
