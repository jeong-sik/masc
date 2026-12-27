(** What a change does, said before it is saved. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models_write

val keepers : int -> Say.t
(** [Keeper 34명]. *)

val of_the_spare : Say.t
(** Who comes to the spare order. *)

val first_names : most:int -> string list -> string * int
(** The names up to [most], and how many are left out. It is never one that is. *)

val keepers_named : most:int -> string list -> Say.t
(** [Keeper planner, triage 외 3명]: up to [most] names, and how many more there are. *)

val moved_keepers : string list -> Say.t
(** The Keepers as what a sentence moves: [Keeper 2명을], or one by its name. *)

val jobs : int -> Say.t
(** [내부 작업 2개]. *)

val patches : int -> Say.t
(** [패치 2개]. *)

val users : walkers:int -> followers:int -> Say.t option
(** The Keepers and the jobs an order serves, as the subject of a sentence.
    [None] when there are none. *)

val step : Wire_models.t -> elsewhere:bool -> owner -> int -> Say.t option
(** Who calls the step at this place (from 0), and when. [elsewhere] when more
    than this step changes with it. *)

type places = {
  steps : Models_edit.at list;  (** Every step that calls the model. *)
  owners : owner list;  (** Each once, as they are shown. *)
  walkers : int;  (** The Keepers that walk one of them. *)
}

val places : Wire_models.t -> service:string -> model:string -> places

val released : Models_drop.tense -> Wire_models.t -> Say.t list
(** How many Keepers lose a choice of their own to an order for everybody. The settings
    are those from before it. *)

val along : Wire_models.t -> Models_edit.t -> Say.t list
(** What a change of a menu does, when what it is chosen by does not say so: the
    Keepers it moves, whether it changes the default order, and what an account that
    is kept aside is for. *)

val loses : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
(** What the step says now and will not say with this model: how hard to reason, request
    options and accounts. *)

val warnings :
  Wire_models.t -> Models_choice.t -> Models_items.line ->
  room:int -> height:(Say.t -> int) -> Say.t list * Say.t list
(** Complete warnings that fit, and those still to be reported, in order. *)

val ready :
  Wire_models.t ->
  first:Models_choice.chosen ->
  next:Models_choice.chosen list ->
  for_everybody:bool ->
  Say.t list
(** What Enter makes of the models that are chosen for a new order. *)

val choice : Wire_models.t -> Models_choice.t -> Models_items.line -> Say.t list
