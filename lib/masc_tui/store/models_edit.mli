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

type listing = Unlisted | Listed_on of string | Retired_listing
(** Only an account listing is tied to a particular settings revision.
    Once retired, it stays so even when that revision reappears. *)

type description = {
  max_context : int;
  tools_support : bool option;
  efforts : effort list option;
  images_support : bool option;
  listing : listing;
      (** The file read to obtain this account's listing, when the description
          uses it. Kept by the editor and never sent as a model property. *)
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
  | New_order of {
      name : string;
      first : call;
      next : call list;
      limit : int option;  (** The most context it uses. *)
      for_everybody : bool;  (** As {!For_everybody}, in the same save. *)
    }  (** The first order there is becomes everybody's in any case. *)
  | Limit_order of { order : string; tokens : int option }
  | Remove_order of { order : string; keepers_to : string option }
  | Remove_orders of string list  (** Orders nobody uses, all in one save. *)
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
  | Leave_default of { job : string; without : (string * string) list }
      (** The job gets steps of its own. They begin as those of the default
          order, which it followed until now. [without] are the models of it,
          by service and id, that cannot do the job. *)
  | Follow_default of string  (** The job gives its own steps up. *)

type obstacle =
  | Order_missing of string
  | Order_taken of string  (** A new order needs a name of its own. *)
  | Job_missing of string
  | Step_missing of at
  | Service_missing of string
  | Account_missing of { service : string; account : string }
  | Listing_changed
      (** A model description came from an account listing on a different file. *)
  | Settings_moved_on
      (** The steps a person agreed to lose with an account were those of before. *)
(** What keeps a change from being made on these settings. *)

val set_apart : Wire_models.t -> string list
(** The Keepers with a choice of their own. An order for everybody takes it from them. *)

val first_order : string
(** What the first order is called. The settings that come with MASC call theirs the
    same. *)

val moves_default : Wire_models.t -> string list -> bool
(** Whether putting these Keepers on an order makes that the default too. *)

val plain : service:string -> Wire_model_connections.suggestion -> spec
(** A step that says no more than which model and how hard it reasons. *)

val begun_with : Wire_models.t -> spec -> change list
(** Makes the first order of this step, for every Keeper. Nothing where there is an
    order: an account is only connected then. *)

val still_listed : Wire_models.t option -> call -> bool
(** Whether this call can be kept in an unfinished order. [None] means a
    conflict proved that the file changed before we could read it. *)

val follow : Wire_models.t option -> t -> t
(** Retire any listing the current file can no longer vouch for. *)

val changes : Wire_models.t -> t -> (change list, obstacle) result
(** Every key of a step that the change does not name goes back as it was
    read. [Ok []] when there is nothing to save, such as moving the first step
    earlier.

    A change that makes a step call a service whose accounts have no order
    yet also gives the service the order its accounts are listed in, which the
    screen says before it saves. *)

val passing_over : Wire_models.t -> (string * string) list -> t -> t option
(** The change without these models, which the server said cannot do the work
    they are asked for. Only a job that leaves the default order goes without
    them: they were passed over while it followed. [None] when that leaves
    nothing to save. *)

val left_out :
  Wire_models.t ->
  job:string ->
  without:(string * string) list ->
  (string * Yojson.Safe.t) list
(** What the steps of the default order send along and a job that leaves it does not
    take. *)

val agreed_to_lose : t -> lone_step list
(** The steps a person was shown, and agreed to lose with an account. *)

val afresh : t -> t
(** The change as it is first asked for, without what came of an answer of the
    server: the models a job passes over, and that the steps the person was
    shown go with an account. That holds for the settings of then. *)

val own_steps : job -> step list
(** Those of a job that follows the default order are the order's, not its
    own. *)

val steps : Wire_models.t -> owner -> (step list, obstacle) result
(** An empty media seat has no step. Of a job it is {!own_steps}. *)

val step_at : Wire_models.t -> owner -> int -> step option
(** Counted from 0. *)

val every_step : Wire_models.t -> (owner * int * step) list
(** Each step there is, once, with its list and its place in it. *)

val steps_calling : Wire_models.t -> service:string -> model:string -> at list
(** Every step that calls the model, whatever its effort and its accounts. *)

val place : Wire_models.t -> at -> int option
(** Where the step is now: its own place, or wherever a step that says the
    same is when another one is there. *)

val number : Wire_models.t -> at -> int
(** The same, counted from 1. The place it had when the step is gone. *)

val target : int -> direction -> int
(** Where what has this number goes. *)

val number_now : Wire_models.t -> t -> owner -> int -> int
(** Where a step of the list the change leaves is in the list as it is, both counted
    from 0. A step the change adds comes after the last one. *)

val takes_away : t -> at -> bool
(** Whether the change removes the step or has it say something else. *)

val account_order : service -> string list
(** The accounts the service's steps call, in order. While nobody has set an
    order it is the accounts that are on, as they are listed. *)

val asked : service -> string list option -> string list
(** The accounts a step asks for: those it names, or else the order of the service. *)

val called : service -> string list option -> string list
(** Those of them that are on. *)

val account_number : Wire_models.t -> service:string -> account:string -> int option
(** Where the account is in that order, counted from 1. *)
