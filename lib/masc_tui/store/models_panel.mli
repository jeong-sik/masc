(** What is open over the Models screen: a list to pick from, one value to
    write, an account to get into, or what came of asking the models. *)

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
  chosen : string option;  (** Its name. *)
}

(** What an item of a menu does. *)
type does =
  | Save of Models_edit.t
  | Write of Models_value.t
  | Remove of string  (** An order. *)

type cost =
  | Steps of {
      steps : Wire_models_write.lone_step list;
          (** Nobody else answers these, so they go too. *)
      cursor : int;
      is_changed : bool;
          (** They are not the ones that stood here before: the server named others, or
              the settings were read again. *)
    }
  | Whole_orders of string list
      (** These would have no step left. They need another model first. *)
(** What taking an account out does to the steps that call it. *)

type t =
  | Model of Models_choice.t
  | Keepers of keepers_of finder
  | Orders of orders_for finder
  | Find of Models_find.t  (** A line of the screen to go to. *)
  | Menu of { row : Models_rows.t; chosen : does option }
  | Value of {
      value : Models_value.t;
      text : string;
      opened_with : string;  (** What it was then. *)
    }
  | Connect of Models_connect.t
  | Get_in of { entry : Models_entry.t; behind : Models_connect.t option }
      (** [behind] is where a person goes back to. *)
  | Joining of Models_save.joining
      (** Open until the account is connected. There is nothing to do in it. *)
  | Check of Models_check.t
  | Disconnect of { account : string; cost : cost }
  | Remove_login of {
      kept : Models_connect.kept;
      behind : Models_connect.t;
      attempt : int option;
          (** The number it went out with, until the answer comes. *)
    }  (** Nothing brings the login back, so this is asked first. *)

val find_keepers : Wire_models.t -> string option -> t
(** Every Keeper, those of the order first. *)

val find_keeper : string -> t
(** The Keepers with this name typed, so it stands first. *)

val find_order : Wire_models.t -> from:string option -> orders_for -> t
(** Starts on [from]. When one of the Keepers is on that order already, or there is
    no [from], it starts on the first order none of them is on. *)

val open_menu : Wire_models.t -> Models_rows.t -> t
(** Starts on its first item. *)

val disconnect : Wire_models.t -> string -> t
(** Says what goes with the account, as far as the settings tell. *)

val write : Wire_models.t -> Models_value.t -> t
(** Starts with what it is now. *)

val keepers : Wire_models.t -> keepers_of finder -> keeper list
val orders : Wire_models.t -> orders_for finder -> order list
(** What the typed words leave, without the order that is being removed. A name
    typed in full stands first. *)

val keeper_name : keeper -> string
val order_name : order -> string
(** What a finder keeps of the one that is chosen. *)

val from_first_keeper : Wire_models.t -> keepers_of finder -> keepers_of finder
val from_first_order : Wire_models.t -> orders_for finder -> orders_for finder
(** On the first that the typed words leave. While nothing is typed, an order that one
    of the Keepers is on already is passed over. *)

val takes_text : t -> bool
(** Whether a letter is text there, not a key. *)

val awaits_login : t -> bool
(** A login that nothing is written for. *)

val joining : t -> Models_save.joining option

val unread : why:Say.t -> t -> t
(** What it was about to read does not come. *)

val retire_listings : t -> t
(** Retire choices on a model panel once the server reports a conflict. *)

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** When the settings are read again. A Keeper that is gone goes nowhere. *)

(** {1 What can be set on a line besides its steps} *)

type item = {
  words : Say.t;
  now : string;  (** What it is set to, when it is a value. *)
  does : does;
}

val item_does : item -> does

val menu : Wire_models.t -> Models_rows.t -> item list
(** Empty when nothing can be set there, or when the line is gone. *)

val menu_title : Wire_models.t -> Models_rows.t -> Say.t

val lost : Wire_models.t -> t -> Say.t option
(** Said while what was chosen is gone from the list. *)
