(** What a change does, said before it is saved. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models
open Wire_models_write

val keepers : int -> Say.t
(** [Keeper 34명]. *)

val keepers_stay : Say.t
(** Of a new order that no Keeper goes to by itself. *)

val step : Wire_models.t -> owner -> int -> Say.t
(** Who calls the step at this place (from 0), and when. *)

val fusion : order list -> Say.t list
(** The seats of Fusion that use one of these orders. *)

type places = {
  steps : Models_edit.at list;  (** Every step that calls the model. *)
  owners : owner list;  (** Each once, as they are shown. *)
  walkers : int;  (** The Keepers that walk one of them. *)
}

val places : Wire_models.t -> service:string -> model:string -> places

val along : Wire_models.t -> Models_edit.t -> Say.t list
(** The Keepers a change moves, and whether it changes the default order, when what
    it is chosen by does not say so. *)

val choice : Wire_models.t -> Models_choice.t -> Models_choice.line -> Say.t list
