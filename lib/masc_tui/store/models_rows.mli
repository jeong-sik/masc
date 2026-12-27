(** The lines of the Models screen a person can stand on: one line is one
    thing to change. *)

open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Wire_models_answer

type t =
  | Without_order  (** The Keepers that are on no order, which have no model. *)
  | Order of string  (** The order itself: its name, and who uses it. *)
  | Step of Models_edit.at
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
  | Quiet_jobs  (** Folds and unfolds {!jobs.quiet}. *)

val equal : t -> t -> bool

type section =
  | Orders
  | Accounts
  | Jobs

val section : t -> section

type folds = {
  unused : bool;
  off : bool;
  quiet : bool;
}
(** Which of the folded lines are open. *)

val folded : folds

val list : folds -> Wire_models.t -> t list
(** In the order they are drawn: the orders, the accounts, the jobs MASC runs
    itself. *)

val first : section -> t list -> int option
(** Where a person starts in a part of the list: below its title. *)

type orders = {
  used : order list;  (** The default first and the spare last. *)
  unused : order list;
      (** No Keeper walks it, and it is neither the default nor the spare. *)
}

val orders : Wire_models.t -> orders

val in_shown_order : Wire_models.t -> order list
(** Default first, spare last, all others in file order, including orders
    that receive turns only from another order. *)

val patches : Wire_models.t -> string -> patch list
(** Those that call this order: they name it, or name none while it is the default one. *)

val patches_naming : Wire_models.t -> string -> string list
(** The names of those that have this order written in them. No change of the order
    reaches them. *)

val patches_astray : Wire_models.t -> string list
(** The names of those with an order written in them that is not there. Nobody answers what
    they ask of it. *)

val walkers : Wire_models.t -> string -> keeper list
(** The Keepers that walk an order. *)

val without_order : Wire_models.t -> keeper list

val follows_default : job -> bool

val go_by_default : Wire_models.t -> job list
(** The jobs that are on and have no steps of their own. Whichever order is the
    default serves them, or will once there is one. *)

val followers : Wire_models.t -> string -> job list
(** Those jobs, when this order is the default. *)

(** What MASC calls behind the scenes. *)
type work =
  | Internal of job
  | Image_seat of media

type jobs = {
  waiting : job list;
      (** Before the first order: the jobs without a model. It brings them one, and
          there is nothing else to do about them, so nobody can stand on them. *)
  asking : work list;
      (** On, and nobody does it now or the server goes past one of its steps. A seat
          whose own model is away is here too, and the one that reads images when
          nobody chose a model for it and MASC finds none. *)
  quiet : work list;
      (** The rest: somebody does them now, they are off, or they only wait for the
          default order, as {!with_the_default} has them. *)
}

val is_away : media -> bool
(** The model a person chose for the seat is not called now. *)

val is_undone : work -> bool
(** On, and nobody does it now. Only the chosen model reads images. While the one that
    makes them is away, it is not done only when MASC finds no other. *)

val default_answers : Wire_models.t -> bool
(** Somebody in the default order answers now. *)

val with_the_default : Wire_models.t -> job list
(** The jobs nobody does now for the one reason that nobody in the default order
    answers. *)

val all_run : Wire_models.t -> bool
(** Some job is on, and somebody does each one that is. [false] too while MASC finds
    nobody to read images, and while the server runs no settings. *)

val jobs : Wire_models.t -> jobs

val is_awaited : Wire_models.t -> string -> bool
(** Whether the turn of some Keeper comes to this order: of one that walks it, or
    from an order where nobody is ready. *)

(** Why the server runs no settings at all, so that no Keeper is answered and no job
    runs. *)
type halt =
  | Not_read_yet  (** The file is fine, and the server has to read it. *)
  | Not_accepted of string  (** In the server's own words. *)
  | No_model  (** No order is made yet, and nothing is wrong. *)

val halt : Wire_models.t -> halt option
(** [None] while the server runs some settings. *)

val answers_in : Wire_models.t -> order -> position option
(** What answers the turns the order gets now. A turn that comes from another order
    goes past the steps it does not fit, so while no Keeper walks this one, it is
    the call of such a turn. *)

val is_off : service -> bool

val takes_turns : service -> bool
(** Whether another account is called when one of them rests. *)

val of_service : service -> t list

val step : t -> Models_edit.at option
(** The step on the line. *)

(** {1 Finding a line} *)

type spot =
  | Line of t
  | Number of {
      owner : owner;
      step : int;  (** Counted from 0. *)
    }  (** For what the server and a change say of a step. *)

val at_spot : ?before:t list -> t list -> spot -> t option
(** The line that is there now. A step is the same while it calls the same model
    through the same accounts, whatever its number is by now. One that was there
    beside it [before] is another one. *)

val nearest : t list -> spot -> t option
(** Without a step of that number, the last line of the same list: one that was to
    be added is refused, or the last one was taken out. For a job that is off or
    follows the default order that is the line that names it. *)

val of_refusal : Wire_models.t -> refusal -> spot option
(** The line a refusal is about. [None] when the server names none. *)

val of_edit : Wire_models.t -> Models_edit.t -> spot option
(** Where the thing a change made is, once the settings have it. [None] when it
    made none. *)
