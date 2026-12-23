(** What a person changes on the Models screen, and the request that saves it.

    A change is kept as what the person did, not as the lists it leaves. A
    step is named by its place and by what it said, so the same change still
    finds it after the settings are read again: after a 409, or after the
    change saved just before it. *)

open Masc_tui_protocol
open Wire_models
open Wire_models_write

type at = {
  owner : owner;
  step : int;  (** Counted from 0. *)
  was : spec;
}

type direction =
  | Earlier
  | Later

type description = {
  max_context : int;
  tools_support : bool option;
}
(** What a person says of a model the catalog does not know. *)

type call = {
  spec : spec;
  describe : description option;
}
(** A step as a person chose it. *)

type t =
  | Set of setting
  | Add_step of { owner : owner; call : call }  (** After the last step. *)
  | Change_step of { at : at; call : call }
  | Drop_values of at  (** The step stops sending request values of its own. *)
  | Move_step of { at : at; by : direction }
  | Remove_step of at
  | New_order of { name : string; call : call }
      (** Becomes the default when it {!answers_everybody}. *)
  | Limit_order of { order : string; tokens : int option }
  | Remove_order of { order : string; keepers_to : string option }
      (** The Keepers that walk it go to [keepers_to], which also becomes the
          default when the removed order was it. [None] when nobody walks
          it. *)
  | Put_keepers of { keepers : string list; order : string }
      (** A Keeper put on the default order follows the default again. One
          that is there already stays as it is. While the default is not an
          order, moving all who follow it makes the order the default. *)
  | For_everybody of string
      (** The order becomes the default, and no Keeper keeps another one. *)
  | Replace_model of {
      service : string;
      model : string;
      with_ : replacement;
      describe : description option;
    }
  | Move_account of { service : string; account : string; by : direction }
  | Keep_aside of { service : string; account : string }
  | Put_in_order of { service : string; account : string }  (** Last. *)
  | Start_from of { service : string; start : service_start }

type obstacle =
  | Order_missing of string
  | Order_taken of string  (** A new order needs a name of its own. *)
  | Step_missing of at
  | Service_missing of string
  | Account_missing of { service : string; account : string }
(** What keeps a change from being made on these settings. *)

val answers_everybody : Wire_models.t -> bool
(** Whether a new order would be the first one, with no Keeper on anything else. The
    order becomes the default then. A Keeper that is given something else stays with
    it, until a person moves it. *)

val first_order : string
(** What an order that {!answers_everybody} is called. The settings that come with
    MASC call theirs the same. *)

val moves_default : Wire_models.t -> string list -> bool
(** Whether putting these Keepers on an order makes that the default too. *)

val changes : Wire_models.t -> t -> (change list, obstacle) result
(** Every key of a step that the change does not name goes back as it was
    read. [Ok []] when there is nothing to save, such as moving the first step
    earlier.

    A change that makes a step call a service whose accounts have no order
    yet also gives the service the order its accounts are listed in, which the
    screen says before it saves. *)

val steps : Wire_models.t -> owner -> (step list, obstacle) result

val step_at : Wire_models.t -> owner -> int -> step option
(** Counted from 0. *)

val every_step : Wire_models.t -> (owner * int * step) list
(** Each step there is, with its list and its place in it. *)

val steps_calling : Wire_models.t -> service:string -> model:string -> at list
(** Every step that calls the model, whatever its effort and its accounts. *)

val place : Wire_models.t -> at -> int option
(** Where the step is now: its own place, or wherever a step that says the
    same is when another one is there. *)

val number_now : Wire_models.t -> t -> owner -> int -> int
(** Where a step of the list the change leaves is in the list as it is, both counted
    from 0. A step the change adds comes after the last one. *)

val takes_away : t -> at -> bool
(** Whether the change removes the step or has it call something else. *)

val account_order : service -> string list
(** The accounts the service's steps call, in order. While nobody has set an
    order it is the accounts that are on, as they are listed. *)
