(** The lines of the Models screen a person can stand on: one line is one
    thing to change. *)

open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

type t =
  | Without_order  (** The Keepers that use something else than an order. *)
  | Order of string  (** The order itself: its name, and who uses it. *)
  | Step of { owner : owner; step : int }  (** Counted from 0. *)
  | Empty_seat of media_seat  (** Where MASC picks until a person does. *)
  | Unused_orders  (** Folds and unfolds the orders nobody uses. *)
  | Context_cap
      (** The limit that holds for every order, in the title of the orders. *)
  | Service of string
      (** Where a service starts. Only a service with several accounts has
          something to say there. *)
  | Account of { service : string; account : string }
  | Described of { service : string; model : string }
      (** A model a person wrote down for a service. *)
  | Off_services
      (** Folds and unfolds the services whose accounts are all off. *)
  | Job of string
  | Follows_default of string
      (** Under the name of a job, in place of steps of its own. *)

val equal : t -> t -> bool

type section =
  | Orders
  | Accounts
  | Jobs

val section : t -> section

type folds = {
  unused : bool;
  off : bool;
}
(** Which of the folded lines are open. *)

val folded : folds

val list : folds -> Wire_models.t -> t list
(** In the order they are drawn: the orders, the accounts, the jobs MASC runs
    itself. Empty while no account is connected. *)

val first : section -> t list -> int option
(** Where a person starts in a part of the list: below its title. *)

type orders = {
  used : order list;  (** The default first and the spare last. *)
  unused : order list;
      (** No Keeper walks it, no Fusion seat names it, and it is neither the
          default nor the spare. *)
}

val orders : Wire_models.t -> orders

val walkers : Wire_models.t -> string -> keeper list
(** The Keepers that walk an order. *)

val follows_default : job -> bool

val go_by_default : Wire_models.t -> job list
(** The jobs that are on and have no steps of their own. Whichever order is the
    default serves them, or will once there is one. *)

val followers : Wire_models.t -> string -> job list
(** Those jobs, when this order is the default. *)

type jobs = {
  waiting : job list;
      (** Before there is any order: the jobs without a model. The first order
          brings it, and there is nothing else to do about them, so nobody can
          stand on them. *)
  shown : job list;
}

val jobs : Wire_models.t -> jobs

val without_order : Wire_models.t -> keeper list
(** The Keepers that use something else than an order. *)

val is_off : service -> bool

val of_service : service -> t list

val without_count : Wire_models.t -> path:string -> (service * account) option
(** The account that has to say how many calls it takes at once, when that is the
    key the server names in an [Invalid] refusal. An internal job calls only an
    account that says it. *)

val of_refusal : Wire_models.t -> refusal -> t option
(** The line a refusal is about. [None] when the server names none. *)

val of_edit : Wire_models.t -> Models_edit.t -> t option
(** Where the thing a change made or moved is, once the settings have it.
    [None] when it is still where it was. *)

val nearest : t list -> t -> t option
(** The line itself, or the last step of the same list when that step is not
    there, as when a step that was to be added is refused. *)

val step : Wire_models.t -> t -> Models_edit.at option
(** The step on the line. *)
